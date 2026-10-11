import { useEffect, useState } from 'react';
import { MOBILE_PANEL_EVENT } from '../components/MobileShell';
export function useMobilePanel(){const [open,setOpen]=useState(false);useEffect(()=>{const show=()=>setOpen(true);window.addEventListener(MOBILE_PANEL_EVENT,show);return()=>window.removeEventListener(MOBILE_PANEL_EVENT,show)},[]);return [open,setOpen] as const;}
