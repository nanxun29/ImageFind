import {DirectReader,parseRange,type DirectManifest,type DirectCheckpoint} from './directProtocol';

type Client={id:string;postMessage:(data:unknown,ports?:Transferable[])=>void};
type WorkerScope={
  registration:{scope:string};clients:{claim:()=>Promise<void>;get:(id:string)=>Promise<Client|undefined>;matchAll:()=>Promise<Client[]>};
  skipWaiting:()=>Promise<void>;
  addEventListener:(type:string,handler:(event:any)=>void)=>void;
};
const worker=self as unknown as WorkerScope;
type Session={owner:string;reader:DirectReader;manifest:DirectManifest;updated:number;active:number};
const sessions=new Map<string,Session>();
const prefix=new URL('__direct_media/',worker.registration.scope).pathname;
const send=(client:Client,message:unknown)=>new Promise<any>((resolve,reject)=>{
  const channel=new MessageChannel();const timer=setTimeout(()=>{channel.port1.close();reject(new Error('直连所属页面已关闭，请重新开始'))},10000);
  channel.port1.onmessage=event=>{clearTimeout(timer);channel.port1.close();if(event.data?.error)reject(new Error(event.data.error));else resolve(event.data)};
  client.postMessage(message,[channel.port2]);
});
function install(id:string,owner:string,manifest:DirectManifest,checkpoint?:DirectCheckpoint){
  sessions.get(id)?.reader.close();
  const reader=new DirectReader(manifest,async()=>{
    const client=await worker.clients.get(owner);if(!client)throw new Error('直连所属页面已关闭');
    return (await send(client,{type:'direct-refresh',id})).manifest;
  },fetch,checkpoint);
  const session={owner,reader,manifest,updated:Date.now(),active:0};sessions.set(id,session);return session;
}
async function sessionFor(id:string){
  let session=sessions.get(id);
  if(!session){
    for(const client of await worker.clients.matchAll()){
      try{const answer=await send(client,{type:'direct-recover',id});if(answer.manifest){session=install(id,client.id,answer.manifest,answer.checkpoint);break}}catch{/* This client does not own the capability. */}
    }
  }
  if(!session)throw new Error('直连会话已失效，请重新开始');
  if(!await worker.clients.get(session.owner)){session.reader.close();sessions.delete(id);throw new Error('直连所属页面已关闭')}
  session.updated=Date.now();return session;
}
async function notify(session:Session,id:string,error:string){
  (await worker.clients.get(session.owner))?.postMessage({type:'direct-error',id,error});
}
worker.addEventListener('install',event=>event.waitUntil(worker.skipWaiting()));
worker.addEventListener('activate',event=>event.waitUntil(worker.clients.claim()));
worker.addEventListener('message',event=>{
  const {type,id,manifest}=event.data||{};const owner=event.source?.id;const port=event.ports?.[0];
  if(!owner||!/^[-a-zA-Z0-9]{20,80}$/.test(id||''))return;
  try{
    if(type==='direct-open'){install(id,owner,manifest);port?.postMessage({ok:true})}
    if(type==='direct-close'&&sessions.get(id)?.owner===owner){sessions.get(id)?.reader.close();sessions.delete(id)}
  }catch{port?.postMessage({error:'无法建立直连解密会话'})}
});
worker.addEventListener('fetch',event=>{
  const url=new URL(event.request.url);if(url.origin!==new URL(worker.registration.scope).origin||!url.pathname.startsWith(prefix))return;
  const id=url.pathname.slice(prefix.length).split('/')[0];
  event.respondWith((async()=>{
    let session:Session|undefined;
    try{
      session=await sessionFor(id);
      if(!['GET','HEAD'].includes(event.request.method))return new Response(null,{status:405});
      const size=session.manifest.plaintext_size;let range:[number,number];
      try{range=parseRange(event.request.headers.get('Range'),size)}catch{return new Response(null,{status:416,headers:{'Content-Range':`bytes */${size}`,'Cache-Control':'no-store'}})}
      const [start,end]=range;const partial=event.request.headers.has('Range');
      const headers=new Headers({'Content-Type':session.manifest.content_type||'application/octet-stream','Content-Length':String(end-start+1),'Accept-Ranges':'bytes','Cache-Control':'no-store','X-Content-Type-Options':'nosniff'});
      if(partial)headers.set('Content-Range',`bytes ${start}-${end}/${size}`);
      if(session.manifest.purpose==='download')headers.set('Content-Disposition',`attachment; filename="video"; filename*=UTF-8''${encodeURIComponent(session.manifest.file_name.replace(/[\r\n]/g,''))}`);
      if(event.request.method==='HEAD')return new Response(null,{status:partial?206:200,headers});
      let position=start;const current=session;const abort=new AbortController();session.active++;
      let finished=false;
      const finish=()=>{if(finished)return;finished=true;session!.active=Math.max(0,session!.active-1);event.request.signal.removeEventListener('abort',cancel)};
      const cancel=()=>abort.abort();event.request.signal.addEventListener('abort',cancel,{once:true});
      let lastProgress=0;
      const checkpoint=()=>{void worker.clients.get(current.owner).then(client=>{
        client?.postMessage({type:'direct-checkpoint',id,manifest:current.reader.manifest,checkpoint:current.reader.checkpoint()});
        if(current.manifest.purpose==='download'&&Date.now()-lastProgress>=1000){lastProgress=Date.now();client?.postMessage({type:'direct-progress',id,done:position-start,total:size})}
      })};
      // Authenticate the first block before returning successful response headers.
      const chunkEnd=(at:number)=>Math.min(end,(Math.floor(at/65536)+8)*65536-1);
      let first:Uint8Array;
      try{first=await current.reader.read(position,chunkEnd(position),abort.signal);checkpoint()}catch(error){finish();throw error}
      position+=first.length;
      const stream=new ReadableStream<Uint8Array>({
        start(controller){controller.enqueue(first)},
        async pull(controller){
          if(position>end){finish();controller.close();if(current.manifest.purpose==='download')void worker.clients.get(current.owner).then(client=>client?.postMessage({type:'direct-complete',id}));return}
          try{
            current.updated=Date.now();
            const bytes=await current.reader.read(position,chunkEnd(position),abort.signal);position+=bytes.length;checkpoint();controller.enqueue(bytes);
          }catch(error){finish();if(abort.signal.aborted||sessions.get(id)!==current)return;abort.abort();await notify(current,id,error instanceof Error?error.message:'直连读取失败');controller.error(new Error('直连读取失败'))}
        },
        cancel(){abort.abort();finish()},
      },{highWaterMark:1});
      return new Response(stream,{status:partial?206:200,headers});
    }catch(error){if(session&&!event.request.signal.aborted&&sessions.get(id)===session)await notify(session,id,error instanceof Error?error.message:'直连失败');return new Response('直连不可用，请返回页面重试或手动切换中转',{status:502,headers:{'Cache-Control':'no-store','Content-Type':'text/plain; charset=utf-8'}})}
  })());
});
setInterval(()=>{for(const [id,session]of sessions)if(!session.active&&Date.now()-session.updated>30*60*1000){session.reader.close();sessions.delete(id)}},60000);
