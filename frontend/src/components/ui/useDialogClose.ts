import {useCallback,useEffect,useRef,type RefObject} from 'react';

/** Keep positioning transforms intact during surface motion. */
export function useDialogClose(ref:RefObject<HTMLDialogElement|null>){
 const timer=useRef<ReturnType<typeof setTimeout>|null>(null);
 useEffect(()=>()=>{if(timer.current)clearTimeout(timer.current)},[]);
 return useCallback((close:()=>void)=>{
  if(timer.current)return;
  if(window.matchMedia('(prefers-reduced-motion: reduce)').matches){close();return}
  ref.current?.setAttribute('data-closing','true');
  timer.current=setTimeout(()=>{timer.current=null;close()},150);
 },[ref]);
}
