import './media-deletion.css';
import {useEffect,useRef,useState} from 'react';
import {api} from '../api';
import {Sheet} from './ui/Sheet';

export type DeletionTarget={kind:'video'|'collection'|'group';id:string;collection_id?:string};
type Result={status:string;completed:number;failed:number;items:Array<{id:string;name?:string;error?:string}>};
type Preview={revision:string;video_count:number;protected_count:number;organization_count:number};

export function MediaDeletionDialog({targets,onClose,onChanged}:{targets:DeletionTarget[];onClose:()=>void;onChanged:()=>void}){
  const [deleteVideos,setDeleteVideos]=useState(false),[deleteSource,setDeleteSource]=useState(false);
  const [preview,setPreview]=useState<Preview|null>(null),[job,setJob]=useState(''),[result,setResult]=useState<Result|null>(null);
  const [busy,setBusy]=useState(false),[error,setError]=useState('');
  const requestId=useRef(crypto.randomUUID());
  const [retryEpoch,setRetryEpoch]=useState(0);
  const options={targets,delete_videos:deleteVideos,delete_source:deleteSource};
  useEffect(()=>{
    if(!job)return;
    let stopped=false;let timer:ReturnType<typeof setTimeout>;
    const poll=async()=>{try{const next=await api<Result>(`/media-deletions/${job}`);if(stopped)return;setResult(next);setError('');if(['completed','failed','cancelled'].includes(next.status)){setBusy(false);onChanged()}else timer=setTimeout(()=>void poll(),1000)}catch(reason){if(!stopped){setError((reason as Error).message);timer=setTimeout(()=>void poll(),5000)}}};
    void poll();return()=>{stopped=true;clearTimeout(timer)};
  },[job,onChanged,retryEpoch]);
  const check=async()=>{setBusy(true);setError('');try{setPreview(await api<Preview>('/media-deletions/preview',{method:'POST',body:JSON.stringify(options)}))}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}};
  const submit=async()=>{if(!preview)return;setBusy(true);setError('');try{const value=await api<{job_id:string}>('/media-deletions',{method:'POST',headers:{'Idempotency-Key':requestId.current},body:JSON.stringify({...options,revision:preview.revision})});setJob(value.job_id)}catch(reason){setError((reason as Error).message);setPreview(null);setBusy(false)}};
  const retry=async()=>{setBusy(true);try{await api(`/jobs/${job}/retry`,{method:'POST',body:'{}'});setResult(null);setRetryEpoch(n=>n+1)}catch(reason){setError((reason as Error).message);setBusy(false)}};
  return <Sheet className="media-deletion-sheet" title="删除媒体或组织关系" onClose={()=>{if(!busy||job){if(job)onChanged();onClose()}}}><p>已选择 {targets.length} 项。直接选择的视频会从整个媒体库移除。</p>{!job&&<>
    {targets.some(t=>t.kind!=='video')&&<label className="check-line"><input type="checkbox" checked={deleteVideos} disabled={busy} onChange={e=>{setDeleteVideos(e.target.checked);setPreview(null)}}/>同时删除合集或分组内的专属视频；共享视频保留</label>}
    <label className="check-line"><input type="checkbox" checked={deleteSource} disabled={busy} onChange={e=>{setDeleteSource(e.target.checked);setPreview(null)}}/>将所删视频的源文件同时移入回收站</label><p>默认保留视频源文件。合集默认仅解散；分组默认将子项提升至上层。</p>
    {preview&&<p role="status">将删除 {preview.video_count} 个视频，处理 {preview.organization_count} 个合集或分组，保护 {preview.protected_count} 个共享视频。</p>}
    <button className={preview?"primary media-delete-confirm":"primary"} disabled={busy} onClick={()=>void(preview?submit():check())}>{busy?'处理中…':preview?'确认删除':'预览影响范围'}</button>
  </>}{job&&<><p role="status">删除任务：{result?.status||'已提交'} · 已完成 {result?.completed||0} 项 · 失败 {result?.failed||0} 项</p>{result?.items.filter(i=>i.error).map(i=><p key={i.id} role="alert">{i.name||i.id}：{i.error}</p>)}{result?.status==='failed'&&<button className="secondary" disabled={busy} onClick={()=>void retry()}>重试未完成项</button>}<button className="secondary" onClick={()=>{onChanged();onClose()}}>{busy?'后台继续':'关闭'}</button></>}{error&&<p className="error" role="alert">{error}</p>}</Sheet>;
}

const deletionEvent='imagefind:delete-media';
export function openMediaDeletion(targets:DeletionTarget[],onChanged:()=>void){
  window.dispatchEvent(new CustomEvent(deletionEvent,{detail:{targets,onChanged}}));
}
export function MediaDeletionHost(){
  const [request,setRequest]=useState<{targets:DeletionTarget[];onChanged:()=>void}|null>(null);
  useEffect(()=>{const open=(event:Event)=>setRequest((event as CustomEvent).detail);window.addEventListener(deletionEvent,open);return()=>window.removeEventListener(deletionEvent,open)},[]);
  return request?<MediaDeletionDialog targets={request.targets} onChanged={request.onChanged} onClose={()=>setRequest(null)}/>:null;
}
