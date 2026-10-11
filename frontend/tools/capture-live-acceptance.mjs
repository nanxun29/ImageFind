import {chromium,expect} from '@playwright/test';
import {mkdir,writeFile} from 'node:fs/promises';
import path from 'node:path';

const password=process.env.IMAGEFIND_ACCEPTANCE_PASSWORD;
if(!password)throw new Error('Set IMAGEFIND_ACCEPTANCE_PASSWORD for local acceptance.');
const output=path.resolve('../dist/ui-alignment-20261007/live');
await mkdir(output,{recursive:true});
const browser=await chromium.launch();
const context=await browser.newContext({viewport:{width:1440,height:900},locale:'zh-CN',timezoneId:'Asia/Shanghai',colorScheme:'light'});
const page=await context.newPage();
const results=[];
const capture=async(name)=>{await page.waitForLoadState('networkidle');await page.evaluate(()=>document.fonts.ready);await expect.poll(()=>page.locator('.thumb-media.loading').evaluateAll(es=>es.filter(e=>{const b=e.getBoundingClientRect();return b.width>0&&b.height>0&&b.top<innerHeight&&b.bottom>0}).length)).toBe(0);await page.screenshot({path:path.join(output,`${name}.png`),animations:'disabled'});results.push({name,url:page.url(),width:page.viewportSize().width,overflow:await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)})};
const navigate=async(name)=>{if(page.viewportSize().width<=720){await page.getByRole('button',{name:'打开我的菜单',exact:true}).click();await page.getByRole('navigation',{name:'我的空间导航',exact:true}).getByRole('button',{name,exact:true}).click()}else await page.getByRole('button',{name,exact:true}).click()};
const setTheme=async(name)=>{await navigate('设置');if(page.viewportSize().width<=720)await page.getByRole('button',{name:'外观',exact:true}).click();await Promise.all([page.waitForResponse(r=>r.url().includes('/preferences')&&r.request().method()==='PATCH'),page.getByRole('radio',{name,exact:true}).click()]);await expect(page.getByRole('radio',{name,exact:true})).toBeChecked();};
try{
 await page.goto('http://127.0.0.1:8765/');
 await expect(page.locator('input[type=password]')).toBeVisible();await capture('final-login');
 await page.getByRole('checkbox',{name:'信任此设备',exact:true}).uncheck();await page.locator('input[type=password]').fill(password);await page.locator('input[type=password]').press('Enter');
 await expect(page.getByRole('button',{name:'首页',exact:true})).toBeVisible();results.push({name:'real-login',passed:true});
 for(const theme of ['浅色','深色']){
  await setTheme(theme);await navigate('首页');await expect(page.getByRole('heading',{name:'最近添加',exact:true})).toBeVisible();await capture(`final-desktop-home-${theme==='浅色'?'light':'dark'}`);
  await page.setViewportSize({width:390,height:844});await capture(`final-mobile-home-${theme==='浅色'?'light':'dark'}`);
  for(const name of ['资料库','合集','上传中心','任务中心','人物','分类标签','设置']){
   await navigate(name);await expect(page.locator('.mobile-top')).toBeVisible();await capture(`final-mobile-${name}-${theme==='浅色'?'light':'dark'}`);expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
  }
  await page.setViewportSize({width:1440,height:900});
 }
 await setTheme('跟随系统');await page.reload();await expect(page.getByRole('radio',{name:'跟随系统',exact:true})).toBeChecked();results.push({name:'theme-save-and-restore-system',passed:true});
 await navigate('首页');await capture('final-desktop-home');
 await writeFile(path.join(output,'acceptance.json'),JSON.stringify({url:'http://127.0.0.1:8765',mocked:false,results},null,2));
 console.log(`Real Docker login and ${results.length} acceptance checks completed.`);
}finally{await context.close();await browser.close()}




