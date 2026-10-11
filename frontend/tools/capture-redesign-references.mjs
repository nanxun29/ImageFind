import { chromium } from 'playwright';
import { mkdir,writeFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';
import path from 'node:path';

const output=path.resolve('../dist/ui-alignment-20261007/reference');
await mkdir(output,{recursive:true});
const url=pathToFileURL(path.resolve('../prototype/web-redesign/index.html')).href;
const browser=await chromium.launch();
const evidence=[];
try {
 for(const width of [1440,390])for(const theme of ['light','dark']){
  const context=await browser.newContext({viewport:{width,height:width===1440?900:844},locale:'zh-CN',colorScheme:theme});
  await context.addInitScript(value=>localStorage.setItem('imagefind-design-theme',JSON.stringify(value)),theme);
  const page=await context.newPage();
  const capture=async(name)=>{await page.evaluate(()=>document.fonts.ready);await page.screenshot({path:path.join(output,`${theme}-${width}-${name}.png`),animations:'disabled'});evidence.push(`${theme}-${width}-${name}`)};
  for(const route of ['home','library','search','collections','collection/0','tags','people','people/0','uploads','tasks','profile','settings','player/v1','login']){
   await page.goto(`${url}#/${route}`);await page.locator('#main,.login').first().waitFor({state:'visible'});await capture(route.replace('/','-'));
  }
  const modal=async(route,action,name)=>{await page.goto(`${url}#/${route}`);await action();await page.locator('#modal[open]').last().waitFor({state:'visible'});await capture(name)};
  if(width===1440)await modal('home',()=>page.locator('[data-action=notifications]:visible').first().click(),'notifications');
  await modal('library',async()=>{if(width===390)await page.locator('[data-action=mobile-library-panel]:visible').click();await page.locator('[data-action=sources]:visible').first().click();await page.locator('[data-action=add-source]:visible').click()},'add-source');
  await modal('settings',async()=>{await page.getByText('AI 识别',{exact:true}).first().click();await page.locator('[data-action=models]:visible').first().click()},'ai-model');
  await modal(width===390?'uploads':'home',()=>page.locator('[data-action=upload]:visible').first().click(),'upload-modal');
  await context.close();
 }
 await writeFile(path.join(output,'index.json'),JSON.stringify(evidence,null,2));
 console.log(`Captured ${evidence.length} verified prototype states`);
} finally {await browser.close()}
