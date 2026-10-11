import {chromium,expect} from '@playwright/test';
import {mkdir,writeFile} from 'node:fs/promises';
import path from 'node:path';
const out=path.resolve('../dist/player-spacing-20261008');await mkdir(out,{recursive:true});
const browser=await chromium.launch({headless:true});const context=await browser.newContext({viewport:{width:1440,height:900},locale:'zh-CN'});const page=await context.newPage();const captures=[];
try{
 await page.goto('http://127.0.0.1:8765/');await page.locator('input[type=password]').fill(process.env.IMAGEFIND_ACCEPTANCE_PASSWORD);await page.locator('input[type=password]').press('Enter');await expect(page.getByRole('button',{name:'首页',exact:true})).toBeVisible();
 const videos=await (await page.request.get('http://127.0.0.1:8765/api/v1/videos?limit=200')).json();const video=videos.find(v=>v.display_name.includes('sample-2'))||videos.find(v=>v.display_name.includes('ui-acceptance-20261007'));if(!video)throw new Error('Acceptance video missing');
 await page.getByRole('button',{name:'资料库',exact:true}).click();await page.getByRole('button',{name:video.title||video.display_name,exact:true}).first().click();await page.locator('.player-stage video').evaluate(v=>v.pause());
 for(const theme of ['light','dark'])for(const width of [1440,1024,768,390,320]){
  await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});await page.setViewportSize({width,height:width>720?900:844});await page.locator('.player-details').scrollIntoViewIfNeeded();const details=page.locator('.player-details');await expect(details).toBeVisible();const spacing=await details.evaluate(el=>{const s=getComputedStyle(el),b=el.getBoundingClientRect(),title=el.querySelector('.player-title').getBoundingClientRect();return {left:parseFloat(s.paddingLeft),right:parseFloat(s.paddingRight),titleInset:title.left-b.left,overflow:document.documentElement.scrollWidth-innerWidth}});expect(spacing.left).toBeGreaterThanOrEqual(20);expect(spacing.right).toBeGreaterThanOrEqual(20);expect(spacing.titleInset).toBeGreaterThanOrEqual(19);expect(spacing.overflow).toBeLessThanOrEqual(1);
  await details.screenshot({path:path.join(out,`${theme}-${width}-details.png`),animations:'disabled'});await page.screenshot({path:path.join(out,`${theme}-${width}-page.png`),animations:'disabled'});captures.push({theme,width,...spacing});
 }
 await writeFile(path.join(out,'acceptance.json'),JSON.stringify({mocked:false,captures},null,2));console.log('Player details verified in 10 real viewport/theme combinations.');
}finally{await browser.close()}
