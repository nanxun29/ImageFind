import {createRequire} from 'node:module';
import {mkdir,writeFile} from 'node:fs/promises';
import {fixtures} from '../../frontend/tests/fixtures/quality-support.ts';
const require=createRequire(new URL('../../frontend/package.json',import.meta.url));
const {chromium}=require('@playwright/test');
const out=new URL('./screenshots/',import.meta.url);
await mkdir(out,{recursive:true});
const browser=await chromium.launch({headless:true});
const results=[];
try {
 for(const width of [320,390,720,721,1440]){
  const page=await browser.newPage({viewport:{width,height:900},locale:'zh-CN'});
  await fixtures(page);
  await page.goto('http://127.0.0.1:4173/');
  await page.locator('main').waitFor({timeout:30000});
  await page.waitForTimeout(1200);
  for(const theme of ['light','dark']){
   await page.evaluate(theme=>{document.documentElement.dataset.theme=theme;},theme);
   const measured=await page.evaluate(()=>({overflow:document.documentElement.scrollWidth-innerWidth,buttons:[...document.querySelectorAll('button')].map(el=>{const r=el.getBoundingClientRect();return {name:el.getAttribute('aria-label')||el.getAttribute('title')||el.textContent?.trim(),width:r.width,height:r.height,x:r.x,y:r.y}}).filter(x=>x.width>0&&x.height>0&&x.y>=0&&x.y<innerHeight)}));
   results.push({width,theme,...measured});
   await page.screenshot({path:new URL(`${width}-${theme}.png`,out).pathname,animations:'disabled'});
  }
  await page.close();
 }
}finally{await browser.close();}
await writeFile(new URL('./ui-measurements.json',import.meta.url),JSON.stringify(results,null,2));
