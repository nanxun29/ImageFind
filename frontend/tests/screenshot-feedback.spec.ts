import { mockCompletedSearch } from "./fixtures/search-tasks";
import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
import {mkdtemp,mkdir,writeFile,rm} from 'node:fs/promises';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
test.use({actionTimeout:15000});

for(const width of [390,1440]) {
 test(`player controls and interrupted play ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);await page.goto('/');
  await page.locator('.video-card:visible').first().click();
  await expect(page.locator('.player-center-controls button')).toHaveCount(0);
  const stage=await page.locator('.custom-player').boundingBox();
  const lock=page.getByRole('button',{name:'锁定播放器',exact:true});
  const box=await lock.boundingBox();expect(box!.x-stage!.x).toBeLessThan(30);expect(Math.abs(box!.y+box!.height/2-stage!.y-stage!.height/2)).toBeLessThan(3);
  await page.locator('video').evaluate(video=>{video.pause();video.play=()=>Promise.reject(new DOMException('interrupted by pause','AbortError'))});
  await page.locator('.player-control-row').getByRole('button',{name:'播放',exact:true}).click();
  await expect(page.locator('.player-center-status.error')).toHaveCount(0);
  await lock.click();await expect(page.getByRole('button',{name:'解锁播放器'})).toBeVisible();
  await page.getByRole('button',{name:'解锁播放器'}).click();
  await page.screenshot({path:`../dist/feedback-20261024/player-${width}.png`});
 });
 test(`account has its own settings page ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);await page.goto('/#/settings/account');
  await expect(page.locator('.account-settings')).toBeVisible();
  await expect(page.getByRole('dialog',{name:'编辑个人资料'})).toHaveCount(0);
  await expect(page.locator('.account-settings').getByRole('button',{name:'保存昵称'})).toBeVisible();
  await page.screenshot({path:`../dist/feedback-20261024/account-${width}.png`});
 });
}
test('mobile recognition filters stay on one compact row',async({page})=>{
 await page.setViewportSize({width:390,height:844});await fixtures(page);await page.goto('/');await page.getByRole('button',{name:'搜索',exact:true}).click();
 const row=page.locator('.search-toolbar');await expect(row).toBeVisible();
 expect((await row.boundingBox())!.height).toBeLessThan(65);
 const positions=await page.locator('.recognition-filter button').evaluateAll(nodes=>nodes.map(n=>n.getBoundingClientRect().y));
 expect(Math.max(...positions)-Math.min(...positions)).toBeLessThan(2);
 await page.screenshot({path:'../dist/feedback-20261024/search-390.png'});
});
test('desktop folder input preserves nested names in upload queue',async({page})=>{
 await fixtures(page);await page.goto('/');
 const result=await page.evaluate(async()=>{
  const {UploadQueue}=await import('/src/uploadQueue.ts');
  const queue=new UploadQueue();
  // Keep tasks queued; inspect the payload that will be used after reconnect.
  Object.defineProperty(queue,'online',{value:false,writable:true});
  await queue.setAccount('folder-feedback');
  const files=['Trip/a/same.mp4','Trip/b/same.mp4'].map(path=>{const file=new File(['x'],'same.mp4');Object.defineProperty(file,'webkitRelativePath',{value:path});return file});
  await queue.enqueue(files,{sourceId:'s',relativePath:'目标',conflict:'rename'});
  return queue.snapshot().map(entry=>({path:entry.relativePath,name:entry.name,preserve:entry.preserveStructure}));
 });
 expect(result).toEqual([{path:'目标/Trip/a',name:'same.mp4',preserve:true},{path:'目标/Trip/b',name:'same.mp4',preserve:true}]);
});
test('video choice always allocates a visible cover',async({page})=>{
 await page.setViewportSize({width:1440,height:900});await fixtures(page);
 const tag={id:'travel',name:'旅行',video_count:1,ai_enabled:false,ai_method:'visual',ai_threshold:.28,match_terms:[]};
 await page.route('**/api/v1/tag-groups',route=>route.fulfill({json:[{id:'default',name:'未分组',tags:[tag],selection_mode:'multi'}]}));
 await page.route('**/api/v1/tags/travel/examples',route=>route.fulfill({json:[]}));
 await page.route('**/api/v1/videos?*',route=>route.fulfill({json:[{id:'v',title:'视频封面验证',display_name:'v.mp4',tag_items:[],tags:[],actors:[],duration_ms:60000,thumbnail_url:'/candidate.svg'}]}));
 await page.goto('/');await page.locator('.sidebar').getByRole('button',{name:'分类标签',exact:true}).click();await page.getByLabel('分类菜单 旅行').click();await page.getByRole('menuitem',{name:'添加示例视频',exact:true}).click();
 const sheet=page.getByRole('dialog',{name:'选择视频',exact:true});await expect(sheet.locator('.thumb-media')).toHaveClass(/loaded/);
 expect((await sheet.locator('.example-video-cover').boundingBox())!.width).toBeGreaterThan(90);
 await page.screenshot({path:'../dist/feedback-20261024/video-choice.png'});
});
test('task management sheet uses styled controls within the viewport',async({page})=>{
 await page.setViewportSize({width:390,height:844});await fixtures(page);
 await page.route('**/api/v1/jobs**',route=>route.fulfill({json:{items:[],page:1,pages:1,total:0,counts:{},retryable_failed_count:0}}));
 await page.goto('/');await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name:'任务中心',exact:true}).click();await page.getByRole('banner').getByRole('button',{name:'更多',exact:true}).click();
 const sheet=page.getByRole('dialog',{name:'筛选与管理'});await expect(sheet).toBeVisible();
 for(const select of await sheet.locator('select').all())await expect(select).toHaveCSS('opacity','0');await expect(sheet.locator('button[role=combobox]')).toHaveCount(2);
 const overflow=await sheet.evaluate(node=>node.scrollWidth>node.clientWidth+1);expect(overflow).toBe(false);
 await page.screenshot({path:'../dist/feedback-20261024/task-sheet-390.png'});
});
test('profile batch actions use a single exit on one row',async({page})=>{
 await page.setViewportSize({width:1024,height:900});await fixtures(page);await page.goto('/');
 await page.getByRole('button',{name:'账户菜单',exact:true}).click();await page.locator('.account-popover').getByRole('button',{name:'个人中心',exact:true}).click();
 await page.getByRole('button',{name:'批量管理',exact:true}).click();
 const bar=page.locator('.profile-selection-bar');await expect(bar).toBeVisible();
 await expect(page.getByRole('button',{name:'完成',exact:true})).toHaveCount(1);await expect(bar.getByRole('button',{name:'取消',exact:true})).toHaveCount(0);
 const tops=await bar.locator('button').evaluateAll(nodes=>nodes.map(node=>node.getBoundingClientRect().top));expect(Math.max(...tops)-Math.min(...tops)).toBeLessThan(2);
 await page.screenshot({path:'../dist/feedback-20261024/profile-batch.png'});
});
test('collection management gives video information its own width',async({page})=>{
 await page.setViewportSize({width:1024,height:900});await fixtures(page);await page.goto('/');await page.locator('.sidebar .nav-item-4').click();
 await page.locator('.collection-grid .collection').first().click();await page.getByRole('button',{name:'管理合集',exact:true}).click();
 const row=page.locator('.collection-video-row').first();await expect(row).toBeVisible();
 expect((await row.locator(':scope > div').first().boundingBox())!.width).toBeGreaterThan(100);
 expect((await row.locator('.collection-row-actions').boundingBox())!.y).toBeGreaterThan((await row.locator(':scope > div').first().boundingBox())!.y);
 await page.screenshot({path:'../dist/feedback-20261024/collection-management.png'});
});
test('search error places retry alongside readable details',async({page})=>{
 await page.setViewportSize({width:1024,height:900});await fixtures(page);
 await mockCompletedSearch(page,route=>route.fulfill({status:503,json:{detail:'可用内存不足，请稍后重试'}}));
 await page.goto('/');await page.locator('.nav-item-2').click();
 const input=page.getByRole('textbox',{name:'描述你想找的画面'});await input.fill('测试');await input.press('Enter');
 const alert=page.locator('.error.banner');await expect(alert).toContainText('搜索失败');await alert.locator('summary').click();
 const text=await alert.locator(':scope > span').boundingBox(),button=await alert.getByRole('button',{name:'重试'}).boundingBox();expect(button!.x).toBeGreaterThanOrEqual(text!.x+text!.width);
 await page.screenshot({path:'../dist/feedback-20261024/search-error.png'});
});

