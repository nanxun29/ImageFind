import {defineStore} from 'pinia'
import {computed,reactive,ref} from 'vue'
import {api,ApiError,setCSRF,requestID,type Location,type Connection,type Entry,type Task} from './api'
export type Pane={location:Location;rows:Entry[];total:number;more:boolean;query:string;recursive:boolean;sort:string;desc:boolean;selected:string[];loading:boolean;error:string;capabilities:{write:boolean;cut:boolean;reason?:string};history:Location[]}
const createPane=():Pane=>({location:{kind:'local',path:''},rows:[],total:0,more:false,query:'',recursive:false,sort:'name',desc:false,selected:[],loading:false,error:'',capabilities:{write:false,cut:false},history:[]})
export const paneKey=(p:Pane)=>JSON.stringify([p.location,p.query,p.recursive,p.sort,p.desc])
export const useWorkspace=defineStore('workspace',()=>{
 const authed=ref(false),ready=ref(false),roots=ref<{id:string;name:string}[]>([]),connections=ref<Connection[]>([]),tasks=ref<Task[]>([]),active=ref(0),eventError=ref(false),version=ref('0.1.1')
 const panes=reactive([createPane(),createPane()]);const clipboard=ref<{source:Location;entries:Entry[];cut:boolean;taskID?:string}|null>(null);let events:EventSource|undefined
 const activePane=computed(()=>panes[active.value]!)
 const sessionExpired=ref(false)
 const controllers:(AbortController|undefined)[]=[],sequences=[0,0],loadedKeys=['',''];let probing=false,filesVisited=false
 function persist(){localStorage.setItem('transfer-panes:v1',JSON.stringify(panes.map(p=>({location:p.location,query:p.query,sort:p.sort,desc:p.desc,recursive:p.recursive}))))}
 async function refreshLocations(){const data=await api<{roots:{id:string;name:string}[];connections:Connection[]}>('locations');roots.value=data.roots;connections.value=data.connections;for(const p of panes){if(p.location.kind==='local'&&!roots.value.some(r=>r.id===p.location.root_id))p.location={kind:'local',root_id:roots.value[0]?.id,path:''}}}
 async function boot(){try{const session=await api('auth/session');setCSRF(session.csrf);version.value=session.version;authed.value=true;await initialize()}catch{authed.value=false}finally{ready.value=true}}
 async function initialize(){try{const saved=JSON.parse(localStorage.getItem('transfer-panes:v1')||'null');if(Array.isArray(saved))saved.slice(0,2).forEach((v,i)=>{if(v?.location&&typeof v.location.path==='string')Object.assign(panes[i]!,{location:v.location,query:typeof v.query==='string'?v.query:'',sort:['name','size','type','modified'].includes(v.sort)?v.sort:'name',desc:!!v.desc,recursive:!!v.recursive})})}catch{};await refreshLocations();await Promise.all(panes.map((_,i)=>load(i)));connectEvents()}
 function expire(){events?.close();controllers.forEach(c=>c?.abort());sessionExpired.value=true;authed.value=false;setCSRF('')}
 function connectEvents(){events?.close();events=new EventSource('/api/v1/events');events.onmessage=(event)=>{try{const value=JSON.parse(event.data);if(!Array.isArray(value)||value.some(t=>!t||typeof t.id!=='string'||typeof t.status!=='string'||!Array.isArray(t.entries)||!t.source||!t.target))throw new Error('Invalid task event');const changed=value.filter(t=>['completed','failed','cancelled'].includes(t.status)&&tasks.value.some(previous=>previous.id===t.id&&previous.status!==t.status));tasks.value=value;eventError.value=false;if(changed.length)panes.forEach((pane,index)=>{if(changed.some(task=>[task.source,task.target].some(location=>location.kind===pane.location.kind&&location.root_id===pane.location.root_id&&location.connection_id===pane.location.connection_id&&location.archive_id===pane.location.archive_id)))void load(index)})}catch{eventError.value=true;return}const clip=clipboard.value;if(clip?.cut&&clip.taskID){const task=tasks.value.find(t=>t.id===clip.taskID);if(task){clip.entries=clip.entries.filter(entry=>!task.plan?.some(item=>item.path===entry.path&&item.source_deleted));if(!clip.entries.length)clipboard.value=null}}};events.onerror=async()=>{eventError.value=true;if(probing)return;probing=true;try{await api('auth/session')}catch(e){if(e instanceof ApiError&&e.status===401)expire()}finally{probing=false}}}
 async function login(password:string){const data=await api('auth/login','POST',{password});setCSRF(data.csrf);sessionExpired.value=false;authed.value=true;await initialize()}
 async function logout(){await api('auth/logout','POST',{});events?.close();controllers.forEach(c=>c?.abort());sessionExpired.value=false;authed.value=false;clipboard.value=null;setCSRF('')}
 async function load(index:number,append=false){
  const p=panes[index]!,key=paneKey(p);if(append&&(p.loading||loadedKeys[index]!==key))return
  controllers[index]?.abort();const controller=new AbortController();controllers[index]=controller;const sequence=(sequences[index]||0)+1;sequences[index]=sequence
  if(loadedKeys[index]!==key){p.rows=[];p.selected=[];p.total=0;p.more=false;p.capabilities={write:false,cut:false}}
  if(!p.location.root_id&&p.location.kind==='local'){p.rows=[];p.loading=false;return}
  p.loading=true;p.error=''
  try{const params=new URLSearchParams({location:JSON.stringify(p.location),q:p.query,recursive:String(p.recursive),sort:p.sort,desc:String(p.desc),offset:String(append?p.rows.length:0),limit:'200'});const data=await api('entries?'+params,'GET',undefined,{},controller.signal)
   if(sequence!==sequences[index]||key!==paneKey(p))return
   p.rows=append?Array.from(new Map([...p.rows,...data.items].map((entry:Entry)=>[entry.path,entry])).values()) as Entry[]:data.items
   p.selected=p.selected.filter(path=>p.rows.some(row=>row.path===path));p.total=data.total;p.more=data.more;p.capabilities=data.capabilities;loadedKeys[index]=key;persist()
  }catch(error){if(sequence!==sequences[index]||key!==paneKey(p)||controller.signal.aborted)return;if(error instanceof ApiError&&error.status===401)expire();else p.error=(error as Error).message}
  finally{if(sequence===sequences[index])p.loading=false}
 }
 async function enterFiles(){if(!filesVisited){filesVisited=true;return}await Promise.all(panes.map((_,index)=>load(index)))}
 async function navigate(index:number,location:Location){const p=panes[index]!;p.history.push({...p.location});p.location={...location};p.query='';p.selected=[];await load(index)}
 function locationName(l:Location){if(l.kind==='archive')return l.archive_name||'压缩包';if(l.kind==='local')return roots.value.find(r=>r.id===l.root_id)?.name||(l.root_id?'位置已移除':'主机目录');return connections.value.find(c=>c.id===l.connection_id)?.name||'位置已移除'}
 function selected(index=active.value){const p=panes[index]!;return p.rows.filter(e=>p.selected.includes(e.path))}
 function copy(cut:boolean){const p=activePane.value;const entries=selected();if(!entries.length)return;if(cut&&!p.capabilities.cut)throw new Error(p.capabilities.reason||'此位置仅支持复制');clipboard.value={source:{...p.location},entries:entries.map(e=>({...e})),cut};p.selected=[]}
 async function submit(action:string,entries:Entry[],source:Location,target?:Location,name?:string,conflict='rename'){const task=await api<Task>('tasks','POST',{action,source,target:target||source,entries,name:name||(entries.length===1?entries[0]!.name:`${entries.length} 项文件`),conflict,request_id:requestID()});tasks.value=[task,...tasks.value.filter(t=>t.id!==task.id)];return task}
 return {authed,ready,roots,connections,tasks,active,activePane,eventError,sessionExpired,version,panes,clipboard,boot,login,logout,refreshLocations,load,enterFiles,navigate,locationName,selected,copy,submit,persist}
})
