import React,{useState} from 'react';
import {createRoot} from 'react-dom/client';
import {DuplicateSuggestionsPanel} from '../../src/components/DuplicateSuggestionsPanel';
import '../../src/styles.css';
import '../../src/tokens.css';
import '../../src/pages.css';
import '../../src/controls.css';
function Fixture(){
 const [played,setPlayed]=useState('');
 return <main style={{padding:16,maxWidth:1000,margin:'auto'}}><p role="status">{played}</p><DuplicateSuggestionsPanel onPlay={(id,start)=>setPlayed(`播放 ${id}：${start}`)} confirm={async()=>window.confirm('确认将选中视频移入回收站')} onChanged={()=>{}}/></main>;
}
createRoot(document.getElementById('root')!).render(<Fixture/>);
