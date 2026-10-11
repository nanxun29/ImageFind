import {chromium,expect} from '@playwright/test';
import {readFile,writeFile} from 'node:fs/promises';
import path from 'node:path';
const output=path.resolve('../dist/ui-round3-20261007/live');
const browser=await chromium.launch({headless:true});const context=await browser.newContext({viewport:{width:1440,height:900},locale:'zh-CN'});const page=await context.newPage();
const captures=[];
const shot=async(name)=>{await page.screenshot({path:path.join(output,`${name}.png`),animations:'disabled'});expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);captures.push(name)};
try{
 await page.goto('http://127.0.0.1:8765/');await page.locator('input[type=password]').fill(process.env.IMAGEFIND_ACCEPTANCE_PASSWORD);await page.locator('input[type=password]').press('Enter');await expect(page.getByRole('button',{name:'首页',exact:true})).toBeVisible();
 const videos=await (await page.request.get('http://127.0.0.1:8765/api/v1/videos?limit=200')).json();const video=videos.find(v=>v.display_name.includes('ui-acceptance-20261007'));
 for(const mode of ['浅色','深色']){
  await page.setViewportSize({width:1440,height:900});await page.getByRole('button',{name:'设置',exact:true}).click();await page.locator('.settings-segments').getByRole('button',{name:'外观',exact:true}).click();await page.getByRole('radio',{name:mode,exact:true}).click();
  await page.getByRole('button',{name:'资料库',exact:true}).click();await page.getByRole('button',{name:video.title||video.display_name,exact:true}).first().click();await expect(page.locator('.player-stage video')).toBeVisible();await page.setViewportSize({width:390,height:844});await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'设置封面',exact:true}).click();const cover=page.getByRole('dialog',{name:'设置视频封面'});await cover.locator('input[type=file]').setInputFiles({name:'portrait.png',mimeType:'image/png',buffer:await readFile('../dist/ui-round3-20261007/portrait.png')});
  await expect(cover).toBeVisible();await shot(`${mode==='浅色'?'light':'dark'}-390-cover-preview`);await page.setViewportSize({width:320,height:568});await shot(`${mode==='浅色'?'light':'dark'}-320-cover-preview`);await page.keyboard.press('Escape');
  await page.setViewportSize({width:1440,height:540});await page.getByRole('button',{name:'设置',exact:true}).click();await page.locator('.settings-segments').getByRole('button',{name:'AI 识别',exact:true}).click();await page.getByRole('button',{name:'查看模型',exact:true}).click();await page.getByRole('button',{name:'下载与高级配置'}).click();await shot(`${mode==='浅色'?'light':'dark'}-low-height-advanced`);await page.keyboard.press('Escape');await page.keyboard.press('Escape');
 }
 await page.setViewportSize({width:1440,height:900});await page.locator('.settings-segments').getByRole('button',{name:'外观',exact:true}).click();await page.getByRole('radio',{name:'跟随系统',exact:true}).click();
 await writeFile(path.join(output,'supplement.json'),JSON.stringify({mocked:false,captures,themeRestored:'system'},null,2));console.log(`${captures.length} additional real responsive captures; original system theme restored.`);
}finally{await browser.close()}

