import {test,expect,type Page} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
import {mkdir} from 'node:fs/promises';
test.beforeEach(async({page})=>{await page.route('**/api/v1/videos/page?*',route=>route.fulfill({status:404,json:{detail:'legacy fixture'}}))});
async function navigate(page:Page,name:string){
 if((page.viewportSize()?.width||1440)<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name,exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const width of [390,1440])test(`cover loading remains inside its visible bounds at ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900});
 let release!:()=>void;const gate=new Promise<void>(resolve=>release=resolve);
 await page.route('**/api/v1/videos?*',route=>route.fulfill({json:[{id:'v',title:'长视频',display_name:'long.mp4',tag_items:[],actors:[],tags:[],duration_ms:3001000,thumbnail_url:'/slow-cover.svg'}]}));
 await page.route('**/slow-cover.svg',async route=>{await gate;await route.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="160" height="90"><rect width="160" height="90" fill="#456"/></svg>'})});
 await page.goto('/tests/fixtures/auto-load.html');
 const cover=page.locator('.browser-cover').first(),status=cover.getByRole('status');await expect(status).toContainText('封面加载中');
 const box=await cover.boundingBox(),placeholder=await status.boundingBox(),text=await status.locator('small').boundingBox();
 expect(Math.abs((placeholder!.y+placeholder!.height/2)-(box!.y+box!.height/2))).toBeLessThan(2);
 expect(text!.y).toBeGreaterThanOrEqual(box!.y);expect(text!.y+text!.height).toBeLessThanOrEqual(box!.y+box!.height);
 await mkdir('../dist/person-category-corrections',{recursive:true});await page.screenshot({path:`../dist/person-category-corrections/cover-loading-${width}.png`});
 release();await expect(cover.locator('.thumb-media')).toHaveClass(/loaded/);await expect(status).toHaveCount(0);
});
test('failed cover settles to an error instead of an endless spinner',async({page})=>{
 await page.route('**/api/v1/videos?*',route=>route.fulfill({json:[{id:'v',title:'video',display_name:'video',tag_items:[],thumbnail_url:'/broken-cover.jpg'}]}));
 await page.route('**/broken-cover.jpg',route=>route.fulfill({status:404,body:''}));await page.goto('/tests/fixtures/auto-load.html');
 await expect(page.locator('.thumb-placeholder')).toContainText('封面加载失败');await expect(page.locator('.thumb-placeholder .spin')).toHaveCount(0);
});
for(const width of [390,1440])test(`manual merge is discoverable, confirmed and retryable at ${width}`,async({page})=>{
 await page.setViewportSize({width,height:1000});await fixtures(page);let fail=true;const writes:unknown[]=[];
 const keeper={id:'keep',name:'保留人物',face_count:1,is_named:1},source={id:'duplicate',name:'重复人物',face_count:2,is_named:1};
 await page.route('**/api/v1/people',route=>route.fulfill({json:[keeper,source]}));
 await page.route('**/api/v1/people/page?*',route=>route.fulfill({json:{items:[keeper,source],next_cursor:null}}));
 await page.route('**/api/v1/people/keep',route=>route.fulfill({json:keeper}));
 await page.route('**/api/v1/people/keep/faces?*',route=>route.fulfill({json:[]}));
 await page.route('**/api/v1/people/keep/merge',route=>{writes.push(route.request().postDataJSON());return route.fulfill(fail?{status:409,json:{detail:'请刷新后重试'}}:{json:{ok:true,id:'keep',face_count:3}})});
 await page.goto('/');await navigate(page,'人物');await page.getByRole('button',{name:'管理人物',exact:true}).first().click();
 let manager=page.getByRole('dialog',{name:'管理人物',exact:true});await expect(manager).toBeVisible();await manager.getByLabel('重复人物 · 2 张人脸').check();
 async function merge(){await manager.getByRole('button',{name:'合并人物',exact:true}).click();await page.getByRole('dialog',{name:'确认合并人物',exact:true}).getByRole('button',{name:'确认',exact:true}).click()}
 await merge();await expect(manager.getByRole('alert')).toContainText('请刷新后重试');await expect(manager.getByLabel('重复人物 · 2 张人脸')).toBeChecked();
 fail=false;await merge();await expect(manager).not.toBeVisible();expect(writes).toEqual([{source_ids:['duplicate']},{source_ids:['duplicate']}]);
});
test('tag cards browse directly and expose example matching before enabling AI',async({page})=>{
 await page.setViewportSize({width:1440,height:900});await fixtures(page);
 const tag={id:'travel',name:'旅行',video_count:1,ai_enabled:false,ai_method:'visual',ai_threshold:.28,match_terms:[]};
 await page.route('**/api/v1/tag-groups',route=>route.fulfill({json:[{id:'default',name:'未分组',tags:[tag],selection_mode:'multi'}]}));
 await page.route('**/api/v1/tags/travel/examples',route=>route.fulfill({json:[]}));
 await page.goto('/');await navigate(page,'分类标签');
 await expect(page.getByRole('button',{name:'浏览标签 旅行',exact:true})).toBeVisible();await expect(page.getByRole('button',{name:'浏览标签 未分组',exact:true})).toHaveCount(0);
 await page.getByLabel('分类菜单 旅行').click();await page.getByRole('menuitem',{name:'添加示例视频',exact:true}).click();
 await expect(page.getByRole('dialog',{name:'选择视频',exact:true})).toBeVisible();await page.getByRole('dialog',{name:'选择视频',exact:true}).getByRole('button',{name:'关闭',exact:true}).click();
 await expect(page.getByLabel('启用 AI 建议')).toBeChecked();
 await expect(page.getByRole('button',{name:'选择示例视频与画面'})).toBeVisible();
});

test('accepting example suggestions refreshes videos, categories and home',async({page})=>{
 await page.setViewportSize({width:1440,height:900});await fixtures(page);
 const tag={id:'travel',name:'旅行',video_count:1,ai_enabled:true,ai_method:'examples',ai_threshold:.28,example_threshold:.75,match_terms:[]};
 let accepted=false;const requests:string[]=[];
 page.on('request',request=>{const url=new URL(request.url());if(['/api/v1/videos','/api/v1/home','/api/v1/tag-groups'].includes(url.pathname))requests.push(url.pathname)});
 await page.route('**/api/v1/tag-groups',route=>route.fulfill({json:[{id:'default',name:'未分组',tags:[tag],selection_mode:'multi'}]}));
 await page.route('**/api/v1/tags/travel/examples',route=>route.fulfill({json:[]}));
 await page.route('**/api/v1/tag-suggestions?*',route=>route.fulfill({json:!accepted&&new URL(route.request().url()).searchParams.has('tag_id')?[{id:'suggestion',tag_id:'travel',video_title:'待分类视频',confidence:.9,evidence:[]}]:[]}));
 await page.route('**/api/v1/tag-suggestions/decide',route=>{accepted=true;return route.fulfill({json:{ok:true}})});
 await page.goto('/');await navigate(page,'分类标签');await page.getByLabel('分类菜单 旅行').click();await page.getByRole('menuitem',{name:'编辑分类',exact:true}).click();
 const editor=page.getByRole('region',{name:'示例画面分类'});
 await editor.getByRole('button',{name:'刷新待确认建议'}).click();await editor.getByLabel('待分类视频 · 相似度 0.900').check();
 const baseline=requests.length;await editor.getByRole('button',{name:'接受所选',exact:true}).click();
 await expect(editor.getByLabel('待分类视频 · 相似度 0.900')).toHaveCount(0);
 await expect.poll(()=>new Set(requests.slice(baseline)).size).toBe(3);
});
