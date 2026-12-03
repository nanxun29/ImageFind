import {test,expect} from '@playwright/test';
import {createServer,type Server} from 'node:http';
import {readFile,mkdir} from 'node:fs/promises';
import {join,resolve} from 'node:path';
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import nacl from 'tweetnacl';
import {blockNonce,type DirectManifest} from '../src/directProtocol';
import {fixtures} from './fixtures/quality-support';
const plain=Buffer.from(Array.from({length:1024*1024+251},(_,i)=>i*13%256));
const key=Buffer.from(Array.from({length:32},(_,i)=>i)),nonce=Buffer.alloc(24,21);
const encrypted=Buffer.concat([Buffer.from([82,67,76,79,78,69,0,0,...nonce]),...Array.from({length:Math.ceil(plain.length/65536)},(_,i)=>Buffer.from(nacl.secretbox(plain.subarray(i*65536,(i+1)*65536),blockNonce(nonce,i),key)))]);
let production:Server,productionOrigin:string;let cloud:Server,origin:string;let cloudReads:string[]=[];let clip:Buffer,clipEncrypted:Buffer;
test.beforeAll(async()=>{
 await mkdir('../dist/direct-acceptance',{recursive:true});
 execFileSync('ffmpeg',['-y','-loglevel','error','-f','lavfi','-i','testsrc2=size=320x180:rate=15','-t','5','-c:v','libx264','-pix_fmt','yuv420p','-movflags','+faststart','../dist/direct-acceptance/clip.mp4']);
 clip=await readFile('../dist/direct-acceptance/clip.mp4');
 clipEncrypted=Buffer.concat([Buffer.from([82,67,76,79,78,69,0,0,...nonce]),...Array.from({length:Math.ceil(clip.length/65536)},(_,i)=>Buffer.from(nacl.secretbox(clip.subarray(i*65536,(i+1)*65536),blockNonce(nonce,i),key)))]);
 cloud=createServer((req,res)=>{
  res.setHeader('Access-Control-Allow-Origin','*');res.setHeader('Access-Control-Expose-Headers','Content-Range, ETag, Last-Modified');res.setHeader('Access-Control-Allow-Headers','Range');
  if(req.method==='OPTIONS'){res.writeHead(204);res.end();return}
  cloudReads.push(req.url!);
  if(req.url==='/expired'){res.writeHead(403);res.end();return}
  const bytes=req.url==='/clip'?clipEncrypted:req.url==='/plain'?plain:encrypted;
  const match=/^bytes=(\d+)-(\d+)$/.exec(req.headers.range||'');
  if(!match){res.writeHead(400);res.end();return}
  const start=Number(match[1]),end=Number(match[2]);
  res.writeHead(206,{'Content-Range':`bytes ${start}-${end}/${bytes.length}`,'Content-Length':end-start+1,ETag:'"cloud-v1"'});res.end(bytes.subarray(start,end+1));
 });
 production=createServer(async(req,res)=>{
  const base='/app/imagefind/';const path=new URL(req.url!,'http://local').pathname;
  if(!path.startsWith(base)){res.writeHead(404);res.end();return}
  const asset=decodeURIComponent(path.slice(base.length))||'index.html';
  if(asset.startsWith('__direct_media/')){res.writeHead(410);res.end();return}
  const root=resolve('dist'),target=resolve(join(root,asset));
  if(!target.startsWith(root)){res.writeHead(404);res.end();return}
  try{let body=await readFile(target);if(asset==='index.html')body=Buffer.from(body.toString().replace('</head>',`<script>window.__IMAGEFIND_BASE__=${JSON.stringify(base)}</script></head>`));
   res.setHeader('Content-Type',asset.endsWith('.js')?'application/javascript':asset.endsWith('.css')?'text/css':asset.endsWith('.html')?'text/html':'application/octet-stream');res.end(body);
  }catch{res.writeHead(404);res.end()}
 });
 await new Promise<void>(resolve=>production.listen(0,'127.0.0.1',resolve));productionOrigin=`http://127.0.0.1:${(production.address() as {port:number}).port}`;
 await new Promise<void>(resolve=>cloud.listen(0,'127.0.0.1',resolve));origin=`http://127.0.0.1:${(cloud.address() as {port:number}).port}`;
});
test.afterAll(async()=>{production.closeAllConnections();await new Promise<void>(resolve=>production.close(()=>resolve()));cloud.closeAllConnections();await new Promise<void>(resolve=>cloud.close(()=>resolve()))});
function manifest(purpose:'download'|'playback',crypt=true):DirectManifest{return {transport:'direct',purpose,encoding:crypt?'rclone-crypt-v1':'identity',url:`${origin}/${crypt?'encrypted':'plain'}`,headers:{},file_name:'测试直连.bin',content_type:'application/octet-stream',plaintext_size:plain.length,ciphertext_size:crypt?encrypted.length:plain.length,sha256:createHash('sha256').update(plain).digest('hex'),refreshable:true,crypt:crypt?{data_key_b64:key.toString('base64'),header_bytes:32,plaintext_chunk_bytes:65536,ciphertext_overhead_bytes:16}:null}}
for(const crypt of [false,true])test(`worker ${crypt?'encrypted':'plain'} ranges and real browser download bypass server media`,async({page})=>{
 const forbidden:string[]=[];await fixtures(page);cloudReads=[];
 page.on('request',r=>{if(/\/api\/v1\/(?:videos\/[^/]+\/(?:stream|download|playback-sessions)|previews\/)/.test(r.url()))forbidden.push(r.url())});
 await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({json:manifest(route.request().postDataJSON().purpose,crypt)}));
 await page.goto('/');
 const range=await page.evaluate(async()=>{
  const {openDirect}=await import('/src/directMedia.ts');
  const errors:string[]=[];const session=await openDirect('v0','download',message=>errors.push(message));
  const response=await fetch(session.url,{headers:{Range:'bytes=65530-65560'}});const bytes=Array.from(new Uint8Array(await response.arrayBuffer()));
  const head=await fetch(session.url,{method:'HEAD'});session.close();
  if(response.status!==206)throw new Error(errors.join("; ")||await response.text());
  return {status:response.status,range:response.headers.get('Content-Range'),bytes,head:head.headers.get('Content-Length')};
 });
 expect(range).toEqual({status:206,range:`bytes 65530-65560/${plain.length}`,bytes:Array.from(plain.subarray(65530,65561)),head:String(plain.length)});
 const downloadPromise=page.waitForEvent('download');
 await page.evaluate(async()=>{const {openDirect,startDirectDownload}=await import('/src/directMedia.ts');startDirectDownload(await openDirect('v0','download'))});
 const download=await downloadPromise;const path=await download.path();expect(await download.failure()).toBeNull();
 const saved=await readFile(path!);expect({length:saved.length,first:Array.from(saved.subarray(0,20))}).toEqual({length:plain.length,first:Array.from(plain.subarray(0,20))});expect(createHash('sha256').update(saved).digest('hex')).toBe(createHash('sha256').update(plain).digest('hex'));
 expect(cloudReads.length).toBeGreaterThan(0);expect(forbidden).toEqual([]);
});
test('direct failure stays direct until the user explicitly changes route',async({page})=>{
 const forbidden:string[]=[];await fixtures(page);
 page.on('request',r=>{if(/\/api\/v1\/(?:videos\/[^/]+\/(?:stream|download|playback-sessions)|previews\/)/.test(r.url()))forbidden.push(r.url())});
 await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({status:409,json:{detail:'此来源不支持直连'}}));
 await page.goto('/');await page.locator('.video-card:visible').first().click();
 await expect(page.locator('.player-center-status.error')).toBeVisible();expect(forbidden).toEqual([]);
 await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
 await page.getByRole('button',{name:'播放信息',exact:true}).click();
 await expect(page.getByRole('region',{name:'视频与播放信息'})).toContainText('此来源不支持直连');
 await page.getByRole('button',{name:'关闭视频信息',exact:true}).click();
 await page.getByRole('button',{name:'播放线路',exact:true}).click();
 await page.getByRole('menuitemradio',{name:'服务端中转',exact:true}).click();
 await expect(page.locator('.player-route')).toHaveAttribute('title','服务端中转');
});

