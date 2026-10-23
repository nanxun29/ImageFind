import {expect,test,type Page} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

async function navigate(page:Page,name:string,width:number){
 if(width<=720&&name==='搜索'){await page.getByRole('banner').getByRole('button',{name:'搜索',exact:true}).click();return}
 if(width<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name,exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const width of [320,390,768,1440])for(const theme of ['light','dark'] as const)test(`layout ${width} ${theme}`,async({page})=>{
 await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});await fixtures(page);
 const jobs=[0,1].map(i=>({id:`job${i}`,kind:'scan_source',lane:'scan',status:'queued',progress:0,message:'等待中',created_at:'2026-10-16T00:00:00Z',title:`媒体来源 ${i+1}`,source_name:`媒体来源 ${i+1}`}));
 await page.route('**/api/v1/jobs?*',route=>route.fulfill({json:{items:jobs,page:1,page_size:10,total:2,pages:1,retryable_failed_count:0}}));
 await page.route('**/api/v1/system/resources',route=>route.fulfill({json:{profile:'balanced',lanes:{},running_jobs:0,paused_jobs:0}}));
 await page.goto('/');await expect(page.locator('.video-card:visible').first()).toBeVisible();
 await mkdir('../dist/ux-refinement',{recursive:true});
 const shot=async(name:string)=>page.screenshot({animations:'disabled',path:`../dist/ux-refinement/${name}-${width}-${theme}.png`});
 if(width<=720){const upload=page.locator('.mobile-top .mobile-upload-status');await expect(upload).toHaveCSS('background-color','rgba(0, 0, 0, 0)')}
 await navigate(page,'任务中心',width);await expect(page.locator('.task-row')).toHaveCount(2);
 await page.locator('.task-row input[type=checkbox]').first().check();
 const bar=page.locator('.task-selection-bar');await expect(bar).toBeVisible();
 const buttons=await bar.locator('button').all();
 for(const button of buttons){const bounds=await button.boundingBox();expect(bounds!.x).toBeGreaterThanOrEqual(0);expect(bounds!.x+bounds!.width).toBeLessThanOrEqual(width);expect(bounds!.height).toBeGreaterThanOrEqual(44)}
 await shot('tasks');
 await navigate(page,'合集',width);
 const manage=page.getByRole('button',{name:'管理合集',exact:true});
 if(await manage.isVisible()){const icon=await manage.locator('svg').boundingBox(),box=await manage.boundingBox();expect(Math.abs(icon!.y+icon!.height/2-box!.y-box!.height/2)).toBeLessThan(1)}
 await shot('collections');
 await navigate(page,'搜索',width);
 if(width<=720){
  const search=page.locator('.mobile-top-search'),input=search.locator('input:not([type=file])');
  const box=await search.boundingBox(),field=await input.boundingBox();expect(field!.width).toBeGreaterThan(30);expect(Math.abs(field!.y+field!.height/2-box!.y-box!.height/2)).toBeLessThan(1);
  await page.getByRole('button',{name:'筛选',exact:true}).click();
  const dialog=page.getByRole('dialog',{name:'搜索筛选'}),close=dialog.getByRole('button',{name:'关闭',exact:true});
  await expect(dialog).toHaveCSS('padding-top','16px');
  const bounds=await close.boundingBox();expect(bounds!.width).toBe(44);expect(bounds!.height).toBe(44);
  await shot('search-filter');await close.click();
 }
 await shot('search');
 await expect(page.locator('body')).toHaveJSProperty('scrollWidth',width);
});
