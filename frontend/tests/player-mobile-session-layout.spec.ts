import {test,expect,type Page} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

async function openPage(page:Page, name:string){
 if(page.viewportSize()!.width<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name,exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const viewport of [{width:320,height:640},{width:390,height:844},{width:844,height:390},{width:1440,height:900}]){
 for(const colorScheme of ['light','dark'] as const)test(`landscape frame and buffer controls ${viewport.width} ${colorScheme}`,async({page})=>{
  await page.setViewportSize(viewport);await page.emulateMedia({colorScheme,reducedMotion:'no-preference'});await fixtures(page);
  await page.addInitScript(()=>{
   Object.defineProperties(HTMLVideoElement.prototype,{videoWidth:{configurable:true,get:()=>1080},videoHeight:{configurable:true,get:()=>1920}});
   history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',scrollY:0}},'');
  });
  await page.goto('/');const stage=page.locator('.player-stage');await expect(stage).toBeVisible();
  await stage.locator('video').evaluate(v=>v.dispatchEvent(new Event('waiting')));
  const status=page.getByRole('status',{name:'加载中'});await expect(status).toBeVisible();
  const frame=await stage.boundingBox(),s=await status.boundingBox(),h=await stage.locator('.player-controls>header').boundingBox(),f=await stage.locator('.player-controls>footer').boundingBox();
  const diagnostic=JSON.stringify({frame,s,h,f,style:await status.evaluate(el=>{const css=getComputedStyle(el);return {height:css.height,minHeight:css.minHeight,padding:css.padding,fontSize:css.fontSize,lineHeight:css.lineHeight,children:[...el.children].map(child=>({tag:child.tagName,height:child.getBoundingClientRect().height,display:getComputedStyle(child).display}))}})});
  expect(frame!.width/frame!.height).toBeCloseTo(16/9,2);
  expect(s!.y).toBeGreaterThanOrEqual(h!.y+h!.height-1);
  expect(s!.y+s!.height,diagnostic).toBeLessThanOrEqual(f!.y+1);
  expect(f!.y+f!.height).toBeLessThanOrEqual(frame!.y+frame!.height);
  expect(frame!.y+frame!.height-f!.y-f!.height).toBeLessThanOrEqual(1);
  for(const item of await stage.locator('.player-control-row>button:visible,.player-time').all()){
   const r=await item.boundingBox();expect(r!.x).toBeGreaterThanOrEqual(frame!.x);expect(r!.x+r!.width).toBeLessThanOrEqual(frame!.x+frame!.width+1);
  }
  await mkdir('../dist/mobile-session-layout',{recursive:true});await page.screenshot({path:`../dist/mobile-session-layout/player-${viewport.width}-${colorScheme}.png`});
 });
}
for(const reducedMotion of ['reduce','no-preference'] as const)test(`search, upload and modal viewport ${reducedMotion}`,async({page})=>{
 await page.setViewportSize({width:390,height:844});await page.emulateMedia({reducedMotion});await fixtures(page);
 await page.route('**/api/v1/sources',r=>r.fulfill({json:[{id:'s',name:'测试库',kind:'local',config:{writable:true},enabled:true}]}));
 await page.goto('/');await page.locator('.mobile-top').getByRole('button',{name:'搜索',exact:true}).click();
 const searchFrame=await page.locator('.mobile-top-search').boundingBox(),submit=await page.locator('.mobile-top-search-submit').boundingBox();
 expect(searchFrame!.x+searchFrame!.width-submit!.x-submit!.width).toBeLessThanOrEqual(2);
 const type=page.locator('.recognition-filter button').first(),filter=page.locator('.search-filter-toggle');
 await expect(type).toBeVisible();expect((await type.boundingBox())!.height).toBe((await filter.boundingBox())!.height);
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
 await filter.click();const sheet=page.getByRole('dialog',{name:'搜索筛选',exact:true});await expect(sheet).toBeVisible();
 await page.waitForTimeout(200);
 const before=await sheet.boundingBox();expect(before!.x).toBeGreaterThanOrEqual(0);
 await page.evaluate(()=>{const v=visualViewport!;Object.defineProperty(v,'height',{configurable:true,value:340});v.dispatchEvent(new Event('resize'))});
 await expect.poll(async()=>{const b=await sheet.boundingBox();return b!.y+b!.height}).toBeLessThanOrEqual(340);
 await sheet.getByRole('button',{name:'关闭',exact:true}).click();await expect(sheet).toHaveCount(0);
 await page.evaluate(()=>{delete (visualViewport as unknown as {height?:number}).height;visualViewport!.dispatchEvent(new Event('resize'))});
 await openPage(page,'上传中心');
 const trigger=page.locator('.mobile-top').getByRole('button',{name:'上传中心',exact:true});
 await trigger.click();
 if(reducedMotion==='no-preference')await page.evaluate(()=>{document.documentElement.dataset.imagefindAccess='gateway';document.body.classList.add('access-gateway-body')});
 const upload=page.locator('dialog.modal-backdrop>.upload-dialog');await expect(upload).toBeVisible();
 const r=await upload.boundingBox();expect(r!.height).toBeLessThan(800);
 await expect(upload).toHaveCSS('border-radius','16px');
 await expect(upload.getByRole('button',{name:'开始上传',exact:true})).toBeInViewport();
 await expect(upload.getByRole('button',{name:'关闭',exact:true})).toBeInViewport();
 await mkdir('../dist/mobile-session-layout',{recursive:true});await page.screenshot({path:`../dist/mobile-session-layout/upload-${reducedMotion}.png`});
});
