import {useEffect,useState} from 'react';
import {api} from '../../api';
import {Sheet} from './Sheet';
import {RefreshCw} from './Icons';

type Group={id:string;name:string;selection_mode:string;tags:{id:string;name:string}[]};
type Collection={id:string;name:string};
export function VideoOrganizeDialog({video,kind,onClose,onSaved}:{video:{id:string};kind:'tags'|'collection';onClose:()=>void;onSaved:()=>void}){
  const [groups,setGroups]=useState<Group[]>([]),[collections,setCollections]=useState<Collection[]>([]);
  const [existing,setExisting]=useState<string[]>([]),[selected,setSelected]=useState<string[]>([]),[busy,setBusy]=useState(false),[loading,setLoading]=useState(true),[error,setError]=useState(''),[revision,setRevision]=useState(0);
  useEffect(()=>{let active=true;setLoading(true);setError('');Promise.all([api<Group[]|Collection[]>(kind==='tags'?'/tag-groups':'/collections'),api<{tag_items?:{id:string}[];collection_id?:string}>(`/videos/${video.id}`)]).then(([items,detail])=>{if(!active)return;if(kind==='tags')setGroups(items as Group[]);else setCollections(items as Collection[]);setExisting(kind==='tags'?(detail.tag_items||[]).map(t=>t.id):detail.collection_id?[detail.collection_id]:[])}).catch(e=>{if(active)setError((e as Error).message)}).finally(()=>{if(active)setLoading(false)});return()=>{active=false}},[kind,video.id,revision]);
  function toggle(id:string,group?:Group){setSelected(old=>old.includes(id)?old.filter(v=>v!==id):kind==='collection'?[id]:[...old.filter(v=>group?.selection_mode!=='single'||!group.tags.some(t=>t.id===v)),id])}
  async function save(){setBusy(true);setError('');try{await api(kind==='tags'?'/videos/tags/bulk':`/collections/${selected[0]}/videos`,{method:'POST',body:JSON.stringify(kind==='tags'?{video_ids:[video.id],tag_ids:selected,action:'add'}:{video_ids:[video.id],append:true})});window.dispatchEvent(new CustomEvent('imagefind-video-organized',{detail:{videoId:video.id}}));onSaved();onClose()}catch(e){setError((e as Error).message)}finally{setBusy(false)}}
  return <Sheet title={kind==='tags'?'加入分类':'加入合集'} onClose={()=>{if(!busy)onClose()}}>
    {loading?<p role="status"><RefreshCw className="spin"/>正在读取…</p>:<div className="organize-options">{kind==='tags'?groups.map(group=><fieldset key={group.id}><legend>{group.name} · {group.selection_mode==='single'?'单选':'多选'}</legend>{group.tags.map(tag=><label key={tag.id}><input type="checkbox" disabled={busy} checked={selected.includes(tag.id)} onChange={()=>toggle(tag.id,group)}/>{tag.name}{existing.includes(tag.id)&&' · 已加入'}</label>)}</fieldset>):collections.map(item=><label key={item.id}><input type="radio" name="organize-collection" disabled={busy} checked={selected.includes(item.id)} onChange={()=>toggle(item.id)}/>{item.name}{existing.includes(item.id)&&' · 已加入'}</label>)}</div>}
    {!loading&&!error&&!(kind==='tags'?groups.some(g=>g.tags.length):collections.length)&&<p>暂无可选{kind==='tags'?'分类':'合集'}，请先创建。</p>}
    {error&&<p role="alert">{error}<button onClick={()=>setRevision(v=>v+1)}>重新加载</button></p>}
    <button className="primary" disabled={busy||loading||!selected.length} onClick={()=>void save()}>{busy?'保存中…':'加入所选'}</button>
  </Sheet>;
}
