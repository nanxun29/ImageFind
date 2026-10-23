import {api} from './api';
export type PlaybackQuality = 'original'|'1080p'|'720p'|'480p';
export type QualityOption = {id:PlaybackQuality;label:string;width:number;height:number};
export type QualitySession = {session_id:string;status:'queued'|'preparing'|'ready'|'failed';quality:PlaybackQuality;playlist_url:string|null;source_start_ms:number;source_end_ms:number;duration_ms:number;finished:boolean;error:string|null};
export const releaseQualitySession=(id?:string)=>id?api(`/playback-sessions/${id}`,{method:'DELETE',keepalive:true}).catch(()=>{}):Promise.resolve();
export async function prepareQuality(videoId:string,quality:PlaybackQuality,startMs:number,signal:AbortSignal,onSession:(session:QualitySession)=>void){
  let session=await api<QualitySession>(`/videos/${videoId}/playback-sessions`,{method:'POST',body:JSON.stringify({quality,start_ms:Math.round(startMs)})});
  onSession(session);
  const deadline=Date.now()+180000;
  while(session.status!=='ready'){
    if(signal.aborted)throw new DOMException('Cancelled','AbortError');
    if(session.status==='failed')throw new Error(session.error||'画质准备失败');
    if(Date.now()>deadline)throw new Error('画质准备超时，请重试');
    await new Promise<void>((resolve,reject)=>{
      const done=()=>{signal.removeEventListener('abort',abort);resolve()};
      const timer=window.setTimeout(done,500);
      const abort=()=>{clearTimeout(timer);reject(new DOMException('Cancelled','AbortError'))};
      signal.addEventListener('abort',abort,{once:true});
    });
    session=await api<QualitySession>(`/playback-sessions/${session.session_id}`,{signal});
  }
  if(signal.aborted)throw new DOMException('Cancelled','AbortError');
  return session;
}

export function waitUntilPlayable(video:HTMLVideoElement,signal:AbortSignal,load=true){
  return new Promise<void>((resolve,reject)=>{
    const timeout=window.setTimeout(()=>finish(new Error('画质加载超时')),20000);
    const abort=()=>finish(new DOMException('Cancelled','AbortError'));
    const ready=()=>finish();const error=()=>finish(new Error('此画质暂时无法播放'));
    const finish=(reason?:Error)=>{clearTimeout(timeout);video.removeEventListener('canplay',ready);video.removeEventListener('error',error);signal.removeEventListener('abort',abort);if(reason)reject(reason);else resolve()};
    video.addEventListener('canplay',ready,{once:true});video.addEventListener('error',error,{once:true});signal.addEventListener('abort',abort,{once:true});
    if(signal.aborted)abort();else if(video.readyState>=3)ready();else if(load)video.load();
  });
}

export type PreviewSession = Omit<QualitySession, 'quality'> & {quality:'compatible'};
export async function preparePreview(videoId:string,startMs:number,signal:AbortSignal,onSession:(session:PreviewSession)=>void){
  let session=await api<PreviewSession>(`/videos/${videoId}/preview`,{method:'POST',body:JSON.stringify({start_ms:Math.round(startMs),wait_ready:false})});
  onSession(session);
  try {
    const deadline=Date.now()+90000;
    while(session.status!=='ready'){
      if(signal.aborted)throw new DOMException('Cancelled','AbortError');
      if(session.status==='failed')throw new Error('播放失败，请重试');
      if(Date.now()>deadline)throw new Error('加载超时，请重试');
      await new Promise<void>(resolve=>window.setTimeout(resolve,500));
      if(signal.aborted)throw new DOMException('Cancelled','AbortError');
      session=await api<PreviewSession>(`/playback-sessions/${session.session_id}`,{signal});
    }
    if(signal.aborted)throw new DOMException('Cancelled','AbortError');
    return session;
  }catch(error){await releaseQualitySession(session.session_id);throw error}
}
