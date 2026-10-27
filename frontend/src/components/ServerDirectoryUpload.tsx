import {useState} from 'react';
import {AlertCircle, ChevronUp, Folder, RefreshCw, Upload} from 'lucide-react';
import {api} from '../api';
import {Select} from './ui/Select';

type Directory = {path:string;parent:string|null;directories:{name:string;path:string}[]};
type Preview = {path:string;count:number;size_bytes:number;collections:string[];skipped:{path:string;error:string}[]};

export function ServerDirectoryUpload({sources,onQueued}:{sources:{id:string;name:string}[];onQueued:()=>void}){
  const [source,setSource]=useState(sources[0]?.id||'');
  const [path,setPath]=useState('');
  const [directory,setDirectory]=useState<Directory|null>(null);
  const [preview,setPreview]=useState<Preview|null>(null);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState('');
  const [notice,setNotice]=useState('');
  async function browse(next=path){
    setBusy(true);setError('');setPreview(null);setNotice('');
    try{const result=await api<Directory>(`/uploads/server-directory/browse?path=${encodeURIComponent(next)}`);setDirectory(result);setPath(result.path)}
    catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function inspect(){
    setBusy(true);setError('');setNotice('');setPreview(null);
    try{setPreview(await api<Preview>('/uploads/server-directory/preview',{method:'POST',body:JSON.stringify({path})}))}
    catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function start(){
    if(!preview||!source)return;
    setBusy(true);setError('');
    try{const result=await api<{count:number;job_id:string}>('/uploads/server-directory',{method:'POST',body:JSON.stringify({path:preview.path,source_id:source})});setNotice(`已创建 ${result.count} 个视频的后台批次，可在任务中心查看扫描与暂存进度，在上传中心查看转存结果。`);setPreview(null);onQueued()}
    catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  return <section className="server-directory-upload" aria-label="服务端路径上传">
    <p className="muted">选择 ImageFind 所在机器的目录。一级子目录各生成独立合集，更深目录生成分组；根目录视频不加入合集，原文件保留。单批最多 10000 个视频。</p>
    <label>服务端目录<input value={path} disabled={busy} placeholder="输入绝对路径，或浏览目录" onChange={event=>{setPath(event.target.value);setPreview(null);setDirectory(null)}}/></label>
    <div className="server-directory-actions"><button className="secondary" disabled={busy} onClick={()=>void browse()}><Folder/>浏览目录</button><button className="secondary" disabled={busy||!path} onClick={()=>void inspect()}>{busy?<RefreshCw className="spin"/>:<RefreshCw/>}预览视频</button></div>
    {directory&&<div className="server-directory-list" aria-label="服务端子目录">{directory.parent&&<button className="secondary" disabled={busy} onClick={()=>void browse(directory.parent!)}><ChevronUp/>上一级</button>}{directory.directories.map(item=><button className="secondary" disabled={busy} key={item.path} onClick={()=>void browse(item.path)}><Folder/><span>{item.name}</span></button>)}{!directory.directories.length&&<p className="muted">没有可浏览的子目录，可预览当前目录中的视频。</p>}</div>}
    <label>目标媒体库<Select value={source} disabled={busy} onChange={event=>setSource(event.target.value)}>{sources.map(item=><option key={item.id} value={item.id}>{item.name}</option>)}</Select></label>
    {preview&&<div className="server-directory-preview"><strong>{preview.count} 个视频 · {(preview.size_bytes/1024**3).toFixed(2)} GB</strong><p>{preview.collections.length?`将生成 ${preview.collections.length} 个合集：${preview.collections.join('、')}`:'视频将加入媒体库，不生成合集'}</p>{preview.skipped.length>0&&<p className="muted">已跳过 {preview.skipped.length} 项：{preview.skipped.map(item=>`${item.path}（${item.error}）`).join('；')}</p>}<button className="primary" disabled={busy||!preview.count||!source} onClick={()=>void start()}><Upload/>开始后台上传</button></div>}
    {error&&<p className="error" role="alert"><AlertCircle/>{error}</p>}{notice&&<p role="status">{notice}</p>}
  </section>;
}
