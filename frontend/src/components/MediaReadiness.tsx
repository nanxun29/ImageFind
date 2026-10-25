import {useEffect,useState} from 'react';
import {api} from '../api';

type Media={id:string;available?:boolean;playback_url?:string;index_state?:Record<string,string>};
const states:Record<string,string>={ready:'已就绪',pending:'待处理',failed:'处理失败',outdated:'待更新',unavailable:'当前不可用'};
export function MediaReadiness({videoId,onPlay,onTasks}:{videoId?:string|null;onPlay:(id:string)=>void;onTasks:()=>void}){
  const [media,setMedia]=useState<Media|null>(null),[error,setError]=useState(''),[revision,setRevision]=useState(0);
  useEffect(()=>{
    const controller=new AbortController();setMedia(null);setError('');
    if(videoId)void api<Media>(`/videos/${encodeURIComponent(videoId)}`,{signal:controller.signal})
      .then(value=>{if(!controller.signal.aborted)setMedia(value)})
      .catch(reason=>{if(!controller.signal.aborted)setError((reason as Error).message)});
    return()=>controller.abort();
  },[videoId,revision]);
  return <section className="media-readiness" aria-label="媒体处理状态">
    <h3>媒体处理状态</h3>
    {!videoId?<p>媒体关联正在确认，可在任务中心查看处理进度。</p>:error?<p role="alert">暂时无法确认媒体状态：{error}<button className="secondary" onClick={()=>setRevision(value=>value+1)}>重新读取状态</button></p>:!media?<p role="status">正在确认媒体状态…</p>:<>
      <dl className="transfer-detail-list"><div><dt>媒体记录</dt><dd>已入库</dd></div><div><dt>播放入口</dt><dd>{media.available&&media.playback_url?'可用':'暂不可用'}</dd></div>
        {Object.entries({visual:'AI 画面检索',ocr:'画面文字检索',faces:'人物检索'}).map(([key,label])=><div key={key}><dt>{label}</dt><dd>{states[media.index_state?.[key]||'']||'正在确认'}</dd></div>)}
      </dl>
      <p>检索处理与播放分开进行，传输完成不表示 AI 检索已就绪。</p>
      {media.available&&media.playback_url&&<button className="primary" onClick={()=>onPlay(media.id)}>打开视频</button>}
    </>}
    <button className="secondary" onClick={onTasks}>查看处理任务</button>
  </section>;
}
