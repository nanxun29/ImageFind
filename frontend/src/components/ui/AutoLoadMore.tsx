import {useEffect, useRef} from 'react';
import {AsyncNotice} from './primitives';

/** Observe the actual scroll container (including clipped ancestors). */
export function AutoLoadMore({hasMore,busy,error,onLoad,showEnd=true,active=true,showLoading=true}:{hasMore:boolean;busy:boolean;showLoading?:boolean;active?:boolean;error?:string;showEnd?:boolean;onLoad:()=>void|Promise<void>}) {
  const marker=useRef<HTMLDivElement>(null);
  useEffect(()=>{
    const target=marker.current;
    if(!target||!active||!hasMore||busy||error)return;
    let fired=false;
    const observer=new IntersectionObserver(entries=>{
      if(!fired&&entries.some(entry=>entry.isIntersecting)){
        fired=true;
        observer.disconnect();
        void onLoad();
      }
    },{rootMargin:'0px 0px 400px 0px'});
    observer.observe(target);
    return ()=>observer.disconnect();
  },[hasMore,busy,error,onLoad,active]);
  return <div ref={marker} className="auto-load-more" style={{minHeight:44,display:'grid',placeItems:'center'}}>
    {busy?(showLoading?<AsyncNotice compact label="正在加载…"/>:null):error?<button type="button" className="secondary" onClick={()=>void onLoad()}>重试</button>:!hasMore&&showEnd?<span className="muted">已显示全部</span>:null}
  </div>;
}
