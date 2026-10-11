import {type HTMLAttributes, useEffect, useRef} from 'react';
import {createPortal} from 'react-dom';

/** All legacy forms join the same native top layer as Sheet, including children. */
export function ModalBackdrop({children,...props}:HTMLAttributes<HTMLDialogElement>){
 const ref=useRef<HTMLDialogElement>(null);
 useEffect(()=>{
  const previous=document.activeElement as HTMLElement|null,d=ref.current!;
  d.showModal();
  const form=d.querySelector<HTMLElement>('.dialog')!,heading=form?.querySelector<HTMLElement>('h2');
  if(form){if(!form.hasAttribute('role'))form.setAttribute('role','dialog');form.setAttribute('aria-modal','true');if(!form.hasAttribute('aria-label')&&heading)form.setAttribute('aria-label',heading.textContent||'弹窗');}
  const input=form?.querySelector<HTMLElement>('[autofocus],input:not([type=hidden]):not(:disabled),textarea:not(:disabled)');
  if(input)input.focus({preventScroll:true});else if(heading){heading.tabIndex=-1;heading.focus({preventScroll:true});}
  return()=>{d.close();if(previous?.isConnected)previous.focus({preventScroll:true})};
 },[]);
 const dismiss=()=>ref.current?.querySelector<HTMLButtonElement>('.dialog > header button.icon-button:not(:disabled)')?.click();
 return createPortal(<dialog {...props} ref={ref} role="presentation" onClick={event=>{props.onClick?.(event);if(!event.defaultPrevented&&event.target===event.currentTarget)dismiss()}} onCancel={event=>{event.preventDefault();event.stopPropagation();dismiss()}}>{children}</dialog>,document.body);
}
