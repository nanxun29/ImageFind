import React, {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {MediaReadiness} from '../../src/components/MediaReadiness';
import {VideoOrganizeDialog} from '../../src/components/ui/VideoOrganizeDialog';
import '../../src/styles.css';
import '../../src/tokens.css';
import '../../src/mobile-nav.css';
import '../../src/pages.css';
import '../../src/controls.css';
function Fixture(){
  const [open,setOpen]=useState(true);
  if(new URLSearchParams(location.search).has('readiness'))return open?<MediaReadiness videoId="v0" onPlay={()=>setOpen(false)} onTasks={()=>setOpen(false)}/>:<p>已打开视频</p>;
  return open?<VideoOrganizeDialog video={{id:'v0'}} kind="collection" onClose={()=>setOpen(false)} onSaved={()=>{}}/>:<p>整理完成</p>;
}
createRoot(document.getElementById('root')!).render(<Fixture/>);
