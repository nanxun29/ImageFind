import {useEffect,useLayoutEffect,useId,useRef,useState} from 'react';
import {createPortal} from 'react-dom';
import {MoreHorizontal,Film,Pencil} from './ui/Icons';
import {anchorPosition} from './ui/overlayGeometry';

export function CategoryMenu({name,onExamples,onEdit}:{name:string;onExamples:()=>void;onEdit:()=>void}){
 const id=useId(),trigger=useRef<HTMLButtonElement>(null),menu=useRef<HTMLDivElement>(null),[open,setOpen]=useState(false);
 const close=(restore=false)=>{setOpen(false);if(restore)trigger.current?.focus({preventScroll:true})};
 useEffect(()=>{
  const outside=(event:PointerEvent)=>{if(!trigger.current?.contains(event.target as Node)&&!menu.current?.contains(event.target as Node))setOpen(false)};
  const other=(event:Event)=>{if((event as CustomEvent).detail!==id)setOpen(false)};
  document.addEventListener('pointerdown',outside);document.addEventListener('imagefind-category-menu',other);
  return()=>{document.removeEventListener('pointerdown',outside);document.removeEventListener('imagefind-category-menu',other)};
 },[id]);
 useLayoutEffect(()=>{
  const panel=menu.current;if(!open||!panel)return;
  panel.showPopover();
  const place=()=>{if(!trigger.current)return;const p=anchorPosition(trigger.current.getBoundingClientRect(),200,Math.min(320,panel.scrollHeight),'end');Object.assign(panel.style,{left:`${p.left}px`,top:`${p.top}px`,width:`${p.width}px`,maxHeight:`${p.height}px`})};
  place();panel.querySelector<HTMLButtonElement>('button')?.focus({preventScroll:true});
  const scroll=(event:Event)=>{if(!panel.contains(event.target as Node))place()};
  window.addEventListener('resize',place);window.addEventListener('scroll',scroll,true);window.visualViewport?.addEventListener('resize',place);window.visualViewport?.addEventListener('scroll',place);
  return()=>{window.removeEventListener('resize',place);window.removeEventListener('scroll',scroll,true);window.visualViewport?.removeEventListener('resize',place);window.visualViewport?.removeEventListener('scroll',place)};
 },[open]);
 const choose=(action:()=>void)=>{close(true);action()};
 return <><button ref={trigger} type="button" className="category-menu-trigger" aria-label={`分类菜单 ${name}`} aria-expanded={open} aria-haspopup="menu" aria-controls={open?id:undefined} onClick={()=>{if(!open)document.dispatchEvent(new CustomEvent('imagefind-category-menu',{detail:id}));setOpen(!open)}}><MoreHorizontal/></button>
 {open&&createPortal(<div id={id} ref={menu} popover="manual" className="category-action-popover" role="menu" aria-label={`${name}操作`} onKeyDown={event=>{
  if(event.key==='Escape'){event.preventDefault();event.stopPropagation();close(true)}
  else if(event.key==='Tab')close();
  else if(['ArrowDown','ArrowUp','Home','End'].includes(event.key)){event.preventDefault();const buttons=Array.from(menu.current!.querySelectorAll<HTMLButtonElement>('button'));const current=buttons.indexOf(document.activeElement as HTMLButtonElement);buttons[event.key==='Home'?0:event.key==='End'?buttons.length-1:(current+(event.key==='ArrowDown'?1:-1)+buttons.length)%buttons.length]?.focus()}
 }}><button type="button" role="menuitem" onClick={()=>choose(onExamples)}><Film/>添加示例视频</button><button type="button" role="menuitem" onClick={()=>choose(onEdit)}><Pencil/>编辑分类</button></div>,document.body)}</>;
}
