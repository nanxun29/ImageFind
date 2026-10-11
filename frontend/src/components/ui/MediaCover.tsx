import {type CSSProperties,useState} from "react";
import {appMediaUrl} from "../../api";
import {RefreshCw,AlertCircle,Film} from "./Icons";

export function MediaCover({ src, title, loading="lazy" }: { src?: string; title: string; loading?: "eager"|"lazy" }) {
  const url=appMediaUrl(src);
  const [settled,setSettled]=useState<{url:string;state:"loaded"|"error"}|null>(null);
  const state: "loading"|"loaded"|"error"|"missing"=!url?"missing":settled?.url===url?settled.state:"loading";
  return <span className={`thumb-media ${state}`} style={{"--cover-image":url?`url(${JSON.stringify(url)})`:"none"} as CSSProperties}>
    {url&&<img key={url} src={url} alt={title} loading={loading} className="thumb-image" onLoad={()=>setSettled({url,state:"loaded"})} onError={()=>setSettled({url,state:"error"})}/>}
    {state!=="loaded"&&<span className={`thumb-placeholder ${state}`} role="status" aria-live="polite">{state==="loading"?<RefreshCw className="spin"/>:state==="error"?<AlertCircle/>:<Film/>}<small>{state==="loading"?"封面加载中":state==="error"?"封面加载失败":"暂无封面"}</small></span>}
  </span>;
}
