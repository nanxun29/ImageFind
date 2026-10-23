import React from 'react';
import {createRoot} from 'react-dom/client';
import {MediaBrowser} from '../../src/components/MediaBrowser';
import '../../src/styles.css';
import '../../src/tokens.css';
import '../../src/mobile-nav.css';
import '../../src/pages.css';
import '../../src/controls.css';

createRoot(document.getElementById('root')!).render(<MediaBrowser sources={[]} groups={[]} tagId="" onTag={()=>{}}
  onPlay={()=>{}} masked={false} onManage={()=>{}} onUpload={()=>{}} onChanged={()=>{}} onMessage={()=>{}}/>);
