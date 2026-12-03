import {expect,test,type Page} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
import {mkdir} from 'node:fs/promises';

async function navigate(page:Page,name:string){
 if((page.viewportSize()?.width||0)<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name,exact:true}).click()}
 else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const width of [390,1024,1837])test(`task failure groups align and headers stay visible ${width}`,async({page})=>{
 await page.setViewportSize({width,height:930});await fixtures(page);
 const rows=Array.from({length:2},(_,i)=>({id:`job-${i}`,kind:'basic',lane:'ai',status:'failed',error:'可用内存不足，请稍后主动重试',created_at:'2026-10-12T08:00:00Z',updated_at:'2026-10-12T08:00:00Z',payload:{video_id:`v${i}`},progress:0}));
 await page.route('**/api/v1/jobs?*',route=>route.fulfill({json:{items:rows,total:2,page:1,page_size:40,pages:1,retryable_failed_count:2}}));
 await page.goto('/');await navigate(page,'任务中心');
 const summary=page.locator('.task-group-summary');await expect(summary).toBeVisible();
 expect(await summary.evaluate(e=>getComputedStyle(e).display)).toBe('grid');
 const before=await summary.boundingBox();expect(before!.height).toBeLessThan(180);
 if(width>900){const header=page.locator('.task-center h1');const h=await header.boundingBox();const top=await page.locator('.topbar').boundingBox();expect(h!.y).toBeGreaterThanOrEqual(top!.y+top!.height);}
 await summary.click();await expect(page.locator('.task-group-rows .task-row')).toHaveCount(2);
 await expect(page.locator('.task-group-rows .task-row').first()).toBeVisible();
 if(width<=720){await expect(page.locator('.task-row .cell-target').first()).toBeHidden();await expect(page.locator('.task-row').first()).toHaveCSS('grid-template-areas','"name actions" "status actions"');}
 await mkdir('../dist/player-directory-fixes',{recursive:true});
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
});
for(const width of [390,1440])test(`player overlay stays inside video and reports network address with blob media ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900});await fixtures(page);
 await page.addInitScript(()=>{Object.defineProperty(HTMLMediaElement.prototype,'currentSrc',{configurable:true,get:()=>`blob:${location.origin}/opaque-media`});});
 await page.addInitScript(()=>history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',playbackCollectionId:'c',scrollY:0}},''));
 await page.goto('/');
 const directory=page.getByRole('button',{name:'播放队列',exact:true}),more=page.getByRole('button',{name:'更多播放设置',exact:true});await expect(directory).toBeVisible();
 const d=await directory.boundingBox(),m=await more.boundingBox();expect(d!.y).toBeGreaterThan(m!.y);
 await more.click();await page.getByRole('button',{name:'播放信息',exact:true}).click();
 const panel=page.getByRole('region',{name:'视频与播放信息'});await expect(panel).toBeVisible();await expect(panel).toContainText('https://media.example.test/clip.mp4');await expect(panel).not.toContainText('blob:');
 const p=await panel.boundingBox(),v=await page.locator('.player-stage').boundingBox();expect(p!.x).toBeGreaterThanOrEqual(v!.x);expect(p!.y).toBeGreaterThanOrEqual(v!.y);expect(p!.x+p!.width).toBeLessThanOrEqual(v!.x+v!.width+1);expect(p!.y+p!.height).toBeLessThanOrEqual(v!.y+v!.height+1);
 expect(await page.locator('dialog[open]').count()).toBe(0);await expect(page.locator('.player-center-controls')).toHaveCSS('visibility','hidden');
 await mkdir('../dist/player-directory-fixes',{recursive:true});
 await page.keyboard.press('Escape');await expect(panel).toHaveCount(0);
 await page.locator('video').evaluate(el=>{Object.defineProperty(el,'buffered',{get:()=>({length:1,start:()=>0,end:()=>8})});el.dispatchEvent(new Event('waiting'));});
 await expect(page.getByRole('status',{name:'加载中'})).toContainText('缓冲 99%');
});
test('people load in bounded pages, retry without losing profiles, and virtualize',async({page})=>{
 await page.setViewportSize({width:1440,height:900});await fixtures(page);
 const requests:string[]=[];let fail=true;
 await page.route('**/api/v1/people/page?*',route=>{const url=new URL(route.request().url());requests.push(url.search);if(url.searchParams.has('cursor')&&fail)return route.fulfill({status:503,json:{detail:'暂时不可用'}});const start=url.searchParams.has('cursor')?30:0;return route.fulfill({json:{items:Array.from({length:30},(_,i)=>({id:`p${start+i}`,name:`人物 ${start+i}`,face_count:1})),next_cursor:start===0?'next':null}})});
 await page.goto('/');await expect.poll(()=>requests.length).toBe(0);await navigate(page,'人物');await expect(page.getByRole('button',{name:'查看 人物 0',exact:true})).toBeVisible();
 await page.evaluate(()=>window.scrollTo(0,document.documentElement.scrollHeight));await expect(page.getByRole('button',{name:'重试',exact:true})).toBeVisible();fail=false;await page.getByRole('button',{name:'重试',exact:true}).click();
 await expect.poll(async()=>page.locator('.windowed-people').evaluate(e=>e.getBoundingClientRect().height)).toBeGreaterThan(2000);expect(requests.filter(value=>value.includes('cursor=next'))).toHaveLength(2);expect(await page.locator('.windowed-people article').count()).toBeLessThan(60);
 expect(requests.every(value=>value.includes('limit=30'))).toBe(true);
});
