import { useEffect, useRef, useState } from 'react';
import { X, Copy } from './ui/Icons';

export const bitrateLabel = (value?: number) => value && value > 0 ? `${(value / 1e6).toFixed(2)} Mbps` : '未知';

async function copyAddress(text:string){
  try {
    if(navigator.clipboard?.writeText){await navigator.clipboard.writeText(text);return}
  }catch{/* HTTP LAN pages and denied clipboard permissions use a local fallback. */}
  const area=document.createElement('textarea');area.value=text;area.setAttribute('readonly','');
  area.style.position='fixed';area.style.opacity='0';
  // Keep copy selection inside the player, including fullscreen.
  const parent=document.querySelector('.playback-information')||document.body;
  const previous=document.activeElement as HTMLElement|null;
  parent.append(area);
  try{area.select();if(!document.execCommand('copy'))throw new Error('copy failed')}
  finally{area.remove();previous?.focus()}
}

export function PlaybackInformation({read,onClose}:{read:()=>Record<string,string>;onClose:()=>void}) {
  const dialog=useRef<HTMLElement>(null), reader=useRef(read);
  useEffect(()=>{reader.current=read},[read]);
  const [info,setInfo]=useState(read),[message,setMessage]=useState('');
  useEffect(()=>{
    const previous=document.activeElement as HTMLElement|null;
    dialog.current?.focus({preventScroll:true});
    const timer=window.setInterval(()=>{const next=reader.current();setInfo(old=>JSON.stringify(old)===JSON.stringify(next)?old:next)},1000);
    return()=>{clearInterval(timer);previous?.focus()};
  },[]);
  return <section tabIndex={-1} ref={dialog} role="region" className="playback-information" aria-label="视频与播放信息" onKeyDown={event=>{if(event.key==='Escape'){event.stopPropagation();onClose()}}}>
    <header><h2>视频与播放信息</h2><button type="button" className="icon-button" aria-label="关闭视频信息" onClick={onClose}><X/></button></header>
    <dl>{Object.entries(info).map(([key,value])=><div key={key}><dt>{key}</dt><dd><span>{value}</span>{key.includes('地址')&&value.startsWith('http')&&<button type="button" className="icon-button" aria-label={`复制${key}`} onClick={()=>{void copyAddress(value).then(()=>setMessage('已复制')).catch(()=>setMessage('复制失败，请选中地址手动复制'))}}><Copy/></button>}</dd></div>)}</dl><p role="status">{message}</p>
  </section>;
}
