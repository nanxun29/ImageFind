import {useEffect,useState} from 'react';
import {api} from '../api';
import {Select} from './ui/Select';

export type DownloadProxyValue={mode:'inherit'|'direct'|'custom';enabled:boolean;url:string;username:string;password?:string;has_password?:boolean;clear_password?:boolean};
export const defaultDownloadProxy:DownloadProxyValue={mode:'inherit',enabled:false,url:'',username:''};
export function DownloadProxyFields({value,onChange,global=false}:{value:DownloadProxyValue;onChange:(v:DownloadProxyValue)=>void;global?:boolean}){
  const custom=global?value.enabled:value.mode==='custom';
  return <fieldset className="download-proxy-fields"><legend>{global?'全局后台下载代理':'本任务代理'}</legend>
    {global?<label><input type="checkbox" checked={value.enabled} onChange={e=>onChange({...value,enabled:e.target.checked})}/>启用 HTTP 下载代理</label>:<label>连接方式<Select value={value.mode} onChange={e=>onChange({...value,mode:e.target.value as DownloadProxyValue['mode']})}><option value="inherit">继承全局设置</option><option value="direct">直接连接</option><option value="custom">自定义 HTTP 代理</option></Select></label>}
    {custom&&<><label>代理地址<input type="url" placeholder="http://proxy.example:8080" value={value.url} onChange={e=>onChange({...value,url:e.target.value})}/></label><label>用户名（可选）<input autoComplete="off" value={value.username} onChange={e=>onChange({...value,username:e.target.value})}/></label><label>密码（可选）<input type="password" autoComplete="new-password" placeholder={value.has_password?'已保存；留空保持不变':'可留空'} value={value.password||''} onChange={e=>onChange({...value,password:e.target.value||undefined})}/></label>{value.has_password&&<label><input type="checkbox" checked={Boolean(value.clear_password)} onChange={e=>onChange({...value,clear_password:e.target.checked})}/>清除已保存的密码</label>}</>}
    <small>用于 HTTP、HTTPS 和 FTP 下载；BT 对等连接不保证经过代理。修改后在下次启动或恢复下载时生效。</small>
  </fieldset>;
}
export function GlobalDownloadProxy(){
  const [value,setValue]=useState(defaultDownloadProxy),[ready,setReady]=useState(false),[busy,setBusy]=useState(false),[message,setMessage]=useState('');
  useEffect(()=>{void api<DownloadProxyValue>('/downloads/proxy').then(v=>{setValue(v);setReady(true)}).catch(e=>setMessage(e.message))},[]);
  return <section className="global-download-proxy"><h3>后台下载代理</h3><DownloadProxyFields value={value} onChange={setValue} global/><button type="button" className="secondary" disabled={!ready||busy} onClick={async()=>{setBusy(true);try{setValue(await api<DownloadProxyValue>('/downloads/proxy',{method:'PATCH',body:JSON.stringify(value)}));setMessage('后台下载代理已保存')}catch(e){setMessage((e as Error).message)}finally{setBusy(false)}}}>保存代理设置</button>{message&&<p role="status">{message}</p>}</section>;
}
