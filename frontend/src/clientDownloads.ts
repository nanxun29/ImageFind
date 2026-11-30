import {uploadQueue} from './uploadQueue';

export type ClientDownload={id:string;account:string;video_id:string;display_name:string;kind:'url';
  source_id:string;relative_path:string;status:string;progress:number;total_bytes:number;
  completed_bytes:number;download_speed:number;files:string[];created_at:string;error?:string};
let opening:Promise<IDBDatabase>|null=null;
function database(){
  if(!opening)opening=new Promise<IDBDatabase>((resolve,reject)=>{
    const request=indexedDB.open('imagefind-client-downloads',1);
    request.onupgradeneeded=()=>request.result.createObjectStore('records',{keyPath:'id'});
    request.onsuccess=()=>resolve(request.result);request.onerror=()=>reject(request.error);
  });
  return opening;
}
async function transact<T>(mode:IDBTransactionMode,action:(store:IDBObjectStore)=>IDBRequest<T>){
  const db=await database();
  return new Promise<T>((resolve,reject)=>{
    const tx=db.transaction('records',mode),request=action(tx.objectStore('records'));
    tx.oncomplete=()=>resolve(request.result);tx.onerror=()=>reject(tx.error);tx.onabort=()=>reject(tx.error);
  });
}
function changed(){window.dispatchEvent(new Event('imagefind-client-downloads-changed'));}
export async function recordClientDownload(video:{id:string;display_name?:string;size_bytes?:number},status:string,id=crypto.randomUUID() as string){
  const row:ClientDownload={id,account:uploadQueue.currentAccount,video_id:video.id,
    display_name:video.display_name||'媒体文件',kind:'url',source_id:'',relative_path:'',
    status,progress:0,total_bytes:video.size_bytes||0,completed_bytes:0,download_speed:0,
    files:[],created_at:new Date().toISOString()};
  await transact('readwrite',store=>store.put(row));changed();return id;
}
export async function updateClientDownload(id:string,values:Partial<Pick<ClientDownload,'status'|'error'|'completed_bytes'|'total_bytes'>>){
  const row=await transact<ClientDownload|undefined>('readonly',store=>store.get(id));
  if(!row)return;
  const next={...row,...values};if(next.status==='completed')next.completed_bytes=next.total_bytes;next.progress=next.total_bytes>0?Math.min(1,next.completed_bytes/next.total_bytes):0;
  await transact('readwrite',store=>store.put(next));changed();
}
export async function clientDownloads(){
  const rows=await transact<ClientDownload[]>('readonly',store=>store.getAll());
  return rows.filter(r=>r.account===uploadQueue.currentAccount).sort((a,b)=>b.created_at.localeCompare(a.created_at));
}
export async function forgetClientDownload(id:string){
  const rows=await clientDownloads();if(!rows.some(r=>r.id===id))return;
  await transact('readwrite',store=>store.delete(id));changed();
}
