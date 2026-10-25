import {test,expect,type Page} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
async function navigate(page:Page,name:string){
 if(page.viewportSize()!.width<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name,exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const width of [390,1440])test(`category menus dismiss and restore focus ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900});await fixtures(page);await page.route('**/api/v1/tag-groups',route=>route.fulfill({json:[{id:'g',name:'类型',selection_mode:'single',tags:[{id:'t1',name:'旅行',match_terms:[],ai_enabled:false,ai_method:'visual',ai_threshold:.28},{id:'t2',name:'生活',match_terms:[],ai_enabled:false,ai_method:'visual',ai_threshold:.28}]}]}));await page.goto('/');await navigate(page,'分类标签');
 const first=page.getByLabel('分类菜单 旅行'),second=page.getByLabel('分类菜单 生活');
 await first.click();await expect(first).toHaveAttribute('aria-expanded','true');await second.click();await expect(first).toHaveAttribute('aria-expanded','false');await expect(page.locator('.category-action-popover')).toHaveCount(1);
 await page.keyboard.press('Escape');await expect(second).toBeFocused();await expect(page.locator('.category-action-popover')).toHaveCount(0);
 await first.click();await page.getByRole('heading',{name:'分类浏览',exact:true}).click();await expect(page.locator('.category-action-popover')).toHaveCount(0);
 await first.click();await page.getByRole('menuitem',{name:'编辑分类',exact:true}).click();await expect(page.locator('.category-action-popover')).toHaveCount(0);await page.keyboard.press('Escape');await expect(first).toBeFocused();
});
for(const size of [{width:844,height:390},{width:640,height:320}])test(`portrait controls remain usable on short screen ${size.width}`,async({page})=>{
 await page.setViewportSize(size);await fixtures(page);await page.addInitScript(()=>{Object.defineProperties(HTMLVideoElement.prototype,{videoWidth:{get:()=>1080},videoHeight:{get:()=>1920}});history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0'}},'')});
 await page.goto('/');const stage=page.locator('.player-stage');// Approved player frame remains 16:9; portrait content is contained inside it.
 await expect(stage).toHaveCSS('aspect-ratio','16 / 9');await stage.locator('video').evaluate(v=>v.pause());
 const compact=await page.getByRole('button',{name:'更多播放设置',exact:true}).isVisible();
 for(const name of ['全屏',compact?'更多播放设置':'画面设置']){const button=page.getByRole('button',{name,exact:true});const b=await button.boundingBox(),s=await stage.boundingBox();expect(b!.x).toBeGreaterThanOrEqual(s!.x);expect(b!.x+b!.width).toBeLessThanOrEqual(s!.x+s!.width+1);expect(b!.y+b!.height).toBeLessThanOrEqual(s!.y+s!.height+1);}
 if(compact)await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
 await page.getByRole('button',{name:'画面设置',exact:true}).click();await expect(page.getByRole('dialog',{name:'画面设置',exact:true})).toBeVisible();
 if(process.env.CAPTURE_UI)await page.screenshot({path:`../dist/ui-hardening/short-player-${size.width}.png`});
});
test('people rows measure enlarged text while remaining virtualized',async({page})=>{
 await page.setViewportSize({width:1024,height:900});await fixtures(page);
 await page.route('**/api/v1/people/page?*',route=>route.fulfill({json:{items:Array.from({length:120},(_,i)=>({id:`p${i}`,name:`很长的人物名称第 ${i} 位`,face_count:123})),next_cursor:null}}));
 await page.goto('/');await navigate(page,'人物');const root=page.locator('.windowed-people');await expect(root.locator('article').first()).toBeVisible();
 const before=await root.evaluate(e=>e.getBoundingClientRect().height);
 await page.addStyleTag({content:'.windowed-people h3{font-size:32px!important}.windowed-people p{font-size:26px!important}'});
 await expect.poll(async()=>root.evaluate(e=>e.getBoundingClientRect().height)).toBeGreaterThan(before);
 expect(await root.locator('article').count()).toBeLessThan(120);
 const rowHeight=await root.locator('.people-grid').evaluate(e=>parseFloat(getComputedStyle(e).gridAutoRows));
 for(const card of await root.locator('article').all()){const box=await card.boundingBox();expect(box!.height).toBeLessThanOrEqual(rowHeight+1)}
 if(process.env.CAPTURE_UI)await page.screenshot({path:'../dist/ui-hardening/people-large-text.png'});
});
