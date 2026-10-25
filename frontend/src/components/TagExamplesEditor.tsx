import { useEffect, useRef, useState } from 'react';
import { api, appMediaUrl } from '../api';
import { MediaCover } from './ui/MediaCover';
import { Sheet } from './ui/Sheet';

export type ReferenceFrame={id?:string;frame_id?:string;video_id:string;timestamp_ms:number;thumbnail_url?:string;valid?:boolean};
type ChoiceVideo={id:string;title?:string;display_name:string;thumbnail_url?:string;duration_ms?:number};
type Evidence={thumbnail_url?:string;reference_thumbnail_url?:string;timestamp_ms:number};
type Preview={video_id:string;video_title?:string;similarity:number|null;matched:boolean;evidence:Evidence[]};
type Suggestion={id:string;tag_id:string;video_title:string;confidence:number;evidence:Evidence[]};

function VideoChoice({maximum,onClose,onChoose}:{maximum:number;onClose:()=>void;onChoose:(videos:ChoiceVideo[])=>void}){
  const [query,setQuery]=useState(''),[rows,setRows]=useState<ChoiceVideo[]>([]),[selected,setSelected]=useState<Record<string,ChoiceVideo>>({});
  const [offset,setOffset]=useState(0),[more,setMore]=useState(true),[busy,setBusy]=useState(false),[error,setError]=useState(''),[revision,setRevision]=useState(0);
  useEffect(()=>{const controller=new AbortController();setBusy(true);setError('');
    const timer=setTimeout(()=>{void api<ChoiceVideo[]>(`/videos?q=${encodeURIComponent(query)}&limit=24&offset=${offset}`,{signal:controller.signal})
      .then(data=>{if(controller.signal.aborted)return;setRows(old=>offset?[...old,...data]:data);setMore(data.length===24)})
      .catch(reason=>{if(!controller.signal.aborted)setError((reason as Error).message)})
      .finally(()=>{if(!controller.signal.aborted)setBusy(false)})},250);
    return()=>{clearTimeout(timer);controller.abort()};
  },[query,offset,revision]);
  return <Sheet title="选择视频" onClose={onClose}><label className="example-video-search">搜索视频<input value={query} onChange={e=>{setQuery(e.target.value);setOffset(0)}}/></label>
    {error&&<p role="alert">{error}<button type="button" onClick={()=>setRevision(v=>v+1)}>重试</button></p>}
    <div className="example-video-choices">{rows.map(v=><label key={v.id}><input type="checkbox" checked={Boolean(selected[v.id])} disabled={!selected[v.id]&&Object.keys(selected).length>=maximum} onChange={e=>setSelected(old=>{const next={...old};if(e.target.checked)next[v.id]=v;else delete next[v.id];return next})}/><span className="example-video-cover"><MediaCover src={v.thumbnail_url} title={v.title||v.display_name}/><small>{v.duration_ms ? `${Math.floor(v.duration_ms/60000)}:${String(Math.floor(v.duration_ms/1000)%60).padStart(2,"0")}` : "时长未知"}</small></span><span className="example-video-title">{v.title||v.display_name}</span></label>)}</div>
    {busy?<p role="status">加载中…</p>:more?<button type="button" onClick={()=>setOffset(rows.length)}>加载更多</button>:!rows.length?<p>没有符合条件的视频</p>:null}
    <button type="button" className="primary" disabled={!Object.keys(selected).length||busy} onClick={()=>onChoose(Object.values(selected))}>使用所选视频（{Object.keys(selected).length}）</button>
  </Sheet>;
}

