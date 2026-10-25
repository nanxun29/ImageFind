import React from 'react';
import {createRoot} from 'react-dom/client';
import {StorageLocationsPanel} from '../../src/components/StorageLocationsPanel';
import '../../src/styles.css';
import '../../src/tokens.css';
import '../../src/pages.css';
import '../../src/controls.css';
createRoot(document.getElementById('root')!).render(<main className="panel" style={{maxWidth:1000,margin:'16px auto',padding:16}}><StorageLocationsPanel onPlay={()=>{}} confirm={async()=>false} onChanged={()=>{}}/></main>);
