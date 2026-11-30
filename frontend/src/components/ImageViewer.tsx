import {recordClientDownload} from '../clientDownloads';
import {useEffect,useState} from 'react';
import {api,appMediaUrl} from '../api';
import type {Video} from '../types/models';
import {isImageMedia} from '../media';
import {ArrowLeft,Bookmark,ChevronLeft,ChevronRight,Download} from './ui/Icons';
import './image-viewer.css';

export function ImageViewer({media,queue,onBack,onOpen,onState}:{media:Video;queue:Video[];onBack:()=>void;onOpen:(media:Video)=>void;onState:(media:Video,state:Partial<Video>)=>void}){
 const [zoom,setZoom]=useState(1),[info,setInfo]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState(''),[loaded,setLoaded]=useState(false),[failed,setFailed]=useState(false),[retry,setRetry]=useState(0);
 const images=queue.filter(isImageMedia),index=images.findIndex(item=>item.id===media.id);
 useEffect(()=>{setZoom(1);setLoaded(false);setFailed(false);setError('');setRetry(0)},[media.id]);
 useEffect(()=>{const key=(event:KeyboardEvent)=>{if((event.target as HTMLElement).matches('input,textarea,select'))return;if(event.key==='ArrowLeft'&&index>0)onOpen(images[index-1]);if(event.key==='ArrowRight'&&index>=0&&index<images.length-1)onOpen(images[index+1]);if(event.key==='Escape')onBack()};window.addEventListener('keydown',key);return()=>window.removeEventListener('keydown',key)},[images,index,onOpen,onBack]);
 async function favorite(){setBusy(true);setError('');try{await api(`/videos/${encodeURIComponent(media.id)}/state`,{method:'PATCH',body:JSON.stringify({favorited:!media.favorited})});onState(media,{favorited:!media.favorited})}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
 const preview=appMediaUrl(media.preview_url||`/api/v1/media/${encodeURIComponent(media.id)}/preview`);
 return <section className="image-viewer page" aria-label="图片查看器"><header><button className="secondary" onClick={onBack}><ArrowLeft/>返回</button><h1>{media.title||media.display_name}</h1><button className="secondary" aria-pressed={info} onClick={()=>setInfo(!info)}>图片信息</button></header>
 <div className="image-viewer-tools"><button className="secondary" disabled={zoom<=.25} aria-label="缩小图片" onClick={()=>setZoom(value=>Math.max(.25,value-.25))}>−</button><button className="secondary" onClick={()=>setZoom(1)}>适应窗口</button><button className="secondary" disabled={zoom>=5} aria-label="放大图片" onClick={()=>setZoom(value=>Math.min(5,value+.25))}>+</button><output aria-live="polite">{Math.round(zoom*100)}%</output><button className="secondary" aria-pressed={media.favorited} disabled={busy} onClick={()=>void favorite()}><Bookmark/>{media.favorited?'取消收藏':'收藏'}</button><a className="secondary" onClick={()=>void recordClientDownload(media,"handed_to_browser")} href={appMediaUrl(media.download_url||`/api/v1/media/${encodeURIComponent(media.id)}/download`)} download={media.display_name}><Download/>下载原图</a></div>
 {error&&<p role="alert">{error}</p>}
 <div className="image-viewer-stage" onDoubleClick={()=>setZoom(value=>value===1?2:1)}>{!loaded&&!failed&&<p role="status">正在读取图片…</p>}{failed?<div role="alert"><p>图片预览暂不可用，可能仍在生成。</p><button className="secondary" onClick={()=>{setFailed(false);setLoaded(false);setRetry(value=>value+1)}}>重试预览</button></div>:<img key={`${media.id}-${retry}`} src={`${preview}${preview.includes('?')?'&':'?'}retry=${retry}`} alt={media.title||media.display_name} onLoad={()=>setLoaded(true)} onError={()=>setFailed(true)} style={{width:`${zoom*100}%`,height:`${zoom*100}%`}}/>}</div>
 <nav className="image-viewer-navigation" aria-label="图片切换"><button className="secondary" disabled={index<=0} onClick={()=>onOpen(images[index-1])}><ChevronLeft/>上一张</button><span>{index>=0?`${index+1} / ${images.length}`:'当前图片'}</span><button className="secondary" disabled={index<0||index>=images.length-1} onClick={()=>onOpen(images[index+1])}>下一张<ChevronRight/></button></nav>
 {info&&<dl className="image-viewer-info"><dt>文件名</dt><dd>{media.display_name}</dd><dt>格式</dt><dd>{media.image_format||media.mime_type||'图片'}</dd><dt>分辨率</dt><dd>{media.width&&media.height?`${media.width} × ${media.height}`:'未知'}</dd><dt>大小</dt><dd>{(media.size_bytes/1024/1024).toFixed(2)} MB</dd><dt>来源</dt><dd>{media.source_name}</dd>{media.collection_name&&<><dt>合集</dt><dd>{media.collection_name}</dd></>}</dl>}
 </section>;
}
