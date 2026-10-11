import { useEffect, useRef, useState } from 'react';
import { Image, Upload, X } from "./Icons";
import { Sheet } from './Sheet';

export function ImageSearchDialog({onClose,onSearch}:{onClose:()=>void;onSearch:(file:File)=>void}) {
  const input=useRef<HTMLInputElement>(null);
  const [file,setFile]=useState<File|null>(null);
  const [preview,setPreview]=useState('');
  const [error,setError]=useState('');
  useEffect(()=>{if(!file){setPreview('');return}const url=URL.createObjectURL(file);setPreview(url);return()=>URL.revokeObjectURL(url)},[file]);
  function select(value?:File){if(!value)return;if(!value.type.startsWith('image/')){setError('请选择图片文件');return}setError('');setFile(value)}
  return <Sheet title="以图搜视频" className="form-sheet image-search-sheet" onClose={onClose}><p className="sheet-intro">放入一张画面，寻找媒体库中相似的瞬间。</p><div className="image-search-drop" onDragOver={event=>event.preventDefault()} onDrop={event=>{event.preventDefault();select(event.dataTransfer.files[0])}}>{preview?<><img src={preview} alt="待搜索的图片"/><button className="icon-button" aria-label="移除图片" onClick={()=>setFile(null)}><X/></button></>:<button type="button" onClick={()=>input.current?.click()}><Image/><strong>拖拽图片到这里</strong><small>或点击选择一张图片</small></button>}</div><input ref={input} hidden type="file" accept="image/*" onChange={event=>{select(event.target.files?.[0]);event.currentTarget.value=''}}/>{error&&<p className="error" role="alert">{error}</p>}<footer className="sheet-actions"><button className="secondary" onClick={onClose}>取消</button><button className="primary" disabled={!file} onClick={()=>{if(file){onClose();onSearch(file)}}}><Upload/>开始搜索</button></footer></Sheet>;
}
