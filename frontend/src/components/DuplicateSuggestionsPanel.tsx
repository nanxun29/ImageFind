import {useCallback, useEffect, useState} from 'react';
import {api} from '../api';
import {MediaCover} from './ui/MediaCover';

type Video = {id:string; title:string; fingerprint:string; duration_ms:number; size_bytes:number; width:number; height:number; source_name:string; thumbnail_url?:string};
type Suggestion = {id:string; kind:'exact'|'full'|'overlap'; stale:boolean; left:Video; right:Video; evidence:{left_start_ms?:number;left_end_ms?:number;right_start_ms?:number;right_end_ms?:number;matched_frames?:number}};
type Result = {items:Suggestion[];next_cursor:string|null;run:null|{id:string;status:string;message?:string;error?:string;progress:number;stats:Record<string,number|boolean>}};
export type DuplicatePanelProps = {onPlay:(id:string,start:number)=>void;confirm:(title:string,message:string,danger:boolean)=>Promise<boolean>;onChanged:()=>void};
const time = (ms=0) => `${Math.floor(ms/60000)}:${String(Math.floor(ms/1000)%60).padStart(2,'0')}`;
const labels = {exact:'已核验文件相同',full:'疑似整片重复',overlap:'部分片段重叠'};

export function DuplicateSuggestionsPanel({onPlay,confirm,onChanged}:DuplicatePanelProps) {
  const [result,setResult]=useState<Result>({items:[],next_cursor:null,run:null});
  const [busy,setBusy]=useState(false),[error,setError]=useState(''),[notice,setNotice]=useState('');
  const [ignored,setIgnored]=useState(false);
  const load=useCallback(async(after='')=>{
    const data=await api<Result>(`/duplicate-suggestions?status=${ignored?'ignored':'pending'}${after?`&after=${encodeURIComponent(after)}`:''}`);
    if(!data || !Array.isArray(data.items))throw new Error('服务器尚未提供重复内容建议，请更新服务器后重试');
    setResult(current=>({...data,items:after?[...current.items,...data.items.filter(i=>!current.items.some(old=>old.id===i.id))]:data.items}));
    setError('');
  },[ignored]);
  useEffect(()=>{let live=true;void load().catch(e=>{if(live)setError((e as Error).message)});return()=>{live=false}},[load]);
  const active=['queued','running'].includes(result.run?.status||'');
  useEffect(()=>{if(!active)return;const timer=setInterval(()=>void load().catch(e=>setError((e as Error).message)),3000);return()=>clearInterval(timer)},[active,load]);
  async function action(work:()=>Promise<unknown>, message:string,reload=true){setBusy(true);setError('');try{await work();setNotice(message);if(reload)await load()}catch(e){setError((e as Error).message)}finally{setBusy(false)}}
  async function remove(item:Suggestion,video:Video){
    if(!await confirm(`将“${video.title}”移入回收站？`,`${item.kind==='overlap'?'这只是部分片段重叠，删除会移走整个视频。请先播放对比。':'请先核对双方内容。'}确认后源文件移入回收站，并清理该视频的索引。另一个视频保持保留。`,true))return;
    await action(async()=>{await api(`/videos/${encodeURIComponent(video.id)}?expected_fingerprint=${encodeURIComponent(video.fingerprint)}`,{method:'DELETE'});onChanged()},'视频已移入回收站');
  }
  return <section className="duplicate-suggestions" aria-label="重复内容建议">
    <header><h3>重复内容建议</h3><p className="muted">手动检查本地缩略图和已有识别特征。结果供你对比决定，不会自动删除文件。</p></header>
    <div className="storage-location-actions">
      <button className="primary" disabled={busy||active} onClick={()=>void action(()=>api('/duplicate-suggestions/analyze',{method:'POST'}),'检查任务已提交')}>检查重复内容</button>
      {active&&<button className="secondary" disabled={busy} onClick={()=>void action(()=>api(`/jobs/${result.run!.id}/cancel`,{method:'POST'}),'已请求取消检查')}>取消检查</button>}
      <button className="secondary" disabled={busy} onClick={()=>setIgnored(value=>!value)}>{ignored?'查看待处理':'查看已忽略'}</button>
      <button className="secondary" disabled={busy} onClick={()=>void action(()=>load(),'已刷新建议')}>刷新</button>
    </div>
    {result.run&&<p role="status">{result.run.message||result.run.status}{active?` · ${Math.round(result.run.progress*100)}%`:''}</p>}
    {result.run?.error&&<p role="alert" className="error">{result.run.error}</p>}
    {result.run&&<p className="muted">已检查 {result.run.stats.indexed_videos||0} / {result.run.stats.total_videos||0} 个视频的有效画面序列。短片、静态画面、缺失索引或未匹配片段不能据此排除重复。</p>}
    {result.run&&(!!result.run.stats.frame_budget_exhausted||Number(result.run.stats.candidate_limit_hits)>0||Number(result.run.stats.common_buckets_skipped)>0)&&<p role="status">部分特征过于常见或达到检查预算，本次结果不覆盖全部候选。</p>}
    {error&&<p role="alert" className="error">{error}</p>}{notice&&<p role="status">{notice}</p>}
    {!active&&!error&&!result.items.length&&<p>{result.run?'当前没有可展示的建议。索引不足时可在完成识别后手动重新检查。':'点击“检查重复内容”开始，已有文件不会自动删除。'}</p>}
    <ul className="duplicate-results">{result.items.map(item=><li key={item.id}>
      <h4>{labels[item.kind]}</h4>{item.stale&&<p role="status">视频已变化，请重新检查后再决定是否删除。</p>}
      <div className="duplicate-comparison">{(['left','right'] as const).map(side=>{const video=item[side],start=item.evidence[`${side}_start_ms`]||0,end=item.evidence[`${side}_end_ms`];return <div key={side}>
        <MediaCover src={video.thumbnail_url} title={video.title}/><strong>{video.title}</strong>
        <p>{video.source_name} · {time(video.duration_ms)} · {video.width}×{video.height} · {(video.size_bytes/1024**2).toFixed(1)} MB</p>
        {item.kind!=='exact'&&<p>匹配片段 {time(start)}–{time(end)} · {item.evidence.matched_frames} 个画面</p>}
        <div className="storage-location-actions"><button className="secondary" onClick={()=>onPlay(video.id,start)}>播放对比：{video.title}</button><button className="secondary" disabled={busy||item.stale} onClick={()=>void remove(item,video)}>移入回收站：{video.title}</button></div>
      </div>})}</div>
      {!ignored&&<button className="secondary" disabled={busy} onClick={()=>void action(()=>api(`/duplicate-suggestions/${item.id}/dismiss`,{method:'POST'}),'已忽略这条建议')}>忽略此建议</button>}
    </li>)}</ul>
    {result.next_cursor&&<button className="secondary" disabled={busy} onClick={()=>void action(()=>load(result.next_cursor!),'已加载更多建议',false)}>加载更多</button>}
  </section>;
}
