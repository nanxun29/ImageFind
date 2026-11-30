import {api,appBase,appUrl} from './api';
import {validateManifest,type DirectManifest,type DirectCheckpoint} from './directProtocol';
export type DirectSession={id:string;url:string;close:()=>void;adopt?:()=>void;renew?:()=>Promise<string>};
const owned=new Map<string,{videoId:string;manifest:DirectManifest;checkpoint?:DirectCheckpoint;onError?:(message:string)=>void}>();
let installing:Promise<ServiceWorker>|null=null;
async function readyWorker():Promise<ServiceWorker>{
  if(!window.isSecureContext||!('serviceWorker'in navigator))throw new Error('此直连方式需要 HTTPS 和支持 Service Worker 的浏览器');
  if(!installing)installing=(async()=>{
    let registration:ServiceWorkerRegistration;
    try {
      registration=await navigator.serviceWorker.register(appUrl(import.meta.env.DEV?'src/directMedia.worker.ts':'direct-media-worker.js'),{scope:appBase,type:'module',updateViaCache:'none'});
    } catch {
      throw new Error(appBase==='/'?'直连组件加载失败，请刷新页面重试；也可手动切换中转。':'飞牛网关未能加载直连组件。请从独立 HTTPS 入口打开 ImageFind 后重试，或手动切换中转。');
    }
    const worker=registration.active||registration.installing||registration.waiting;
    if(!worker)throw new Error('无法启动直连组件');
    if(worker.state!=='activated')await new Promise<void>((resolve,reject)=>{
      const timer=setTimeout(()=>{worker.removeEventListener('statechange',change);reject(new Error('直连组件启动超时，请重试'))},15000);
      const change=()=>{if(worker.state==='activated'){clearTimeout(timer);worker.removeEventListener('statechange',change);resolve()}else if(worker.state==='redundant'){clearTimeout(timer);worker.removeEventListener('statechange',change);reject(new Error('直连组件安装失败'))}};
      worker.addEventListener('statechange',change);change();
    });
    if(!navigator.serviceWorker.controller)await new Promise<void>((resolve,reject)=>{
      const change=()=>{clearTimeout(timer);navigator.serviceWorker.removeEventListener('controllerchange',change);resolve()};
      const timer=setTimeout(()=>{navigator.serviceWorker.removeEventListener('controllerchange',change);reject(new Error('直连组件尚未接管页面，请刷新后重试'))},10000);
      navigator.serviceWorker.addEventListener('controllerchange',change);
      if(navigator.serviceWorker.controller)change();
    });
    return worker;
  })().catch(error=>{installing=null;throw error});
  return installing;
}
export async function directManifest(videoId:string,purpose:'playback'|'download',signal?:AbortSignal){
  const manifest=validateManifest(await api<DirectManifest>(`/videos/${encodeURIComponent(videoId)}/direct-access`,{method:'POST',body:JSON.stringify({purpose}),signal}));
  if(manifest.purpose!==purpose)throw new Error('直连清单用途不匹配');
  if(location.protocol==='https:'&&new URL(manifest.url).protocol!=='https:')throw new Error('云盘直连地址需要 HTTPS');
  return manifest;
}
if('serviceWorker'in navigator)navigator.serviceWorker.addEventListener('message',event=>{
  // Only the worker controlling this application can obtain a session manifest.
  if(event.source!==navigator.serviceWorker.controller)return;
  const {type,id}=event.data||{};const session=owned.get(id);const port=event.ports[0];
  if(type==='direct-checkpoint'){if(session){session.manifest=event.data.manifest;session.checkpoint=event.data.checkpoint}return}
  if(type==='direct-progress'){if(session?.manifest.purpose==='download')window.dispatchEvent(new CustomEvent('imagefind-direct-progress',{detail:{id,done:event.data.done,total:event.data.total}}));return}
  if(type==='direct-complete'){window.dispatchEvent(new CustomEvent('imagefind-direct-complete',{detail:{id}}));return}
  if(type==='direct-error'){session?.onError?.(event.data.error);return}
  if(!port)return;
  if(!session){port.postMessage({error:'会话不存在'});return}
  if(type==='direct-recover')port.postMessage({manifest:session.manifest,checkpoint:session.checkpoint});
  if(type==='direct-refresh')void directManifest(session.videoId,session.manifest.purpose).then(manifest=>{if(!owned.has(id))throw new Error('直连已取消');port.postMessage({manifest})}).catch(()=>port.postMessage({error:'直连地址刷新失败，请重新开始'}));
});
export async function openDirect(videoId:string,purpose:'playback'|'download',onError?:(message:string)=>void,signal?:AbortSignal):Promise<DirectSession>{
  const manifest=await directManifest(videoId,purpose,signal);signal?.throwIfAborted();
  const id=crypto.randomUUID();
  // A plain media element can consume a signed URL without a worker or CORS.
  if(purpose==='playback'&&manifest.encoding==='identity'&&!Object.keys(manifest.headers||{}).length){
    let closed=false,renewed=false;
    return {id,url:manifest.url,close:()=>{closed=true},adopt:()=>{signal=undefined},renew:async()=>{
      if(closed||renewed)throw new Error('直连刷新已尝试，请手动重试');renewed=true;
      const next=await directManifest(videoId,purpose,signal);
      if(closed)throw new Error('播放已取消');
      if(!manifest.sha256||manifest.sha256!==next.sha256||manifest.encoding!==next.encoding||manifest.plaintext_size!==next.plaintext_size||Object.keys(next.headers||{}).length)throw new Error('无法确认直链仍对应同一文件，请重试或手动切换中转');
      return next.url;
    }};
  }
  const worker=await readyWorker();signal?.throwIfAborted();
  owned.set(id,{videoId,manifest,onError});
  const close=()=>{owned.delete(id);navigator.serviceWorker.controller?.postMessage({type:'direct-close',id})};
  signal?.addEventListener('abort',close,{once:true});
  try{
    await new Promise<void>((resolve,reject)=>{
      const channel=new MessageChannel();const timer=setTimeout(()=>{channel.port1.close();reject(new Error('无法建立直连会话'))},10000);
      channel.port1.onmessage=event=>{clearTimeout(timer);channel.port1.close();if(event.data.error)reject(new Error(event.data.error));else resolve()};
      worker.postMessage({type:'direct-open',id,manifest},[channel.port2]);
    });
    signal?.throwIfAborted();
    return {id,url:appUrl(`__direct_media/${id}/${encodeURIComponent(manifest.file_name)}`),adopt:()=>signal?.removeEventListener('abort',close),close:()=>{signal?.removeEventListener('abort',close);close()}};
  }catch(error){signal?.removeEventListener('abort',close);close();throw error}
}
export function closeDirectSessions(){for(const id of owned.keys())navigator.serviceWorker.controller?.postMessage({type:'direct-close',id});owned.clear()}
window.addEventListener('pagehide',closeDirectSessions);
window.addEventListener('imagefind-session-ended',closeDirectSessions);

/** A navigation lets the worker's Content-Disposition initiate streaming save.
 * The download attribute bypasses service workers in Chromium. */
export function startDirectDownload(session:DirectSession):DirectSession {
  const frame=document.createElement('iframe');frame.hidden=true;frame.title='文件下载';
  frame.src=session.url;document.body.append(frame);
  return {...session,close:()=>{frame.remove();session.close()}};
}