test('folder picker discovers nested videos and reports unsupported files',async({page})=>{
 const root=await mkdtemp(join(tmpdir(),'imagefind-folder-'));
 try{
  const folder=join(root,'Trip');await mkdir(join(folder,'a'),{recursive:true});await mkdir(join(folder,'b'));
  await writeFile(join(folder,'a','same.mp4'),'video-a');await writeFile(join(folder,'b','same.mp4'),'video-b');await writeFile(join(folder,'notes.txt'),'notes');
  await fixtures(page);await page.route('**/api/v1/sources',route=>route.fulfill({json:[{id:'s',name:'上传库',kind:'local',config:{writable:true}}]}));
  await page.goto('/');await page.locator('.topbar').getByRole('button',{name:'上传',exact:true}).click();
  await page.locator('input[webkitdirectory]').setInputFiles(folder);
  await expect(page.locator('.selected-files > div')).toHaveCount(2);
  await expect(page.locator('.selected-files')).toContainText('Trip/a/same.mp4');await expect(page.locator('.selected-files')).toContainText('Trip/b/same.mp4');
  await expect(page.locator('.upload-dialog .status-line')).toContainText('已跳过 1 个非视频文件');
 }finally{await rm(root,{recursive:true,force:true})}
});
test('next episode follows a filtered list and stops at its end',async({page})=>{
 await fixtures(page);
 const video=(id:number)=>({id:`v${id}`,title:`测试视频 ${id}`,display_name:`v${id}.mp4`,source_id:"s",source_name:"云盘",source_kind:"webdav",source_mode:"direct",playback_url:`/api/v1/videos/v${id}/stream`,download_url:`/api/v1/videos/v${id}/download`,duration_ms:120000,progress_ms:0,actors:[],tags:[],tag_items:[],favorited:true});
 await page.route('**/api/v1/videos?favorite=true**',route=>route.fulfill({json:[video(2),video(5)]}));
 await page.goto('/');await page.getByRole('button',{name:'账户菜单',exact:true}).click();await page.locator('.account-popover').getByRole('button',{name:'个人中心',exact:true}).click();
 await page.locator('.profile-videos .video-card').first().click();
 await page.locator('.player-control-row').getByRole('button',{name:'下一集',exact:true}).click();
 await expect(page.locator('.player-title h1')).toHaveText('测试视频 5');
 await expect(page.getByRole('button',{name:'下一集',exact:true})).toBeDisabled();
});
