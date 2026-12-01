import {useEffect,useState} from 'react';
import {api,appMediaUrl} from '../api';
import {Sheet} from './ui/Sheet';
import {Select} from './ui/Select';

type Person={id:string;name:string;hidden?:boolean|number;face_count?:number;thumbnail_url?:string;reference_count?:number};
type Face={id:string;video_title:string;timestamp_ms:number;thumbnail_url:string};
export function PersonManagement({person,onClose,onSaved}:{person:Person;onClose:()=>void;onSaved:(id?:string)=>void}){
  const [name,setName]=useState(person.name),[hidden,setHidden]=useState(Boolean(person.hidden));
  const [confirmation,setConfirmation]=useState<{title:string;message:string;finish:(value:boolean)=>void}|null>(null);
  const confirm=(title:string,message='',_danger=false)=>new Promise<boolean>(resolve=>setConfirmation({title,message,finish:value=>{setConfirmation(null);resolve(value)}}));
  const [ready,setReady]=useState(false),[busy,setBusy]=useState(false),[error,setError]=useState(''),[revision,setRevision]=useState(0);
  const [q,setQ]=useState(''),[candidates,setCandidates]=useState<Person[]>([]),[cursor,setCursor]=useState<string|null>(null),[next,setNext]=useState<string|null>(null),[loading,setLoading]=useState(false);
  const [selected,setSelected]=useState<Map<string,Person>>(new Map()),[target,setTarget]=useState(person.id);
  const [faces,setFaces]=useState<Face[]>([]),[faceIds,setFaceIds]=useState<Set<string>>(new Set()),[faceMore,setFaceMore]=useState(true),[faceBusy,setFaceBusy]=useState(false),[splitName,setSplitName]=useState('');
  useEffect(()=>{let live=true;setReady(false);api<Person>(`/people/${person.id}`).then(()=>{if(live)setReady(true)}).catch(e=>{if(live)setError(`无法加载人物资料：${(e as Error).message}`)});return()=>{live=false}},[person.id,revision]);
  useEffect(()=>{
    const controller=new AbortController();let live=true;setLoading(true);
    const timer=setTimeout(()=>{const params=new URLSearchParams({limit:'30',q});if(cursor)params.set('cursor',cursor);
      void api<{items:Person[];next_cursor:string|null}>(`/people/page?${params}`,{signal:controller.signal}).then(data=>{if(live){setCandidates(old=>cursor?[...old,...data.items.filter(p=>!old.some(o=>o.id===p.id))]:data.items);setNext(data.next_cursor)}}).catch(e=>{if(live&&!controller.signal.aborted)setError((e as Error).message)}).finally(()=>{if(live)setLoading(false)});
    },250);return()=>{live=false;clearTimeout(timer);controller.abort()};
  },[q,cursor,revision]);
  async function run(action:()=>Promise<void>){if(busy)return;setBusy(true);setError('');try{await action()}catch(e){setError((e as Error).message)}finally{setBusy(false)}}
  async function loadFaces(reset=false){if(faceBusy)return;setFaceBusy(true);try{const rows=await api<Face[]>(`/people/${person.id}/faces?limit=60&offset=${reset?0:faces.length}`);setFaces(old=>reset?rows:[...old,...rows.filter(r=>!old.some(f=>f.id===r.id))]);setFaceMore(rows.length===60)}catch(e){setError((e as Error).message)}finally{setFaceBusy(false)}}
  useEffect(()=>{
    const controller=new AbortController();let active=true;setFaceBusy(true);setFaces([]);setFaceIds(new Set());
    void api<Face[]>(`/people/${person.id}/faces?limit=60&offset=0`,{signal:controller.signal})
      .then(rows=>{if(active){setFaces(rows);setFaceMore(rows.length===60)}})
      .catch(reason=>{if(active&&!controller.signal.aborted)setError((reason as Error).message)})
      .finally(()=>{if(active)setFaceBusy(false)});
    return()=>{active=false;controller.abort()};
  },[person.id]);
  async function merge(){
    const all=new Map(selected);all.set(person.id,person);const keep=all.get(target);if(!keep)return;
    if(!await confirm('确认合并人物',`保留“${keep.name}”，将 ${all.size-1} 个重复人物的人脸、关联视频和演员关联归入此人物，并记住本次纠正。`))return;
    await run(async()=>{const result=await api<{id:string}>(`/people/${target}/merge`,{method:'POST',body:JSON.stringify({source_ids:[...all.keys()].filter(id=>id!==target)})});onSaved(result.id)});
  }
  return <Sheet title="管理人物" onClose={()=>{if(!busy)onClose()}} className="person-management">
    {error&&<p role="alert">{error}<button type="button" onClick={()=>setRevision(r=>r+1)}>重试加载</button></p>}
    <label>人物名称<input value={name} onChange={e=>setName(e.target.value)} disabled={busy}/></label>
    <label><input type="checkbox" checked={hidden} onChange={e=>setHidden(e.target.checked)} disabled={busy}/>隐藏该人物</label>
    <button type="button" className="primary" disabled={!ready||busy||!name.trim()} onClick={()=>void run(async()=>{await api(`/people/${person.id}`,{method:'PATCH',body:JSON.stringify({name,hidden})});onSaved(person.id)})}>保存人物资料</button>
    <details className="person-management-operation"><summary>合并重复人物</summary><fieldset disabled={busy||!ready}><legend className="sr-only">合并重复人物</legend><p>选择要合并的人物</p>
      <label>搜索人物<input value={q} onChange={e=>{setQ(e.target.value);setCursor(null)}}/></label>
      <div className="person-candidate-list">{candidates.filter(p=>p.id!==person.id).map(p=><label key={p.id}><input type="checkbox" checked={selected.has(p.id)} onChange={e=>setSelected(old=>{const value=new Map(old);if(e.target.checked)value.set(p.id,p);else{value.delete(p.id);if(target===p.id)setTarget(person.id)}return value})}/>{p.thumbnail_url&&<img loading="lazy" src={appMediaUrl(p.thumbnail_url)} alt=""/>}<span>{p.name} · {p.face_count||0} 张人脸</span></label>)}</div>
      {loading?<p role="status">正在读取人物…</p>:next?<button type="button" onClick={()=>setCursor(next)}>继续读取人物</button>:!candidates.filter(p=>p.id!==person.id).length?<p>没有其他符合条件的人物</p>:null}
      <label>保留人物<Select value={target} onChange={e=>setTarget(e.target.value)}>{[person,...selected.values()].map(p=><option key={p.id} value={p.id}>{p.name}</option>)}</Select></label>
      <p>已选择 {selected.size} 个重复人物</p><button type="button" className="primary" disabled={!selected.size||loading} onClick={()=>void merge()}>合并人物</button>
    </fieldset></details>
    <details className="person-management-operation"><summary>纠正人脸归属</summary><fieldset disabled={busy||!ready}><legend className="sr-only">纠正人脸归属</legend><p>选择要拆分的人脸</p>
      <div className="face-grid">{faces.map(f=><label key={f.id}><input type="checkbox" checked={faceIds.has(f.id)} onChange={e=>setFaceIds(old=>{const n=new Set(old);if(e.target.checked)n.add(f.id);else n.delete(f.id);return n})}/><img loading="lazy" src={appMediaUrl(f.thumbnail_url)} alt={f.video_title}/><span>{f.video_title} · {Math.round(f.timestamp_ms/1000)} 秒</span></label>)}</div>
      {faceMore&&<button type="button" disabled={faceBusy} onClick={()=>void loadFaces()}>{faceBusy?'正在读取…':'继续读取人脸'}</button>}
      <label>拆分后人物名称<input value={splitName} onChange={e=>setSplitName(e.target.value)} placeholder="可选"/></label>
      <button type="button" disabled={!faceIds.size} onClick={()=>void run(async()=>{await api(`/people/${person.id}/split`,{method:'POST',body:JSON.stringify({face_ids:[...faceIds],name:splitName})});onSaved(person.id)})}>拆分所选人脸</button>
    </fieldset></details>
    {confirmation&&<Sheet title={confirmation.title} onClose={()=>confirmation.finish(false)}><p>{confirmation.message}</p><button type="button" className="secondary" onClick={()=>confirmation.finish(false)}>取消</button><button type="button" className="primary" onClick={()=>confirmation.finish(true)}>确认</button></Sheet>}
    <button type="button" className="danger-text" disabled={busy||!ready} onClick={()=>void (async()=>{if(await confirm('清除人物纠正样本','清除这个人物长期记住的人脸参考样本，现有识别结果保持原样。',true))await run(async()=>{await api(`/people/${person.id}/reference-samples`,{method:'DELETE'});onSaved(person.id)})})()}>清除纠正样本</button>
  </Sheet>;
}
