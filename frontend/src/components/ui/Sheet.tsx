import { type ReactNode, useEffect, useRef } from 'react';
import { createPortal } from 'react-dom';
import { X } from "./Icons";

export function Sheet({title,onClose,children,className=''}:{title:string;onClose:()=>void;children:ReactNode;className?:string}){
  const ref=useRef<HTMLDialogElement>(null),close=useRef(onClose);
  useEffect(()=>{close.current=onClose},[onClose]);
  useEffect(()=>{const previous=document.activeElement as HTMLElement|null;const d=ref.current!;d.showModal();const initial=d.querySelector<HTMLElement>('[autofocus],input:not([type=hidden]):not(:disabled),textarea:not(:disabled)')||d.querySelector<HTMLElement>('header h2');if(initial){if(initial.tagName==='H2')initial.tabIndex=-1;initial.focus({preventScroll:true})}const media=matchMedia('(max-width:720px)'),changed=()=>close.current();media.addEventListener('change',changed);return()=>{d.close();media.removeEventListener('change',changed);(previous?.isConnected?previous:document.querySelector<HTMLElement>(".mobile-top-avatar,.topbar .avatar"))?.focus({preventScroll:true})}},[]);
  return createPortal(<dialog ref={ref} className={`ui-sheet ${className}`} aria-label={title} onCancel={e=>{e.preventDefault();e.stopPropagation();close.current()}} onClick={e=>{if(e.target===e.currentTarget){const r=e.currentTarget.getBoundingClientRect();if(e.clientY<r.top||e.clientX<r.left||e.clientX>r.right)close.current()}}}><header><h2>{title}</h2><button type="button" className="icon-button sheet-close" aria-label="关闭" onClick={onClose}><X/></button></header><div className="ui-sheet-body">{children}</div></dialog>,document.body);
}

