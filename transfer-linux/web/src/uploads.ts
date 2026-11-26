import {createSHA256} from 'hash-wasm'
import {api,type Location,type Upload} from './api'
const CHUNK=8*1024*1024
export async function digestFile(file:File){const hash=await createSHA256();hash.init();for(let offset=0;offset<file.size;offset+=CHUNK)hash.update(new Uint8Array(await file.slice(offset,offset+CHUNK).arrayBuffer()));return hash.digest('hex')}
export async function uploadFiles(files:File[],target:Location,update:(message:string,progress:number)=>void,resume?:Upload){
 const manifest=[];for(let i=0;i<files.length;i++){const file=files[i]!;update(`校验 ${file.name}`,i/files.length*10);manifest.push({path:file.webkitRelativePath||file.name,size:file.size,sha256:await digestFile(file),parts:{}})}
 let session:Upload;if(resume){if(JSON.stringify(manifest.map(f=>[f.path,f.size,f.sha256]))!==JSON.stringify(resume.files.map(f=>[f.path,f.size,f.sha256])))throw new Error('重新选择的文件与原上传内容不同，请创建新的上传');session=resume}else session=(await api('uploads','POST',{files:manifest,target,conflict:'rename'})).upload
 const total=files.reduce((n,f)=>n+f.size,0);let done=0
 for(let i=0;i<files.length;i++){const file=files[i]!;for(let part=0;part*CHUNK<file.size;part++){const blob=file.slice(part*CHUNK,(part+1)*CHUNK);if(!session.files[i]?.parts[String(part)]){const hash=await createSHA256();hash.init();hash.update(new Uint8Array(await blob.arrayBuffer()));let last:unknown;for(let attempt=0;attempt<4;attempt++){try{await api(`uploads/${session.id}/files/${i}/chunks/${part}`,'PUT',blob,{'X-Chunk-SHA256':hash.digest('hex')});last=undefined;break}catch(e){last=e;if(attempt<3)await new Promise(resolve=>setTimeout(resolve,1000*2**attempt))}}if(last)throw last}done+=blob.size;update(`上传到 Linux：${file.name}`,total?10+done/total*90:100)}}
 update('校验完整文件并加入后台队列',100);return api<{task_id:string}>(`uploads/${session.id}/complete`,'POST',{})
}
