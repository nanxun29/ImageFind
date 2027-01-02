export type Location={kind:string;root_id?:string;connection_id?:string;path:string;identity?:string;archive_id?:string;archive_name?:string;fingerprint?:string}
export type Entry={name:string;path:string;kind:string;size:number;modified:number}
export type Connection={id:string;name:string;type:string;url:string;username:string;domain?:string;encrypt?:boolean;host_key?:string;identity:string;settings?:Record<string,string>;secrets?:Record<string,string>}
export type Item=Entry&{relative:string;target?:string;committed?:boolean;skipped?:boolean;source_deleted?:boolean}
export type Task={id:string;action:string;name:string;status:string;error?:string;failure_stage?:string;source:Location;target:Location;entries:Entry[];plan?:Item[];done:number;size:number;skipped:number;created_at:number;meta?:Record<string,unknown>}
export type UploadFile={path:string;size:number;sha256:string;directory?:boolean;parts:Record<string,string>}
export type Upload={id:string;files:UploadFile[];target:Location;conflict:string;created_at:number;task_id?:string}
let csrf=''
export function setCSRF(value:string){csrf=value}
export class ApiError extends Error{constructor(public status:number,public data:Record<string,unknown>){super(String(data.error||`请求失败（${status}）`))}}
export async function api<T=any>(path:string,method='GET',body?:unknown,headers:Record<string,string>={},signal?:AbortSignal):Promise<T>{const raw=body instanceof Blob;const response=await fetch('/api/v1/'+path,{method,credentials:'same-origin',signal,headers:{...(body!==undefined&&!raw?{'Content-Type':'application/json'}:{}),...(method!=='GET'?{'X-CSRF-Token':csrf}:{}),...headers},body:body===undefined?undefined:raw?body:JSON.stringify(body)});const data=await response.json().catch(()=>({error:`请求失败（${response.status}）`}));if(!response.ok)throw new ApiError(response.status,data);return data}
export function fileURL(location:Location,download=false,preview=false){return '/api/v1/files?'+new URLSearchParams({location:JSON.stringify(location),...(download?{download:'true'}:{}),...(preview?{preview:'true'}:{})})}
export function bytes(size:number){if(!Number.isFinite(size))return '—';const units=['B','KB','MB','GB','TB'];let i=0;while(size>=1024&&i<units.length-1){size/=1024;i++}return `${size.toFixed(i?1:0)} ${units[i]}`}
export const labels:Record<string,string>={queued:'排队中',enumerating:'读取目录',preparing:'准备文件',hashing:'校验来源',copying:'复制中',uploading:'上传到云盘',encrypting:'加密中',verifying:'校验内容',committing:'提交目标',registering:'系统登记与归属',archive_rebuilding:'重建压缩包',deleting_source:'移除已校验来源',paused:'已暂停',failed:'需要处理',completed:'已完成',cancelled:'已取消'}
export function parent(path:string){return path.split('/').filter(Boolean).slice(0,-1).join('/')}
export function requestID(){
 if(typeof globalThis.crypto.randomUUID==='function')return globalThis.crypto.randomUUID()
 const value=globalThis.crypto.getRandomValues(new Uint8Array(16))
 value[6]=(value[6]!&15)|64;value[8]=(value[8]!&63)|128
 const hex=Array.from(value,b=>b.toString(16).padStart(2,'0')).join('')
 return `${hex.slice(0,8)}-${hex.slice(8,12)}-${hex.slice(12,16)}-${hex.slice(16,20)}-${hex.slice(20)}`
}
export async function copyText(value:string){
 if(navigator.clipboard?.writeText){await navigator.clipboard.writeText(value);return}
 const previous=document.activeElement
 const input=document.createElement('textarea');input.value=value;input.readOnly=true
 input.style.cssText='position:fixed;left:0;top:0;opacity:0;pointer-events:none'
 document.body.appendChild(input)
 try{input.select();if(!document.execCommand('copy'))throw new Error('浏览器未允许复制，请从路径窗口手动复制。')}
 finally{input.remove();if(previous instanceof HTMLElement)previous.focus({preventScroll:true})}
}
export function media(entry:Entry){return entry.kind==='video'||entry.kind==='image'}
