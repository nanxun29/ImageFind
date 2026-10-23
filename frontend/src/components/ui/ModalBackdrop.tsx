import {useDialogClose} from './useDialogClose';
import {useOverlayViewport} from './overlayGeometry';
import {type HTMLAttributes, useEffect, useRef} from 'react';
import {createPortal} from 'react-dom';

/** All legacy forms join the same native top layer as Sheet, including children. */
export function ModalBackdrop({children,...props}:HTMLAttributes<HTMLDialogElement>){
 const ref=useRef<HTMLDialogElement>(null);
 useOverlayViewport(ref);
 const animateClose=useDialogClose(ref);
 const replay=useRef(false);
 useEffect(()=>{
  const previous=document.activeElement as HTMLElement|null,d=ref.current!;
  d.showModal();
  const form=d.querySelector<HTMLElement>('.dialog')!,heading=form?.querySelector<HTMLElement>('h2');
  if(form){if(!form.hasAttribute('role'))form.setAttribute('role','dialog');form.setAttribute('aria-modal','true');if(!form.hasAttribute('aria-label')&&heading)form.setAttribute('aria-label',heading.textContent||'弹窗');}
  const input=form?.querySelector<HTMLElement>('[autofocus],input:not([type=hidden]):not(:disabled),textarea:not(:disabled)');
  if(input)input.focus({preventScroll:true});else if(heading){heading.tabIndex=-1;heading.focus({preventScroll:true});}
  return()=>{d.close();if(previous?.isConnected)previous.focus({preventScroll:true})};
 },[]);
 const dismiss=()=>animateClose(()=>{replay.current=true;ref.current?.querySelector<HTMLButtonElement>('.dialog > header button.icon-button:not(:disabled)')?.click();replay.current=false});
 return createPortal(<dialog {...props} ref={ref} role="presentation" onClickCapture={event=>{
  props.onClickCapture?.(event);
  if(replay.current||event.defaultPrevented)return;
  const button=(event.target as HTMLElement).closest<HTMLButtonElement>('.dialog > header button.icon-button,.dialog > footer button.secondary');
  const closing=button?.matches('.dialog > header button.icon-button')||/^(取消|关闭|后台继续)$/.test(button?.textContent?.trim()||'');
  if(button&&closing&&!button.disabled){event.preventDefault();event.stopPropagation();animateClose(()=>{replay.current=true;button.click();replay.current=false})}
 }} onClick={event=>{props.onClick?.(event);if(!event.defaultPrevented&&event.target===event.currentTarget)dismiss()}} onCancel={event=>{event.preventDefault();event.stopPropagation();dismiss()}}>{children}</dialog>,document.body);
}