export function TagExamplesEditor({tagId,onChange,save,autoChoose=false}:{autoChoose?:boolean;tagId?:string;onChange:(frames:ReferenceFrame[]|null)=>void;save:()=>Promise<string>}){
  const [frames,setFrames]=useState<ReferenceFrame[]>([]),[loading,setLoading]=useState(Boolean(tagId)),[examplesReady,setExamplesReady]=useState(!tagId);
  const autoOpened=useRef(false);
  const [error,setError]=useState(''),[busy,setBusy]=useState(false),[message,setMessage]=useState('');
  const [choice,setChoice]=useState<'example'|'preview'|'analyze'|null>(null),[video,setVideo]=useState<ChoiceVideo|null>(null),[available,setAvailable]=useState<ReferenceFrame[]|null>(null);
  useEffect(()=>{if(!autoChoose||loading||!examplesReady||autoOpened.current)return;const frame=requestAnimationFrame(()=>{autoOpened.current=true;setChoice('example')});return()=>cancelAnimationFrame(frame)},[autoChoose,loading,examplesReady]);
  const [frameMore,setFrameMore]=useState(false),[frameOffset,setFrameOffset]=useState(0);
  const [selected,setSelected]=useState<Set<string>>(new Set()),[preview,setPreview]=useState<Preview[]>([]),[suggestions,setSuggestions]=useState<Suggestion[]>([]),[decisions,setDecisions]=useState<Set<string>>(new Set());
  useEffect(()=>{let active=true;if(!tagId){setLoading(false);onChange([]);return}
    setLoading(true);void api<ReferenceFrame[]>(`/tags/${tagId}/examples`).then(rows=>{if(active){setFrames(rows);onChange(rows);setExamplesReady(true)}}).catch(reason=>{if(active){setError((reason as Error).message);onChange(null);setExamplesReady(false)}}).finally(()=>{if(active)setLoading(false)});
    return()=>{active=false};
  // The parent setter is stable; loading follows persisted tag identity only.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  },[tagId]);
  const change=(rows:ReferenceFrame[])=>{setFrames(rows);onChange(rows)};
  async function run(action:()=>Promise<void>){setBusy(true);setError('');try{await action()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
  async function chosen(videos:ChoiceVideo[]){const mode=choice;setChoice(null);await run(async()=>{
    if(mode==='example'){
      const item=videos[0];if(!new Set(frames.map(f=>f.video_id)).has(item.id)&&new Set(frames.map(f=>f.video_id)).size>=10)throw new Error('最多 10 部示例视频');
      setVideo(item);setAvailable(null);setSelected(new Set(frames.filter(f=>f.video_id===item.id).map(f=>f.frame_id||f.id!)));
      const rows=await api<ReferenceFrame[]>(`/videos/${item.id}/reference-frames?limit=60&offset=0`);
      const existing=frames.filter(f=>f.video_id===item.id&&!rows.some(row=>row.id===f.frame_id)).map(f=>({...f,id:f.frame_id}));
      setAvailable([...existing,...rows]);setFrameMore(rows.length===60);setFrameOffset(rows.length);
    }else{
      const id=await save();
      if(mode==='preview'){const result=await api<{results:Preview[]}>(`/tags/${id}/examples/preview`,{method:'POST',body:JSON.stringify({video_ids:videos.map(v=>v.id)})});setPreview(result.results)}
      else{await api('/tag-suggestions/analyze',{method:'POST',body:JSON.stringify({video_ids:videos.map(v=>v.id),tag_ids:[id]})});setMessage('已创建分析任务，完成后刷新建议')}
    }
  })}
  async function refreshSuggestions(){if(!tagId)return;const rows=await api<Suggestion[]>(`/tag-suggestions?status=pending&limit=500&tag_id=${encodeURIComponent(tagId)}`);setSuggestions(rows.filter(r=>r.tag_id===tagId));setDecisions(new Set())}
  async function decide(action:string){await api('/tag-suggestions/decide',{method:'POST',body:JSON.stringify({suggestion_ids:[...decisions],action})});window.dispatchEvent(new Event('imagefind-tags-changed'));await refreshSuggestions()}
  return <section className="tag-examples" aria-label="示例画面分类">
    <p>选择代表画面，无需编写文字描述。相似度不是准确率，匹配结果需确认。</p>
    {loading&&<p role="status">正在加载示例…</p>}{error&&<p role="alert">{error}</p>}{message&&<p role="status">{message}</p>}
    <div className="example-frame-grid">{frames.map(f=><article key={f.frame_id||f.id}>{f.thumbnail_url&&<img loading="lazy" src={appMediaUrl(f.thumbnail_url)} alt={`示例画面 ${Math.round(f.timestamp_ms/1000)} 秒`}/>}<span>{f.valid===false?'示例失效，请重新选择':`${Math.round(f.timestamp_ms/1000)} 秒`}</span><button type="button" disabled={busy||loading} onClick={()=>change(frames.filter(row=>row!==f))}>移除示例</button></article>)}</div>
    <div className="example-actions"><button type="button" className="secondary" disabled={busy||loading||!examplesReady} onClick={()=>setChoice('example')}>选择示例视频与画面</button>
      <button type="button" className="secondary" disabled={busy||loading||!frames.length} onClick={()=>setChoice('preview')}>选择视频试运行</button>
      <button type="button" className="secondary" disabled={busy||loading||!frames.length} onClick={()=>setChoice('analyze')}>选择视频生成建议</button></div>
    {preview.map(r=><article key={r.video_id}><strong>{r.video_title||r.video_id} · {r.matched?'匹配':'未匹配'}</strong><p>{r.similarity===null?'无可用匹配或为示例视频':`相似度 ${r.similarity.toFixed(3)}`}</p><div className="example-frame-grid">{r.evidence.map((e,i)=><img key={i} src={appMediaUrl(e.thumbnail_url)} alt={`匹配画面 ${Math.round(e.timestamp_ms/1000)} 秒`}/>)}</div></article>)}
    {tagId&&<><button type="button" disabled={busy} onClick={()=>void run(refreshSuggestions)}>刷新待确认建议</button>{suggestions.map(s=><label key={s.id}><input type="checkbox" checked={decisions.has(s.id)} onChange={e=>setDecisions(old=>{const next=new Set(old);if(e.target.checked)next.add(s.id);else next.delete(s.id);return next})}/>{s.video_title} · 相似度 {s.confidence.toFixed(3)}{s.evidence[0]?.thumbnail_url&&<img className="example-evidence-thumb" src={appMediaUrl(s.evidence[0].thumbnail_url)} alt="匹配画面"/>}</label>)}<div className="example-actions"><button type="button" disabled={busy||!decisions.size} onClick={()=>void run(()=>decide('accept'))}>接受所选</button><button type="button" disabled={busy||!decisions.size} onClick={()=>void run(()=>decide('reject'))}>拒绝所选</button></div></>}
    {choice&&<VideoChoice maximum={choice==='example'?1:choice==='preview'?100:500} onClose={()=>setChoice(null)} onChoose={videos=>void chosen(videos)}/>}
    {video&&<Sheet className="example-frame-sheet" title={`${video.title||video.display_name}：选择最多 3 张代表画面`} onClose={()=>setVideo(null)}>{available===null?<p>加载中…</p>:!available.length?<><p>没有可用画面索引。建立索引后再重新选择这部视频。</p><button type="button" disabled={busy} onClick={()=>void run(async()=>{await api(`/videos/${video.id}/reference-frames/index`,{method:'POST'});setMessage('索引任务已创建');setVideo(null)})}>建立索引</button></>:<><div className="example-frame-grid">{available.map(f=><label key={f.id}><input type="checkbox" checked={selected.has(f.id!)} disabled={!selected.has(f.id!)&&selected.size>=3} onChange={e=>setSelected(old=>{const next=new Set(old);if(e.target.checked)next.add(f.id!);else next.delete(f.id!);return next})}/><img loading="lazy" src={appMediaUrl(f.thumbnail_url)} alt={`画面 ${Math.round(f.timestamp_ms/1000)} 秒`}/><span>{Math.round(f.timestamp_ms/1000)} 秒</span></label>)}</div>{frameMore&&<button type="button" disabled={busy} onClick={()=>void run(async()=>{const rows=await api<ReferenceFrame[]>(`/videos/${video.id}/reference-frames?limit=60&offset=${frameOffset}`);setAvailable(old=>[...(old||[]),...rows.filter(f=>!old?.some(o=>o.id===f.id))]);setFrameOffset(old=>old+rows.length);setFrameMore(rows.length===60)})}>加载更多画面</button>}<button type="button" className="primary" onClick={()=>{change([...frames.filter(f=>f.video_id!==video.id),...available.filter(f=>selected.has(f.id!)).map(f=>({...f,frame_id:f.id,valid:true}))]);setVideo(null)}}>使用所选画面</button></>}</Sheet>}
  </section>;
}
