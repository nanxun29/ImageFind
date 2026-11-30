import {recordClientDownload,updateClientDownload} from '../clientDownloads';
import {useEffect,useRef,useState} from 'react';
import {appMediaUrl} from '../api';
import {openDirect,startDirectDownload,type DirectSession} from '../directMedia';
import {Sheet} from './ui/Sheet';
import {Download} from './ui/Icons';

type DownloadVideo={id:string;download_url:string;display_name?:string;size_bytes?:number};
export function VideoDownload({video,className='action',compact=false}:{video:DownloadVideo;className?:string;compact?:boolean}){
  const [open,setOpen]=useState(false);
  return <><button type="button" aria-label="下载视频" className={className} onClick={()=>setOpen(true)}><Download/>{!compact&&<span>下载</span>}</button>{open&&<DownloadOptions video={video} onClose={()=>setOpen(false)}/>}</>;
}
function DownloadOptions({video,onClose}:{video:DownloadVideo;onClose:()=>void}){
  const [route,setRoute]=useState<'direct'|'proxy'>(()=>localStorage.getItem('imagefind:download-route')==='proxy'?'proxy':'direct');
  const [busy,setBusy]=useState(false),[error,setError]=useState(''),[started,setStarted]=useState(false),[complete,setComplete]=useState(false);
  const record=useRef<string|null>(null),directRunning=useRef(false);
  const session=useRef<DirectSession|null>(null),abort=useRef<AbortController|null>(null);
  useEffect(()=>{
    const done=(event:Event)=>{if((event as CustomEvent).detail.id===session.current?.id){setComplete(true);directRunning.current=false;if(record.current)void updateClientDownload(record.current,{status:'completed',completed_bytes:video.size_bytes||0});session.current?.close();session.current=null}};
    const progress=(event:Event)=>{const value=(event as CustomEvent).detail;if(value.id===session.current?.id&&record.current)void updateClientDownload(record.current,{completed_bytes:value.done,total_bytes:value.total})};
    window.addEventListener('imagefind-direct-progress',progress);
    window.addEventListener('imagefind-direct-complete',done);
    return()=>{window.removeEventListener('imagefind-direct-progress',progress);window.removeEventListener('imagefind-direct-complete',done);abort.current?.abort();session.current?.close();if(record.current&&directRunning.current)void updateClientDownload(record.current,{status:'interrupted'})};
  },[]);
  function choose(value:'direct'|'proxy'){if(record.current&&directRunning.current)void updateClientDownload(record.current,{status:'cancelled'});directRunning.current=false;abort.current?.abort();session.current?.close();session.current=null;setRoute(value);setStarted(false);setComplete(false);setError('');setBusy(false);localStorage.setItem('imagefind:download-route',value)}
  async function start(){
    abort.current?.abort();session.current?.close();const controller=new AbortController();abort.current=controller;
    setBusy(true);setError('');setComplete(false);
    try{
      record.current=await recordClientDownload(video,route==='direct'?'preparing':'handed_to_browser');
      let url:string;
      if(route==='direct'){
        const direct=await openDirect(video.id,'download',message=>{if(!controller.signal.aborted){setError(message);setStarted(false);if(record.current)void updateClientDownload(record.current,{status:'failed',error:message})}},controller.signal);
        if(controller.signal.aborted){direct.close();return}session.current=startDirectDownload(direct);directRunning.current=true;if(record.current)void updateClientDownload(record.current,{status:'downloading'});setStarted(true);return;
      }else{const target=new URL(appMediaUrl(video.download_url),location.href);target.searchParams.set('mode','proxy');url=target.href}
      const link=document.createElement('a');link.href=url;link.download=video.display_name||'video';document.body.append(link);link.click();link.remove();setStarted(true);
    }catch(reason){if(!controller.signal.aborted){setError(reason instanceof Error?reason.message:'下载失败');if(record.current)void updateClientDownload(record.current,{status:'failed',error:reason instanceof Error?reason.message:'下载失败'})}}
    finally{if(!controller.signal.aborted)setBusy(false)}
  }
  return <Sheet title="下载视频" onClose={onClose} className="video-download-sheet">
    <fieldset disabled={busy||started&&!complete}><legend>下载线路</legend>{(['direct','proxy'] as const).map(value=><label key={value}><input type="radio" name="download-route" checked={route===value} onChange={()=>choose(value)}/>{value==='direct'?'直连':'服务端中转'}</label>)}</fieldset>
    <p>{route==='direct'?'文件直接从存储下载，加密文件在浏览器内解密。下载期间请保持此页面和弹窗打开。':'文件通过 ImageFind 服务器下载，会消耗服务器带宽。'}</p>
    {error&&<div role="alert"><p>{error}</p>{route==='direct'&&<button className="secondary" onClick={()=>choose('proxy')}>切换服务端中转</button>}</div>}
    {complete?<p role="status">文件已交给浏览器下载</p>:started?<p role="status">已开始下载</p>:null}
    <footer><button className="secondary" onClick={onClose}>{started&&!complete?'取消并关闭':'关闭'}</button>{(!started||!!error)&&<button className="primary" disabled={busy} onClick={()=>void start()}>{busy?'正在准备…':error?'重试下载':'开始下载'}</button>}</footer>
  </Sheet>;
}
