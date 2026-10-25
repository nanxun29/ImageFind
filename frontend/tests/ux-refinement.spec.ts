import {expect,test,type Page} from '@playwright/test';

async function openPlayerSetting(page:Page,name:string){
  const button=page.getByRole('button',{name,exact:true});
  if(!await button.isVisible())await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
  await page.getByRole('button',{name,exact:true}).click();
}
import {fixtures} from './fixtures/quality-support';

const preview={session_id:'preview',status:'ready',quality:'compatible',source_start_ms:32000,source_end_ms:120000,duration_ms:120000,finished:false,playlist_url:'/api/v1/previews/preview/index.m3u8'};
async function openPlayer(page:Page){
 await fixtures(page);
 await page.addInitScript(()=>{HTMLMediaElement.prototype.canPlayType=()=> 'probably'});
 await page.goto('/');
 await expect(page.locator('.video-card:visible').first()).toBeVisible();
 await expect(page.locator('.home-page .video-more,.mobile-home-page .video-more')).toHaveCount(0);
 await page.locator('.video-card:visible').first().click();
 await expect(page.locator('.custom-player video')).toHaveJSProperty('paused',false);
}
async function fallback(page:Page){
 const video=page.locator('.custom-player video');
 await video.evaluate(v=>{v.currentTime=37;v.dispatchEvent(new Event('error'))});
 await expect.poll(()=>video.evaluate(v=>v.src)).toContain('mode=proxy');
 await video.evaluate(v=>v.dispatchEvent(new Event('error')));
}

test('closing while compatibility is preparing releases its lease',async({page})=>{
 await openPlayer(page);let created=false;const released:string[]=[];
 await page.route('**/api/v1/videos/*/preview',route=>{created=true;return route.fulfill({json:{...preview,status:'preparing',playlist_url:null}})});
 await page.route('**/api/v1/playback-sessions/*',route=>{
  if(route.request().method()==='DELETE')released.push(route.request().url());
  return route.fulfill({json:{...preview,status:'preparing',playlist_url:null}});
 });
 await fallback(page);await expect.poll(()=>created).toBe(true);
 await expect(page.getByRole('status',{name:'加载中'})).toBeVisible();
 await expect(page.locator('.player-center-status')).toContainText(/加载|缓冲/);
 await page.locator('.player-back').click();
 await expect.poll(()=>released.length).toBeGreaterThan(0);
});

test('late compatibility creation is released after closing',async({page})=>{
 await openPlayer(page);let created=false;let respond=()=>{};const released:string[]=[];
 await page.route('**/api/v1/videos/*/preview',async route=>{created=true;await new Promise<void>(resolve=>respond=resolve);await route.fulfill({json:preview})});
 await page.route('**/api/v1/playback-sessions/*',route=>{if(route.request().method()==='DELETE')released.push(route.request().url());return route.fulfill({json:preview})});
 await fallback(page);await expect.poll(()=>created).toBe(true);
 await page.locator('.player-back').click();respond();
 await expect.poll(()=>released.length).toBeGreaterThan(0);
 await expect(page.locator('.custom-player')).toHaveCount(0);
});

test('compatibility preserves source position and releases a playing session',async({page})=>{
 await openPlayer(page);const released:string[]=[];
 await page.route('**/api/v1/videos/*/preview',route=>route.fulfill({json:preview}));
 await page.route('**/api/v1/playback-sessions/*',route=>{if(route.request().method()==='DELETE')released.push(route.request().url());return route.fulfill({json:preview})});
 await fallback(page);
 const video=page.locator('.custom-player video');
 await expect.poll(()=>video.evaluate(v=>v.src)).toContain('/previews/preview/');
 await expect(video).toHaveJSProperty('currentTime',5);
 await expect(page.getByRole('slider',{name:'播放进度'})).toHaveValue('37');
 await page.locator('.player-back').click();
 await expect.poll(()=>released.length).toBeGreaterThan(0);
});

test.describe('touch controls',()=>{
 test.use({hasTouch:true,isMobile:true,viewport:{width:390,height:844}});
 test('play and pause do not leave a hover color and collection icon stays centered',async({page})=>{
  await openPlayer(page);
  const button=page.locator('.player-play');
  const color=await button.evaluate(v=>getComputedStyle(v).backgroundColor);
  await button.tap();await expect(button).toHaveAttribute('aria-label','播放');
  await expect.poll(()=>button.evaluate(v=>getComputedStyle(v).backgroundColor)).toBe(color);
  const directory=page.getByRole('button',{name:'合集目录',exact:true});
  if(await directory.count()){
   for(const active of [false,true]){
    if(active)await directory.tap();
    const box=await directory.boundingBox(),icon=await directory.locator('svg').boundingBox();
    expect(Math.abs(box!.x+box!.width/2-icon!.x-icon!.width/2)).toBeLessThan(1);
    expect(Math.abs(box!.y+box!.height/2-icon!.y-icon!.height/2)).toBeLessThan(1);
   }
  }
 });
});

test('compatibility can seek before its current window and return to the original route',async({page})=>{
 await openPlayer(page);const requested:number[]=[];
 await page.route('**/api/v1/videos/*/preview',route=>{
  const start=route.request().postDataJSON().start_ms;requested.push(start);
  return route.fulfill({json:{...preview,session_id:`preview${requested.length}`,source_start_ms:Math.max(0,start-5000)}});
 });
 await page.route('**/api/v1/playback-sessions/*',route=>route.fulfill({json:preview}));
 await fallback(page);
 const video=page.locator('.custom-player video'),seek=page.getByRole('slider',{name:'播放进度'});
 await expect(seek).toHaveValue('37');
 await seek.fill('10');await seek.dispatchEvent('change');
 await expect.poll(()=>requested.at(-1)).toBe(10000);await expect(seek).toHaveValue('10');
 await openPlayerSetting(page,'播放线路');await page.getByRole('menuitemradio',{name:'服务端中转',exact:true}).click();
 await expect.poll(()=>video.evaluate(v=>v.src)).toContain('mode=proxy');
 await expect(video).toHaveJSProperty('currentTime',10);
});
