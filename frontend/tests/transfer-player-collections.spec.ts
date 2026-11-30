import {test,expect} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

for(const width of [390,1440]) test(`player lock blocks gestures and keyboard ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900}); await fixtures(page,false);
 await page.addInitScript(()=>history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',scrollY:0}},''));
 await page.goto('/');
 const stage=page.locator('.player-stage'); await expect(stage).toBeVisible();
 const media=stage.locator('video');
 await media.evaluate(v=>{v.dispatchEvent(new Event('loadedmetadata'));v.dispatchEvent(new Event('canplay'));});
 await page.getByRole('button',{name:'锁定播放器',exact:true}).click();
 await expect(stage).toHaveClass(/player-locked/);
 await expect(stage.locator('.player-controls')).toHaveAttribute('inert','');
 const before=await media.evaluate(v=>({time:v.currentTime,paused:v.paused,rate:v.playbackRate}));
 await page.keyboard.press('ArrowRight'); await page.keyboard.press('k');
 await stage.locator('.player-lock-shield').dblclick({position:{x:250,y:80}});
 expect(await media.evaluate(v=>({time:v.currentTime,paused:v.paused,rate:v.playbackRate}))).toEqual(before);
 await mkdir('../dist/transfer-collections-review',{recursive:true});
 await page.screenshot({path:`../dist/transfer-collections-review/lock-${width}.png`});
 await page.getByRole('button',{name:'解锁播放器',exact:true}).click();
 await expect(stage).not.toHaveClass(/player-locked/);
});

test('mobile background download has visible entry and per-task proxy choices',async({page})=>{
 await page.setViewportSize({width:390,height:844}); await fixtures(page);
 await page.route('**/api/v1/downloads/runtime',r=>r.fulfill({json:{available:true,running:true}}));
 await page.route('**/api/v1/sources',r=>r.fulfill({json:[{id:'s',name:'媒体库',kind:'local',enabled:true,writable:true,config:{path:'/media'},capabilities:{write:true}}]}));
 await page.addInitScript(()=>history.replaceState({imagefindNavigation:{kind:'page',page:'uploads',scrollY:0}},''));
 await page.goto('/');
 await page.getByRole('button',{name:'新建后台下载',exact:true}).click();
 await expect(page.locator('.server-transfers')).toHaveAttribute('open','');
 const dialog=page.locator('.download-dialog'); await expect(dialog).toBeVisible();
 await dialog.getByRole('combobox',{name:'连接方式',exact:true}).click();
 await page.getByRole('option',{name:'自定义 HTTP 代理',exact:true}).click();
 await expect(dialog.getByLabel('代理地址', {exact:true})).toBeVisible();
 await dialog.getByLabel('代理地址', {exact:true}).fill('http://proxy.example:8080');
 const input=dialog.getByLabel('下载地址',{exact:true}); await input.fill('https://example.test/video.mp4');
 await expect(input).toHaveCSS('box-shadow','none');
 await mkdir('../dist/transfer-collections-review',{recursive:true});
 await page.screenshot({path:'../dist/transfer-collections-review/mobile-download-proxy.png'});
});
