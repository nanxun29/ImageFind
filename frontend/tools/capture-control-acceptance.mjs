import {chromium,expect} from '@playwright/test';
import {mkdir,writeFile} from 'node:fs/promises';
import path from 'node:path';
const password=process.env.IMAGEFIND_ACCEPTANCE_PASSWORD;
if(!password)throw new Error('Acceptance password required');
const output=path.resolve('../dist/ui-corrections-20261007/live');
await mkdir(output,{recursive:true});
const browser=await chromium.launch();
const context=await browser.newContext({viewport:{width:1440,height:900},locale:'zh-CN',timezoneId:'Asia/Shanghai'});
const page=await context.newPage(),results=[];
const capture=async(name)=>{await page.waitForLoadState('networkidle');await page.evaluate(()=>document.fonts.ready);await page.screenshot({path:path.join(output,`${name}.png`),animations:'disabled'});const overflow=await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth);expect(overflow).toBeLessThanOrEqual(1);results.push({name,overflow,width:page.viewportSize().width})};
const navigate=async(name)=>{if(page.viewportSize().width<=720){await page.getByRole('button',{name:'打开我的菜单',exact:true}).click();await page.getByRole('navigation',{name:'我的空间导航',exact:true}).getByRole('button',{name,exact:true}).click()}else await page.getByRole('button',{name,exact:true}).click()};
const theme=async(name)=>{await navigate('设置');if(page.viewportSize().width<=720)await page.getByRole('button',{name:'外观',exact:true}).click();await Promise.all([page.waitForResponse(r=>r.url().includes('/preferences')&&r.request().method()==='PATCH'),page.getByRole('radio',{name,exact:true}).click()])};
try{
 await page.goto('http://127.0.0.1:8765/');await page.getByRole('checkbox',{name:'信任此设备',exact:true}).uncheck();await page.locator('input[type=password]').fill(password);await page.locator('input[type=password]').press('Enter');await expect(page.getByRole('button',{name:'首页',exact:true})).toBeVisible();
 for(const mode of ['浅色','深色']){
  await page.setViewportSize({width:1440,height:900});await theme(mode);
  for(const width of [1440,390]){
   await page.setViewportSize({width,height:width===1440?900:844});const prefix=`${mode==='浅色'?'light':'dark'}-${width}`;
   if(width<=720){await page.goto('http://127.0.0.1:8765/');await page.getByRole('button',{name:'搜索',exact:true}).click()}else await navigate('搜索');
   await expect(page.locator('.side-account')).toHaveCount(0);await capture(`${prefix}-search`);
   await page.locator(width>720?'.search-box .icon-btn':'.mobile-top-search-image').click();await expect(page.getByRole('dialog',{name:'以图搜视频'})).toBeVisible();await capture(`${prefix}-image-search`);await page.keyboard.press('Escape');
   await navigate('上传中心');await expect(page.locator('.row-head-line .cell-thumb')).toHaveCount(0);await capture(`${prefix}-uploads`);
   if(width>720)await page.getByRole('button',{name:'新建下载',exact:true}).click();else{await page.getByRole('button',{name:'更多',exact:true}).click();await page.getByRole('dialog').getByRole('button',{name:'新建下载',exact:true}).click()}
   await expect(page.locator('.download-dialog')).toContainText('系统未安装 aria2c');await expect(page.locator('.download-dialog footer .primary')).toBeDisabled();await expect(page.locator('.download-dialog footer')).toHaveCSS('background-color',await page.locator('.download-dialog').evaluate(e=>getComputedStyle(e).backgroundColor));await capture(`${prefix}-unavailable-download`);await page.keyboard.press('Escape');
   await navigate('任务中心');await capture(`${prefix}-tasks`);
   if(width>720){await page.getByRole('button',{name:'账户菜单',exact:true}).click();await page.getByRole('button',{name:'个人中心',exact:true}).click();await page.getByRole('button',{name:'编辑资料',exact:true}).click()}else{await page.getByRole('button',{name:'打开我的菜单',exact:true}).click();await page.getByRole('button',{name:'编辑资料',exact:true}).click()}
   await expect(page.getByRole('dialog',{name:'编辑个人资料'})).toBeVisible();await capture(`${prefix}-profile-edit`);await page.locator('.ui-sheet-body').evaluate(e=>e.scrollTop=e.scrollHeight);await capture(`${prefix}-profile-edit-scrolled`);await page.keyboard.press('Escape');
  }
 }
 await page.setViewportSize({width:1440,height:900});await theme('跟随系统');
 await navigate('搜索');await page.evaluate(()=>document.documentElement.style.zoom='1.25');await capture('css-zoom-125-search');await page.evaluate(()=>document.documentElement.style.zoom='');
 await page.setViewportSize({width:1440,height:500});await navigate('设置');await capture('low-height-settings');
 await writeFile(path.join(output,'acceptance.json'),JSON.stringify({url:'http://127.0.0.1:8765',mocked:false,login:true,themeRestored:'system',zoomMethod:'CSS zoom 1.25 (not native browser zoom)',results},null,2));console.log(`Real Docker controls acceptance: ${results.length} captures passed.`);
}finally{await context.close();await browser.close()}
