import {useLayoutEffect,type RefObject} from 'react';

export function visibleViewport(){
 const v=window.visualViewport;
 const left=v?.offsetLeft??0,top=v?.offsetTop??0,width=v?.width??innerWidth,height=v?.height??innerHeight;
 return {left,top,width,height,right:left+width,bottom:top+height};
}
export function anchorPosition(rect:DOMRect,desiredWidth:number,desiredHeight:number,align:'start'|'end'='start'){
 const v=visibleViewport(),gap=6,edge=12;
 const width=Math.min(desiredWidth,Math.max(0,v.width-edge*2));
 const below=Math.max(0,v.bottom-edge-rect.bottom-gap),above=Math.max(0,rect.top-v.top-edge-gap);
 const down=below>=desiredHeight||below>=above;
 const height=Math.min(desiredHeight,down?below:above);
 const left=Math.max(v.left+edge,Math.min(align==='end'?rect.right-width:rect.left,v.right-edge-width));
 const top=Math.max(v.top+edge,Math.min(down?rect.bottom+gap:rect.top-gap-height,v.bottom-edge-height));
 return {left,top,width,height};
}
export function useOverlayViewport(ref:RefObject<HTMLElement|null>){
 useLayoutEffect(()=>{
  const update=()=>{const node=ref.current;if(!node)return;const v=visibleViewport();for(const key of ['left','top','width','height'] as const)node.style.setProperty(`--overlay-${key}`,`${v[key]}px`)};
  update();window.addEventListener('resize',update);const v=window.visualViewport;v?.addEventListener('resize',update);v?.addEventListener('scroll',update);
  return()=>{window.removeEventListener('resize',update);v?.removeEventListener('resize',update);v?.removeEventListener('scroll',update)};
 },[ref]);
}
