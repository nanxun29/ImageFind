import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
for(const width of [390,1440])for(const theme of ['light','dark'] as const){
 test(`failure and loading bounds ${width} ${theme}`,async({page})=>{
  await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme});await fixtures(page);
  const person={id:'p',name:'测试人物',face_count:3,is_named:true};
  await page.route('**/api/v1/people/page?*',r=>r.fulfill({json:{items:[person],next_cursor:null}}));
  await page.route('**/api/v1/people/p',r=>r.fulfill({json:person}));
  let release!:()=>void;const pending=new Promise<void>(r=>{release=r});
  await page.route('**/api/v1/people/p/videos/page?*',async r=>{await pending;await r.fulfill({json:{items:[],next_cursor:null}})});
  await page.goto('/');
  if(width<=720){await page.getByRole('button',{name:'打开我的菜单'}).click();await page.getByRole('dialog').getByRole('button',{name:'人物',exact:true}).click()}
  else await page.locator('.sidebar').getByRole('button',{name:'人物',exact:true}).click();
  await page.getByRole('button',{name:'查看 测试人物',exact:true}).click();
  const loader=page.locator('.person-detail .async-notice');await expect(loader).toBeVisible();
  const parent=await page.locator('.person-detail .auto-load-more').boundingBox(),box=await loader.boundingBox();
  expect(Math.abs(box!.width-parent!.width)).toBeLessThan(2);
  await page.screenshot({path:`../dist/bug-20261027/person-${width}-${theme}.png`});release();
  await page.goto('/#/home');await page.locator('.video-card:visible').first().click();
  await expect(page.getByRole('button',{name:'更多播放设置',exact:true})).toHaveCSS('background-color','rgba(0, 0, 0, 0)');
  await page.locator('video').evaluate(video=>{video.pause();video.play=()=>Promise.reject(new Error('模拟直连初始化失败：'+ 'LongDiagnostic'.repeat(30)))});
  await page.locator('.player-control-row').getByRole('button',{name:'播放',exact:true}).click();
  const error=page.locator('.player-center-status.error');await expect(error).toBeVisible();
  const stage=await page.locator('.custom-player').boundingBox(),err=await error.boundingBox();
  expect(err!.x).toBeGreaterThanOrEqual(stage!.x);expect(err!.x+err!.width).toBeLessThanOrEqual(stage!.x+stage!.width);
  expect(err!.y).toBeGreaterThanOrEqual(stage!.y);expect(err!.y+err!.height).toBeLessThanOrEqual(stage!.y+stage!.height);
  await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
  await page.getByRole('button',{name:'播放信息',exact:true}).click();
  await expect(page.getByRole('region',{name:'视频与播放信息'})).toContainText('LongDiagnostic');
  expect(await page.evaluate(()=>document.documentElement.scrollWidth)).toBeLessThanOrEqual(width);
  await page.screenshot({path:`../dist/bug-20261027/player-${width}-${theme}.png`});
 });
}
