import {test,expect} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

for(const width of [320,390,1440]) test(`player primary controls and orientation layout ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);
  await page.route('**/api/v1/collections/c**',route=>route.fulfill({json:{id:'c',name:'测试合集',videos:Array.from({length:3},(_,i)=>({id:`v${i}`,title:`测试视频 ${i}`,display_name:`v${i}.mp4`,media_type:'video',source_id:'s',source_name:'云盘',source_kind:'webdav',source_mode:'direct',duration_ms:120000,size_bytes:1000,width:1920,height:1080,thumbnail_url:'/candidate.svg',tags:[],actors:[]}))}}));
  await page.addInitScript(()=>{
    history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',playbackCollectionId:'c',scrollY:0}},'');
    Element.prototype.requestFullscreen=()=>Promise.reject(new Error('unsupported'));
  });
  await page.goto('/');const stage=page.locator('.player-stage'),video=stage.locator('video');
  await expect(stage).toBeVisible();
  await mkdir('../dist/december-feedback',{recursive:true});
  await page.screenshot({path:`../dist/december-feedback/web-inline-${width}.png`});
  await expect(stage.getByRole('button',{name:'更多播放设置',exact:true})).toHaveCount(1);
  await expect(stage.getByRole('button',{name:'播放线路',exact:true})).toBeVisible();
  await expect(stage.getByRole('button',{name:'标记当前时间',exact:true})).toBeVisible();
  await expect(stage.getByRole('button',{name:'横竖屏切换',exact:true})).toHaveCount(0);
  const original=await video.elementHandle();
  await stage.getByRole('button',{name:'播放队列',exact:true}).click();
  await expect(page.getByRole('dialog',{name:'播放队列',exact:true})).toBeVisible();
  await expect(page.locator('.queue-thumbnail')).toHaveCount(3);
  await page.screenshot({path:`../dist/december-feedback/web-queue-${width}.png`});
  await page.getByRole('dialog',{name:'播放队列',exact:true}).getByRole('button',{name:'关闭',exact:true}).click();
  await stage.getByRole('button',{name:'全屏',exact:true}).click();
  await expect(stage).toHaveClass(/player-expanded/);
  await stage.getByRole('button',{name:'横竖屏切换',exact:true}).click();
  await expect(stage).toHaveClass(/player-portrait-layout/);
  await page.screenshot({path:`../dist/december-feedback/web-fullscreen-${width}.png`});
  expect(await video.evaluate((node,previous)=>node===previous,original)).toBe(true);
  expect(await page.locator('.player-picture-plane').evaluate(node=>getComputedStyle(node).transform)).not.toContain('matrix(0, 1');
  await page.keyboard.press('Escape');await expect(stage).not.toHaveClass(/player-expanded/);
  await stage.getByRole('button',{name:'更多播放设置',exact:true}).click();
  await page.getByRole('button',{name:'画面设置',exact:true}).click();
  await expect(page.getByRole('dialog',{name:'画面设置',exact:true})).toBeVisible();
});

test('home replaces corrupt historical depth without leaving authenticated document',async({page})=>{
  await fixtures(page);
  await page.addInitScript(()=>history.replaceState({imagefindDepth:999,imagefindNavigation:{kind:'page',page:'library',scrollY:0}},''));
  await page.goto('/');
  await page.locator('.sidebar').getByRole('button',{name:'首页',exact:true}).click();
  await expect(page.locator('.home-page')).toBeVisible();
  expect(await page.evaluate(()=>history.state.imagefindDepth)).toBe(0);
  await expect(page.getByLabel('密码',{exact:true})).toHaveCount(0);
});

test('authentication server failure offers retry instead of showing login',async({page})=>{
  await fixtures(page);
  await page.route('**/api/v1/auth/me',r=>r.fulfill({status:503,json:{detail:'暂时无法连接'}}));
  await page.goto('/');await expect(page.getByRole('button',{name:'重试连接',exact:true})).toBeVisible();
  await expect(page.getByLabel('密码',{exact:true})).toHaveCount(0);
  await page.route('**/api/v1/auth/me',r=>r.fulfill({json:{csrf:'test'}}));
  await page.getByRole('button',{name:'重试连接',exact:true}).click();await expect(page.locator('.home-page')).toBeVisible();
});

test('gateway media token outage keeps a valid authenticated session',async({page})=>{
  await fixtures(page);
  await page.route('**/api/v1/status',r=>r.fulfill({json:{configured:true,access_mode:'gateway'}}));
  await page.route('**/api/v1/auth/gateway/media-token',r=>r.fulfill({status:503,json:{detail:'令牌服务暂不可用'}}));
  await page.goto('/');await expect(page.locator('.home-page')).toBeVisible();
  await expect(page.getByLabel('密码',{exact:true})).toHaveCount(0);
});
