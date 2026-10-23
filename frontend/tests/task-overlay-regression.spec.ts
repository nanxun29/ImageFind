import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
for(const width of [390,1440])test(`paused tasks show one warning and themed search ${width}`,async({page})=>{
 await fixtures(page);await page.setViewportSize({width,height:900});
 await page.route('**/api/v1/jobs?*',r=>r.fulfill({json:{items:[],page:1,pages:1,total:492,page_size:20,retryable_failed_count:3}}));
 await page.route('**/api/v1/system/resources',r=>r.fulfill({json:{manual_pause:true,running_jobs:0,paused_jobs:489,lanes:{ai:{queued:488,limit:1,pressure_reason:'管理员已暂停 AI 与扫描'},scan:{queued:1,limit:1,pressure_reason:'管理员已暂停 AI 与扫描'}},policy:{}}}));
 await page.addInitScript(()=>history.replaceState({imagefindNavigation:{kind:'page',page:'tasks',scrollY:0}},''));await page.goto('/');
 await page.getByRole('button',{name:'更多筛选与任务工具',exact:true}).click();
 await expect(page.locator('.task-pause-banner')).toHaveCount(1);await expect(page.locator('.lane-strip .paused')).toHaveCount(0);
 const input=page.getByPlaceholder('搜索类型、消息、错误或视频标题');await expect(input).toHaveCSS('border-radius','10px');await input.fill('测试');
 if(width<720){const bar=page.locator('.task-search-bar');expect(await bar.evaluate(el=>el.scrollWidth<=el.clientWidth)).toBe(true);await expect(bar).toHaveCSS('display','grid');expect((await input.boundingBox())!.width).toBeGreaterThan(150);expect((await page.locator('.task-sort').boundingBox())!.y).toBeGreaterThan((await input.boundingBox())!.y)}
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
 await page.screenshot({path:`../dist/player-overlays/tasks-${width}.png`});
});
