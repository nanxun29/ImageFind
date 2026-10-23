import {isValidElement,useLayoutEffect,useRef,useState,type ReactNode} from 'react';

/** Measure natural card heights without mounting the entire directory. */
export function WindowedPeople<T>({items,render}:{items:T[];render:(item:T)=>ReactNode}){
 const root=useRef<HTMLDivElement>(null),[window,setWindow]=useState({columns:1,start:0,end:6,rowHeight:210});
 useLayoutEffect(()=>{
  const node=root.current;if(!node)return;let frame=0;
  const measure=()=>{frame=0;const rect=node.getBoundingClientRect(),columns=Math.max(1,Math.floor((rect.width+16)/176));
   const cards=Array.from(node.querySelectorAll<HTMLElement>('.people-slot>article'));
   const rowHeight=Math.ceil(Math.max(194,...cards.map(card=>card.getBoundingClientRect().height)))+16;
   const start=Math.max(0,Math.floor(-rect.top/rowHeight)-3),end=Math.max(start+6,Math.ceil((innerHeight-rect.top)/rowHeight)+3);
   setWindow(old=>old.columns===columns&&old.start===start&&old.end===end&&old.rowHeight===rowHeight?old:{columns,start,end,rowHeight});};
  const update=()=>{if(!frame)frame=requestAnimationFrame(measure)};
  const resize=new ResizeObserver(update);resize.observe(node);node.querySelectorAll('.people-slot>article').forEach(card=>resize.observe(card));
  document.addEventListener('scroll',update,true);globalThis.addEventListener('resize',update);measure();
  return()=>{cancelAnimationFrame(frame);resize.disconnect();document.removeEventListener('scroll',update,true);globalThis.removeEventListener('resize',update)};
 },[items,window.start,window.end,window.columns]);
 const rows=Math.ceil(items.length/window.columns),start=Math.min(window.start,rows),end=Math.min(window.end,rows);
 return <div ref={root} className="windowed-people" style={{height:rows*window.rowHeight,position:'relative'}}><div className="people-grid actor-grid" style={{position:'absolute',top:start*window.rowHeight,width:'100%',gridTemplateColumns:`repeat(${window.columns},minmax(0,1fr))`,gridAutoRows:window.rowHeight-16,gap:16}}>{items.slice(start*window.columns,end*window.columns).map((item,index)=>{const child=render(item);return <div className="people-slot" key={isValidElement(child)?child.key:index}>{child}</div>})}</div></div>;
}
