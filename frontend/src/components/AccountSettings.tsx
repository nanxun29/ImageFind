import {useEffect,useState,type FormEvent} from 'react';
import {api} from '../api';
import {OidcSettings} from '../OidcSettings';
import {AsyncNotice} from './ui/primitives';

export function AccountSettings(){
  const [nickname,setNickname]=useState(''),[loading,setLoading]=useState(true),[busy,setBusy]=useState(false),[error,setError]=useState(''),[message,setMessage]=useState('');
  const [password,setPassword]=useState({current_password:'',new_password:'',confirm:''});
  const [revision,setRevision]=useState(0);
  useEffect(()=>{const controller=new AbortController();setLoading(true);setError('');void api<{nickname:string}>('/profile',{signal:controller.signal}).then(value=>setNickname(value.nickname||'')).catch(reason=>{if(!controller.signal.aborted)setError((reason as Error).message)}).finally(()=>{if(!controller.signal.aborted)setLoading(false)});return()=>controller.abort()},[revision]);
  async function save(event:FormEvent,changePassword=false){
    event.preventDefault();setError('');setMessage('');
    if(changePassword&&password.new_password!==password.confirm){setError('两次输入的新密码不一致');return;}
    setBusy(true);
    try{
      await api(changePassword?'/profile/password':'/profile',{method:'PATCH',body:JSON.stringify(changePassword?{current_password:password.current_password,new_password:password.new_password}:{nickname:nickname.trim()})});
      setMessage(changePassword?'密码已修改，请重新登录':'昵称已保存');
      if(changePassword)window.location.reload();
    }catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  return <div className="account-settings">
    {loading?<AsyncNotice compact label="正在读取账户…"/>:<form onSubmit={event=>void save(event)}><h3>账户资料</h3><label>昵称<input required minLength={1} maxLength={60} value={nickname} onChange={event=>setNickname(event.target.value)}/></label><button className="primary" disabled={busy}>保存昵称</button></form>}
    {error&&<div className="error banner" role="alert"><span>{error}</span><button type="button" className="secondary" onClick={()=>setRevision(value=>value+1)}>重新读取</button></div>}
    {message&&<p role="status">{message}</p>}
    <form onSubmit={event=>void save(event,true)}><h3>账户密码</h3>
      <label>当前密码<input required autoComplete="current-password" type="password" value={password.current_password} onChange={event=>setPassword({...password,current_password:event.target.value})}/></label>
      <label>新密码<input required autoComplete="new-password" type="password" minLength={10} value={password.new_password} onChange={event=>setPassword({...password,new_password:event.target.value})}/></label>
      <label>确认新密码<input required autoComplete="new-password" type="password" minLength={10} value={password.confirm} onChange={event=>setPassword({...password,confirm:event.target.value})}/></label>
      <p className="muted">修改 ImageFind 密码后，所有设备需要重新登录；不会修改飞牛账户密码。</p><button className="secondary" disabled={busy}>修改密码并重新登录</button>
    </form><OidcSettings/>
  </div>;
}
