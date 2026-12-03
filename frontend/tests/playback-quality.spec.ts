import {expect,test,type Page} from '@playwright/test';

async function openPlayerSetting(page:Page,name:string){
  const button=page.getByRole('button',{name,exact:true});
  if(!await button.isVisible())await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
  await page.getByRole('button',{name,exact:true}).click();
}
import {fixtures} from './fixtures/quality-support';
async function expectQuality(page:Page,label:string){
 await openPlayerSetting(page,'画质');
 await expect(page.getByRole('menuitemradio',{name:label,exact:true})).toHaveAttribute('aria-checked','true');
 await page.getByRole('button',{name:'关闭播放设置',exact:true}).click();
}
async function allowTranscode(page:Page){
 const confirm=page.getByRole('alertdialog');
 await expect(confirm).toContainText('服务器转码');
 await confirm.getByRole('button',{name:'继续',exact:true}).click();
}


async function setup(page:Page){
 const writes=await fixtures(page);
 await page.addInitScript(()=>{HTMLMediaElement.prototype.canPlayType=()=> 'probably';Object.defineProperty(HTMLMediaElement.prototype,'currentSrc',{configurable:true,get:()=>`blob:${location.origin}/mse-session`})});
 await page.route('**/api/v1/videos/*/qualities',route=>route.fulfill({json:{items:[{id:'original',label:'原画'},{id:'1080p',label:'1080P'},{id:'720p',label:'720P'},{id:'480p',label:'480P'}]}}));
 await page.goto('/');await page.locator('.video-card:visible').first().click();
 return writes;
}
function session(id='session',quality='720p',start=32000,end=120000){return {session_id:id,status:'ready',quality,source_start_ms:start,source_end_ms:end,duration_ms:120000,finished:true,playlist_url:`/api/v1/previews/${id}/index.m3u8`}}
for(const width of [320,390,768,1440])test(`quality preserves source time, pause and rate at ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900});const writes=await setup(page);const released:string[]=[];
 await page.route('**/api/v1/videos/*/playback-sessions',route=>{writes.push({path:'quality',body:route.request().postDataJSON()});return route.fulfill({json:session()})});
 await page.route('**/api/v1/playback-sessions/*',route=>{if(route.request().method()==='DELETE')released.push(route.request().url());return route.fulfill({json:session()})});
 const media=page.locator('.custom-player video');await expect(media).toHaveJSProperty('paused',false);
 await media.evaluate(v=>{v.currentTime=37;v.playbackRate=1.5;v.pause()});
 await openPlayerSetting(page,'画质');
 const menu=page.locator('.player-options');await expect(menu.getByRole('menuitemradio',{name:'720P',exact:true})).toBeVisible();
 await page.screenshot({animations:'disabled',path:`../dist/playback-quality/menu-${width}.png`});
 await menu.getByRole('menuitemradio',{name:'720P',exact:true}).click();await allowTranscode(page);
 await expectQuality(page,'720P');
 await expect(media).toHaveJSProperty('currentTime',5);await expect(media).toHaveJSProperty('paused',true);await expect(media).toHaveJSProperty('playbackRate',1.5);
 expect(writes.find(w=>w.path==='quality')?.body).toEqual({quality:'720p',start_ms:37000});
 await page.getByRole('button',{name:'更多播放设置',exact:true}).click();await page.getByRole('button',{name:'播放信息',exact:true}).click();const info=page.getByRole('region',{name:'视频与播放信息'});await expect(info).toContainText('/api/v1/previews/session/index.m3u8');await expect(info).not.toContainText('blob:');await info.getByRole('button',{name:'关闭视频信息'}).click();
 await media.evaluate(v=>{v.dispatchEvent(new Event('timeupdate'));v.pause()});
 await expect.poll(()=>writes.filter(w=>w.path==='/videos/v0/state').map(w=>(w.body as {progress_ms:number}).progress_ms).at(-1)).toBe(37000);
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'原画',exact:true}).click();
 await expect(media).toHaveJSProperty('currentTime',37);await expect(media).toHaveJSProperty('paused',true);await expect(media).toHaveJSProperty('playbackRate',1.5);
 await expect.poll(()=>released.length).toBe(1);
 expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
});

test('failed and superseded quality requests keep original and release leases',async({page})=>{
 await setup(page);let releaseOld:()=>void=()=>{};const deleted:string[]=[];
 await page.route('**/api/v1/videos/*/playback-sessions',async route=>{
  const body=route.request().postDataJSON();if(body.quality==='1080p')return route.fulfill({status:503,json:{detail:'busy'}});
  if(body.quality==='720p')await new Promise<void>(resolve=>releaseOld=resolve);
  return route.fulfill({json:session(body.quality,body.quality,0)});
 });
 await page.route('**/api/v1/playback-sessions/*',route=>{deleted.push(route.request().url());return route.fulfill({json:{ok:true}})});
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'1080P'}).click();await allowTranscode(page);
 await expectQuality(page,'原画');
 await expect(page.getByRole('alert')).toContainText('画质切换失败');
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'720P'}).click();await allowTranscode(page);
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'480P'}).click();await allowTranscode(page);
 await expectQuality(page,'480P');
 releaseOld();await expect.poll(()=>deleted.some(url=>url.endsWith('/720p'))).toBe(true);
 await page.locator('.player-back').click();await expect.poll(()=>deleted.some(url=>url.endsWith('/480p'))).toBe(true);
});

test('seeking outside an HLS window requests original timeline and does not finish the video',async({page})=>{
 const writes=await setup(page);const starts:number[]=[];
 await page.route('**/api/v1/videos/*/playback-sessions',route=>{
  const body=route.request().postDataJSON();starts.push(body.start_ms);
  return route.fulfill({json:session(`s${starts.length}`,'720p',Math.max(0,body.start_ms-5000),Math.min(120000,body.start_ms+20000))});
 });
 await page.route('**/api/v1/playback-sessions/*',route=>route.fulfill({json:{ok:true}}));
 const media=page.locator('.custom-player video');await media.evaluate(v=>{v.currentTime=37;v.pause()});
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'720P'}).click();await allowTranscode(page);
 await expectQuality(page,'720P');
 const seek=page.getByRole('slider',{name:'播放进度'});await seek.fill('90');await seek.dispatchEvent('change');
 await expect.poll(()=>starts.at(-1)).toBe(90000);
 await expect(media).toHaveJSProperty('currentTime',5);
 await media.evaluate(v=>v.dispatchEvent(new Event('ended')));
 await expect.poll(()=>starts.at(-1)).toBe(110000);
 expect(writes.filter(w=>w.path==='/videos/v0/state').some(w=>(w.body as {completed?:boolean}).completed)).toBe(false);
 await expect.poll(()=>media.evaluate(v=>v.src)).toContain('/s3/');
 await seek.fill('120');await seek.dispatchEvent('change');
 await expect.poll(()=>starts.at(-1)).toBe(120000);
 await expect.poll(()=>media.evaluate(v=>v.src)).toContain('/s4/');
 await media.evaluate(v=>v.dispatchEvent(new Event('ended')));
 await expect.poll(()=>writes.filter(w=>w.path==='/videos/v0/state').some(w=>(w.body as {completed?:boolean}).completed)).toBe(true);
});

test('actual HLS decodes and preserves pause and source position',async({page})=>{
 const root=process.env.IMAGEFIND_TEST_QUALITY_HLS;test.skip(!root,'Set IMAGEFIND_TEST_QUALITY_HLS for real HLS decoding');
 const {readFile}=await import('node:fs/promises');
 await fixtures(page,false,false);
 const source=await readFile(`${root}/source.mp4`);
 await page.route('**/real-source.mp4',route=>{
  const range=route.request().headers()['range'];
  const match=range?.match(/bytes=(\d+)-(\d*)/);
  if(match){const start=Number(match[1]),end=match[2]?Number(match[2]):source.length-1;return route.fulfill({status:206,contentType:'video/mp4',headers:{'accept-ranges':'bytes','content-range':`bytes ${start}-${end}/${source.length}`},body:source.subarray(start,end+1)})}
  return route.fulfill({contentType:'video/mp4',headers:{'accept-ranges':'bytes'},body:source});
 });
 await page.route('**/api/v1/videos/*/direct-access',route=>route.fulfill({json:{transport:'direct',purpose:'playback',url:new URL('/real-source.mp4',route.request().url()).toString(),encoding:'identity',headers:{},file_name:'source.mp4',content_type:'video/mp4',plaintext_size:source.length,ciphertext_size:source.length,sha256:null,refreshable:true,crypt:null}}));
 await page.route('**/api/v1/videos/*/qualities',route=>route.fulfill({json:{items:[{id:'original',label:'原画'},{id:'480p',label:'480P'}]}}));
 await page.route('**/api/v1/videos/*/playback-sessions',route=>route.fulfill({json:{...session('real','480p',5000,24000),duration_ms:24000}}));
 await page.route('**/api/v1/playback-sessions/*',route=>route.fulfill({json:session('real','480p',5000,24000)}));
 await page.route('**/api/v1/previews/real/*',async route=>{
  const file=new URL(route.request().url()).pathname.split('/').at(-1)!;
  await route.fulfill({contentType:file.endsWith('.m3u8')?'application/vnd.apple.mpegurl':'video/mp2t',body:await readFile(`${root}/${file}`)});
 });
 await page.goto('/');await page.locator('.video-card:visible').first().click();
 const media=page.locator('.custom-player video');
 await expect(media).toHaveJSProperty('readyState',4);
 await expect(page.locator('.player-center-status')).toHaveCount(0);
 await page.getByRole('button',{name:'播放速度',exact:true}).click();await page.getByRole('menuitemradio',{name:'1.5×',exact:true}).click();
 await media.evaluate(v=>new Promise<void>(resolve=>{v.addEventListener('seeked',()=>{v.pause();resolve()},{once:true});v.currentTime=10}));
 await expect.poll(()=>media.evaluate(v=>v.currentTime)).toBeCloseTo(10,0);
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'480P'}).click();await allowTranscode(page);
 await expectQuality(page,'480P');
 await expect.poll(()=>media.evaluate(v=>v.videoHeight)).toBe(480);
 await expect.poll(()=>media.evaluate(v=>v.currentTime)).toBeCloseTo(5,0);
 await expect(media).toHaveJSProperty('paused',true);await expect(media).toHaveJSProperty('playbackRate',1.5);
 await media.evaluate(v=>v.play());
 await expect.poll(()=>media.evaluate(v=>v.currentTime)).toBeGreaterThan(5.5);
});


test('route changes cancel preparing quality and keep source progress',async({page})=>{
 await setup(page);let respond:()=>void=()=>{};let started=false;const deleted:string[]=[];
 await page.route('**/api/v1/videos/*/playback-sessions',async route=>{
  started=true;await new Promise<void>(resolve=>respond=resolve);await route.fulfill({json:session()});
 });
 await page.route('**/api/v1/playback-sessions/*',route=>{deleted.push(route.request().url());return route.fulfill({json:{ok:true}})});
 const media=page.locator('.custom-player video');await media.evaluate(v=>{v.currentTime=37;v.pause()});
 await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'720P'}).click();await allowTranscode(page);
 await expect.poll(()=>started).toBe(true);
 await openPlayerSetting(page,'播放线路');await page.getByRole('menuitemradio',{name:'服务端中转'}).click();
 respond();await expect.poll(()=>deleted.length).toBe(1);
 await expectQuality(page,'原画');
 await expect(media).toHaveJSProperty('currentTime',37);await expect.poll(()=>media.evaluate(v=>v.src)).toContain('mode=proxy');
});

test('declining transcoding keeps direct playback and creates no server lease',async({page})=>{
 const writes=await setup(page);await openPlayerSetting(page,'画质');await page.getByRole('menuitemradio',{name:'720P'}).click();
 const confirm=page.getByRole('alertdialog');await expect(confirm).toContainText('服务器带宽');
 expect(writes.some(write=>write.path.endsWith('/playback-sessions'))).toBe(false);
 await confirm.getByRole('button',{name:'取消',exact:true}).click();
 await expect(page.locator('.player-route')).toHaveAttribute('title','直连');
 await openPlayerSetting(page,'画质');
 await expect(page.getByRole('menuitemradio',{name:'原画',exact:true})).toHaveAttribute('aria-checked','true');
});
