import {useEffect,useRef,useState,type FormEvent} from 'react';
import {api} from '../../api';
import {createCollection} from '../../organizeApi';
import {Sheet} from './Sheet';
import {RefreshCw} from './Icons';

type Group={id:string;name:string;selection_mode:string;tags:{id:string;name:string}[]};
type Collection={id:string;name:string};
export function VideoOrganizeDialog({video,kind,onClose,onSaved}:{video:{id:string};kind:'tags'|'collection';onClose:()=>void;onSaved:()=>void}){
  const saving=useRef(false);
  const [errorStage,setErrorStage]=useState<'load'|'save'|'create'>('load');
  const [groups,setGroups]=useState<Group[]>([]),[collections,setCollections]=useState<Collection[]>([]);
  const [existing,setExisting]=useState<string[]>([]),[selected,setSelected]=useState<string[]>([]);
  const [busy,setBusy]=useState(false),[loading,setLoading]=useState(true),[error,setError]=useState(''),[revision,setRevision]=useState(0);
  const [creating,setCreating]=useState(false),[name,setName]=useState(''),[groupId,setGroupId]=useState(''),[groupName,setGroupName]=useState('');
  useEffect(()=>{
    let active=true;setLoading(true);setError('');setErrorStage('load');
    Promise.all([api<Group[]|Collection[]>(kind==='tags'?'/tag-groups':'/collections'),api<{tag_items?:{id:string}[];collection_id?:string}>(`/videos/${video.id}`)])
      .then(([items,detail])=>{
        if(!active)return;
        if(kind==='tags')setGroups(items as Group[]);else setCollections(items as Collection[]);
        setExisting(kind==='tags'?(detail.tag_items||[]).map(t=>t.id):detail.collection_id?[detail.collection_id]:[]);
      }).catch(e=>{if(active)setError((e as Error).message)}).finally(()=>{if(active)setLoading(false)});
    return()=>{active=false};
  },[kind,video.id,revision]);
  function toggle(id:string,group?:Group){
    setSelected(old=>old.includes(id)?old.filter(v=>v!==id):kind==='collection'?[id]:[...old.filter(v=>group?.selection_mode!=='single'||!group.tags.some(t=>t.id===v)),id]);
  }
  async function create(event:FormEvent){
    event.preventDefault();if(saving.current||!name.trim())return;
    saving.current=true;setBusy(true);setError('');setErrorStage('create');
    try{
      if(kind==='collection'){
        const item=await createCollection<Collection>(name);
        setCollections(old=>[...old,item]);setSelected([item.id]);
      }else{
        let target=groupId||groups[0]?.id;
        if(!target){
          const group=await api<Group>('/tag-groups',{method:'POST',body:JSON.stringify({name:groupName.trim(),selection_mode:'multi'})});
          target=group.id;setGroupId(target);setGroups(old=>[...old,{...group,tags:[]}]);
        }
        const tag=await api<{id:string;name:string}>('/tags',{method:'POST',body:JSON.stringify({name:name.trim(),group_id:target})});
        setGroups(old=>old.map(group=>group.id===target?{...group,tags:[...group.tags,tag]}:group));
        const group=groups.find(item=>item.id===target);
        setSelected(old=>[...old.filter(id=>group?.selection_mode!=='single'||!group.tags.some(item=>item.id===id)),tag.id]);
      }
      setName('');setCreating(false);
    }catch(reason){setError((reason as Error).message)}finally{saving.current=false;setBusy(false)}
  }
  async function save(){
    if(saving.current)return;saving.current=true;setBusy(true);setError('');setErrorStage('save');
    try{
      await api(kind==='tags'?'/videos/tags/bulk':`/collections/${selected[0]}/videos`,{method:'POST',body:JSON.stringify(kind==='tags'?{video_ids:[video.id],tag_ids:selected,action:'add'}:{video_ids:[video.id],append:true})});
      window.dispatchEvent(new CustomEvent('imagefind-video-organized',{detail:{videoId:video.id}}));onSaved();onClose();
    }catch(e){setError((e as Error).message)}finally{saving.current=false;setBusy(false)}
  }
  const canCreate=!loading&&!(error&&errorStage==='load');
  return <Sheet title={kind==='tags'?'加入分类':'加入合集'} onClose={()=>{if(!saving.current)onClose()}}>
    {loading?<p role="status"><RefreshCw className="spin"/>正在读取…</p>:<div className="organize-options">
      {kind==='tags'?groups.map(group=><fieldset key={group.id}><legend>{group.name} · {group.selection_mode==='single'?'单选':'多选'}</legend>{group.tags.map(tag=><label key={tag.id}><input type="checkbox" disabled={busy} checked={selected.includes(tag.id)} onChange={()=>toggle(tag.id,group)}/>{tag.name}{existing.includes(tag.id)&&' · 已加入'}</label>)}</fieldset>):collections.map(item=><label key={item.id}><input type="radio" name="organize-collection" disabled={busy} checked={selected.includes(item.id)} onChange={()=>toggle(item.id)}/>{item.name}{existing.includes(item.id)&&' · 已加入'}</label>)}
    </div>}
    {canCreate&&!(kind==='tags'?groups.some(g=>g.tags.length):collections.length)&&<p>暂无可选{kind==='tags'?'分类':'合集'}，可在这里创建后继续整理。</p>}
    {canCreate&&!creating&&<button type="button" className="secondary" disabled={busy} onClick={()=>setCreating(true)}>{kind==='tags'?'创建标签':'创建合集'}</button>}
    {canCreate&&creating&&<form onSubmit={event=>void create(event)} className="organize-create">
      {kind==='tags'&&(groups.length?<label>所属分类组<select disabled={busy} value={groupId||groups[0].id} onChange={event=>setGroupId(event.target.value)}>{groups.map(group=><option key={group.id} value={group.id}>{group.name}</option>)}</select></label>:<label>分类组名称<input required maxLength={100} disabled={busy} value={groupName} onChange={event=>setGroupName(event.target.value)}/></label>)}
      <label>{kind==='tags'?'标签名称':'合集名称'}<input required maxLength={kind==='tags'?100:200} disabled={busy} value={name} onChange={event=>setName(event.target.value)}/></label>
      <p>创建后会选中此项，点击“加入所选”完成整理。</p>
      <button className="secondary" disabled={busy||!name.trim()||(kind==='tags'&&!groups.length&&!groupName.trim())}>{busy?'创建中…':'创建并选中'}</button>
      <button type="button" disabled={busy} onClick={()=>setCreating(false)}>取消创建</button>
    </form>}
    {kind==='collection'&&existing.length>0&&selected.length>0&&!existing.includes(selected[0])&&<p role="note">加入所选后，将保留此视频已有的合集归属。</p>}
    {error&&<p role="alert">{errorStage==='load'?'读取失败：':errorStage==='create'?'创建失败：':'保存失败：'}{error}{errorStage==='load'&&<button disabled={busy||loading} onClick={()=>setRevision(v=>v+1)}>重新加载</button>}</p>}
    <button className="primary" disabled={busy||loading||creating||!selected.length||Boolean(error&&errorStage==='load')} onClick={()=>void save()}>{busy?'处理中…':error&&errorStage==='save'?'重试保存':'加入所选'}</button>
  </Sheet>;
}
