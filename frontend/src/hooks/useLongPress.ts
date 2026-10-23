import {useEffect,useRef,type PointerEvent,type MouseEvent} from 'react';

/** Share the same item menu between touch hold, right click and the visible more button. */
export function useLongPress<T>(open:(item:T)=>void,disabled=false){
  const timer=useRef<number|undefined>(undefined),origin=useRef({x:0,y:0}),consumed=useRef(false);
  const cancel=()=>window.clearTimeout(timer.current);
  useEffect(()=>()=>window.clearTimeout(timer.current),[]);
  return (item:T)=>({
    onPointerDown(event:PointerEvent<HTMLElement>){
      consumed.current=false;cancel();
      if(disabled||event.pointerType==='mouse')return;
      origin.current={x:event.clientX,y:event.clientY};
      timer.current=window.setTimeout(()=>{consumed.current=true;open(item)},500);
    },
    onPointerMove(event:PointerEvent<HTMLElement>){if(Math.hypot(event.clientX-origin.current.x,event.clientY-origin.current.y)>8)cancel()},
    onPointerUp:cancel,onPointerCancel:cancel,
    onClickCapture(event:MouseEvent<HTMLElement>){if(consumed.current){event.preventDefault();event.stopPropagation();consumed.current=false}},
    onContextMenu(event:MouseEvent<HTMLElement>){if(!disabled){event.preventDefault();cancel();open(item)}},
  });
}
