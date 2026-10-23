import {useEffect,useState} from 'react';
import {useDirectoryPage} from '../hooks/useDirectoryPage';
import {Select} from './ui/Select';

type Identity={id:string;name:string};
export function PagedIdentitySelect({kind,label,value,onChange,exclude,seed=[]}:{kind:'people'|'actors';label:string;value:string;onChange:(id:string)=>void;exclude?:string;seed?:Identity[]}){
 const [query,setQuery]=useState(''),[search,setSearch]=useState(''),[known,setKnown]=useState<Identity[]>(seed);
 useEffect(()=>{const timer=setTimeout(()=>setSearch(query),250);return()=>clearTimeout(timer)},[query]);
 const page=useDirectoryPage<Identity>(`/${kind}/page?q=${encodeURIComponent(search)}`);
 useEffect(()=>{setKnown(old=>[...old,...page.items.filter(item=>!old.some(value=>value.id===item.id))])},[page.items]);
 const rows=page.items.filter(item=>item.id!==exclude),selected=known.find(item=>item.id===value);
 return <fieldset className="identity-picker"><legend>{label}</legend><input aria-label={`搜索${label}`} placeholder="输入名称搜索" value={query} onChange={event=>setQuery(event.target.value)}/><Select aria-label={label} value={value} onChange={event=>onChange(event.target.value)}><option value="">请选择</option>{value&&!rows.some(item=>item.id===value)&&<option value={value}>{selected?.name||'当前关联人物'}</option>}{rows.map(item=><option key={item.id} value={item.id}>{item.name}</option>)}</Select><div role="status">{page.busy?'正在加载候选…':page.error?<><span>{page.error}</span><button type="button" onClick={page.more}>重试</button></>:page.next?<button type="button" onClick={page.more}>加载更多候选</button>:null}</div></fieldset>;
}