test('encrypted original video plays and seeks without proxy or transcoding',async({page})=>{
 const forbidden:string[]=[];await fixtures(page,false,false);
 page.on('request',r=>{if(/\/api\/v1\/(?:videos\/[^/]+\/(?:stream|download|playback-sessions)|previews\/)/.test(r.url()))forbidden.push(r.url())});
 await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({json:{...manifest('playback'),url:`${origin}/clip`,file_name:'clip.mp4',content_type:'video/mp4',plaintext_size:clip.length,ciphertext_size:clipEncrypted.length,sha256:null}}));
 await page.goto('/');await page.locator('.video-card:visible').first().click();
 const video=page.locator('.custom-player video');
 await expect.poll(()=>video.evaluate(v=>v.readyState)).toBeGreaterThanOrEqual(2);
 await video.evaluate(async v=>{v.muted=true;await v.play();v.currentTime=3});
 await expect.poll(()=>video.evaluate(v=>v.currentTime)).toBeGreaterThanOrEqual(3);
 await expect.poll(()=>video.evaluate(v=>v.seeking)).toBe(false);
 expect(forbidden).toEqual([]);
});

test('worker restart recovers a pinned session and close revokes it',async({page,context})=>{
 await fixtures(page);await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({json:manifest('playback')}));
 await page.goto('/');
 const url=await page.evaluate(async()=>{const {openDirect}=await import('/src/directMedia.ts');const abort=new AbortController();const s=await openDirect('v0','playback',undefined,abort.signal);s.adopt?.();abort.abort();(window as any).__testSession=s;const r=await fetch(s.url,{headers:{Range:'bytes=0-31'}});if(r.status!==206)throw new Error(await r.text());await r.arrayBuffer();return s.url});
 const cdp=await context.newCDPSession(page);await cdp.send('ServiceWorker.enable');await cdp.send('ServiceWorker.stopAllWorkers');
 const result=await page.evaluate(async url=>{const r=await fetch(url,{headers:{Range:'bytes=70000-70010'}});return {status:r.status,bytes:Array.from(new Uint8Array(await r.arrayBuffer()))}},url);
 expect(result).toEqual({status:206,bytes:Array.from(plain.subarray(70000,70011))});
 await page.evaluate(()=>{(window as any).__testSession.close()});
 const status=await page.evaluate(async url=>(await fetch(url)).status,url);expect(status).toBe(502);await cdp.detach();
});

test('production gateway subpath downloads through the actual UI and worker',async({page})=>{
 await fixtures(page);const forbidden:string[]=[];
 page.on('request',r=>{if(/\/api\/v1\/(?:videos\/[^/]+\/(?:stream|download|playback-sessions)|previews\/)/.test(r.url()))forbidden.push(r.url())});
 await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({json:manifest(route.request().postDataJSON().purpose)}));
 await page.goto(`${productionOrigin}/app/imagefind/`);await page.locator('.video-card:visible').first().click();
 await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'下载视频',exact:true}).click();
 const sheet=page.getByRole('dialog',{name:'下载视频',exact:true});await expect(sheet).toBeVisible();
 const next=page.waitForEvent('download');await sheet.getByRole('button',{name:'开始下载'}).click();const download=await next;
 expect(await download.failure()).toBeNull();expect(createHash('sha256').update(await readFile((await download.path())!)).digest('hex')).toBe(createHash('sha256').update(plain).digest('hex'));
 expect(forbidden).toEqual([]);await expect(sheet.getByRole('status')).toContainText('文件已传给浏览器');
});
