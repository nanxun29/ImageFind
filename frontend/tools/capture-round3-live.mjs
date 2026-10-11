import {chromium,expect} from '@playwright/test';
import {mkdir,readFile,writeFile} from 'node:fs/promises';
import path from 'node:path';
const password=process.env.IMAGEFIND_ACCEPTANCE_PASSWORD;if(!password)throw new Error('Local acceptance password required');
const output=path.resolve('../dist/ui-round3-20261007/live');await mkdir(output,{recursive:true});
const extension=path.resolve('tools/chrome-native-zoom');
const context=await chromium.launchPersistentContext('',{channel:'chromium',headless:true,args:[`--disable-extensions-except=${extension}`,`--load-extension=${extension}`],viewport:{width:1440,height:900},locale:'zh-CN',timezoneId:'Asia/Shanghai'});
let page=await context.newPage();const captures=[],flows={};
const shot=async(name)=>{await page.waitForLoadState('networkidle');await page.evaluate(()=>document.fonts.ready);await page.screenshot({path:path.join(output,`${name}.png`),animations:'disabled'});const overflow=await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth);expect(overflow).toBeLessThanOrEqual(1);captures.push({name,width:page.viewportSize().width,overflow})};
const navigate=async(name)=>{if(page.viewportSize().width<=720){await page.getByRole('button',{name:'打开我的菜单',exact:true}).click();await page.getByRole('navigation',{name:'我的空间导航',exact:true}).getByRole('button',{name,exact:true}).click()}else await page.getByRole('button',{name,exact:true}).click()};
const section=async(name)=>{const list=page.locator('.mobile-settings-list');if(await list.isVisible())await list.getByRole('button',{name,exact:true}).click();else await page.locator('.settings-segments').getByRole('button',{name,exact:true}).click()};
let originalFlags,originalTheme,video;
try{
 await page.goto('http://127.0.0.1:8765/');await page.locator('input[type=password]').fill(password);await page.locator('input[type=password]').press('Enter');await expect(page.getByRole('button',{name:'首页',exact:true})).toBeVisible();flows.login=true;
 originalFlags=(await (await page.request.get('http://127.0.0.1:8765/api/v1/models')).json()).recognition_enabled;
 originalTheme=(await (await page.request.get('http://127.0.0.1:8765/api/v1/preferences')).json()).theme;
 const videos=await (await page.request.get('http://127.0.0.1:8765/api/v1/videos?limit=200')).json();video=videos.find(v=>v.display_name.includes('ui-acceptance-20261007'));
 if(!video)throw new Error('Isolated acceptance clip missing');if(video.cover_version)throw new Error('Acceptance clip already has a chosen cover; preserve it');
 for(const mode of ['浅色','深色']){
  await page.setViewportSize({width:1440,height:900});await navigate('设置');await section('外观');await page.getByRole('radio',{name:mode,exact:true}).click();
  for(const width of [1440,390]){
   await page.setViewportSize({width,height:width===1440?900:844});await page.goto('http://127.0.0.1:8765/');const prefix=`${mode==='浅色'?'light':'dark'}-${width}`;
   if(width<=720)await page.getByRole('button',{name:'搜索',exact:true}).click();else await navigate('搜索');
   const field=page.locator(width>720?'.search-box input':'.mobile-top-search input:not([type=file])');await field.fill('山');await field.press('Enter');await expect(page.locator('.search-scope-note')).toBeVisible();await expect(page.locator('.search-heading .warning-callout')).toHaveCount(0);await shot(`${prefix}-short-search`);
   await navigate('任务中心');await shot(`${prefix}-tasks`);
   await navigate('设置');await section('AI 识别');await shot(`${prefix}-ai`);await page.getByRole('button',{name:'查看模型',exact:true}).click();await shot(`${prefix}-models`);await page.getByRole('button',{name:'下载与高级配置'}).click();await shot(`${prefix}-ai-advanced`);await page.keyboard.press('Escape');await expect(page.getByRole('dialog',{name:'本地 AI 模型'})).toBeVisible();await page.keyboard.press('Escape');
   await navigate('设置');await section('网络');await shot(`${prefix}-network`);await page.getByRole('button',{name:'配置 WebDAV'}).click();await shot(`${prefix}-webdav`);await page.keyboard.press('Escape');await page.getByRole('button',{name:'管理 Token'}).click();await shot(`${prefix}-tokens`);await page.keyboard.press('Escape');
   await page.getByRole('button',{name:'管理来源',exact:true}).click();await page.getByRole('button',{name:'添加媒体来源'}).click();await shot(`${prefix}-source-child`);await page.keyboard.press('Escape');await expect(page.getByRole('dialog',{name:'媒体来源'})).toBeVisible();await page.keyboard.press('Escape');
  }
 }
 await page.setViewportSize({width:1440,height:900});await navigate('设置');await section('AI 识别');const visual=page.getByRole('switch',{name:'画面语义识别'});await visual.click();await expect(visual).toHaveAttribute('aria-checked',String(!originalFlags.visual));await page.reload();await section('AI 识别');await expect(page.getByRole('switch',{name:'画面语义识别'})).toHaveAttribute('aria-checked',String(!originalFlags.visual));await page.getByRole('switch',{name:'画面语义识别'}).click();flows.aiSavedAndReloaded=true;
 await navigate('资料库');await page.getByRole('button',{name:video.title||video.display_name,exact:true}).first().click();await expect(page.locator('.player-stage video')).toBeVisible();await page.locator('.player-stage video').evaluate(v=>{v.pause();v.currentTime=2});await expect.poll(()=>page.locator('.player-stage video').evaluate(v=>v.readyState)).toBeGreaterThanOrEqual(2);flows.realPlayback=true;
 await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'设置封面',exact:true}).click();let cover=page.getByRole('dialog',{name:'设置视频封面'});await cover.getByRole('button',{name:/当前画面/}).click();await expect(cover.getByRole('button',{name:'保存封面'})).toBeEnabled();await shot('current-frame-preview');await cover.getByRole('button',{name:'保存封面'}).click();await expect(cover).toHaveCount(0);const captured=await (await page.request.get(`http://127.0.0.1:8765/api/v1/videos/${video.id}`)).json();expect(captured.cover_version).toBeTruthy();flows.currentFrameSaved=true;
 const portrait=await readFile('../dist/ui-round3-20261007/portrait.png');await page.getByRole('button',{name:'设置封面',exact:true}).click();cover=page.getByRole('dialog',{name:'设置视频封面'});await cover.locator('input[type=file]').setInputFiles({name:'portrait.png',mimeType:'image/png',buffer:portrait});await shot('portrait-cover-preview');await cover.getByRole('button',{name:'保存封面'}).click();await expect(cover).toHaveCount(0);const uploaded=await (await page.request.get(`http://127.0.0.1:8765/api/v1/videos/${video.id}`)).json();expect(uploaded.cover_version).not.toBe(captured.cover_version);flows.uploadSavedAndVersionChanged=true;
 await page.getByRole('button',{name:'设置封面',exact:true}).click();await page.getByRole('button',{name:'恢复自动封面'}).click();await expect(page.getByRole('dialog',{name:'设置视频封面'})).toHaveCount(0);const restored=await (await page.request.get(`http://127.0.0.1:8765/api/v1/videos/${video.id}`)).json();expect(restored.cover_version).toBeNull();flows.automaticCoverRestored=true;
 await page.close();page=await context.newPage();await page.goto('http://127.0.0.1:8765/');const worker=context.serviceWorkers()[0]||await context.waitForEvent('serviceworker',{timeout:10000});await worker.evaluate(async()=>{const tabs=await chrome.tabs.query({url:'http://127.0.0.1/*'});for(const tab of tabs)await chrome.tabs.setZoom(tab.id,1.25)});await page.waitForFunction(()=>devicePixelRatio>=1.25);flows.nativeZoom={dpr:await page.evaluate(()=>devicePixelRatio),innerWidth:await page.evaluate(()=>innerWidth),method:'chrome.tabs.setZoom'};await shot('native-125-player');await worker.evaluate(async()=>{const tabs=await chrome.tabs.query({url:'http://127.0.0.1/*'});for(const tab of tabs)await chrome.tabs.setZoom(tab.id,1)});
 await navigate('设置');await section('外观');await page.getByRole('radio',{name:{light:'浅色',dark:'深色',system:'跟随系统'}[originalTheme],exact:true}).click();flows.originalThemeRestored=true;
 await writeFile(path.join(output,'acceptance.json'),JSON.stringify({mocked:false,url:'http://127.0.0.1:8765',originalFlags,originalTheme,flows,captures},null,2));console.log(`Real round3 acceptance passed: ${captures.length} screenshots.`);
}catch(error){await writeFile(path.join(output,'failure.json'),JSON.stringify({flows,captures,error:String(error)},null,2));throw error}finally{await context.close()}




