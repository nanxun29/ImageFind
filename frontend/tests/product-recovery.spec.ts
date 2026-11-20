import { mockCompletedSearch } from "./fixtures/search-tasks";
import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';

test("automation token creation requires explicit permissions", async ({page}) => {
  await page.setViewportSize({width: 1440, height: 900});
  await fixtures(page);
  await page.route("**/api/v1/tokens/automation-scopes", route => route.fulfill({json: {
    "search:run": ["POST /v1/search-tasks"], "trash:purge": ["DELETE /v1/trash/{trash_id}"],
  }}));
  await page.route("**/api/v1/tokens", route => {
    if (route.request().method() === "POST") {
      expect(route.request().postDataJSON()).toMatchObject({scopes: ["search:run"]});
      return route.fulfill({status: 201, json: {token: "if_test_token"}});
    }
    return route.fulfill({json: []});
  });
  await page.goto("/#/settings/network");
  await page.getByRole("button", {name: "管理 Token"}).click();
  const create = page.getByRole("button", {name: "创建自动化 Token"});
  await expect(create).toBeDisabled();
  await expect(page.getByRole("checkbox", {name: "永久清理回收站"})).not.toBeChecked();
  await page.getByRole("checkbox", {name: "提交和读取搜索"}).check();
  await create.click();
  await expect(page.getByText("if_test_token", {exact: true})).toBeVisible();
});

for(const width of [390,1440]){
  test(`organize distinguishes load and save recovery ${width}`,async({page})=>{
    await page.setViewportSize({width,height:900});await fixtures(page);
    let reads=0,writes=0;
    await page.route('**/api/v1/collections',route=>++reads===1?route.fulfill({status:503,json:{detail:'读取中断'}}):route.fulfill({json:[{id:'c',name:'测试合集'}]}));
    await page.route('**/api/v1/collections/c/videos',route=>++writes===1?route.fulfill({status:503,json:{detail:'保存中断'}}):route.fulfill({json:{}}));
    await page.goto('/tests/fixtures/organize.html');
    await expect(page.getByRole('alert')).toContainText('读取失败');
    await expect(page.getByRole('button',{name:'加入所选'})).toBeDisabled();
    await page.getByRole('button',{name:'重新加载'}).click();
    await page.getByRole('radio').check();
    await page.getByRole('button',{name:'加入所选'}).click();
    await expect(page.getByRole('alert')).toContainText('保存失败');
    await expect(page.getByRole('radio')).toBeChecked();
    await expect(page.getByRole('button',{name:'重新加载'})).toHaveCount(0);
    await page.screenshot({path:`../dist/ux-refinement/organize-recovery-${width}.png`});
    await page.getByRole('button',{name:'重试保存'}).click();
    await expect(page.getByText('整理完成')).toBeVisible();
    expect(reads).toBe(2);expect(writes).toBe(2);
  });

  test(`search append failure preserves results and retries once ${width}`,async({page})=>{
    await page.setViewportSize({width,height:900});await fixtures(page);
    const cursors:unknown[]=[];
    await mockCompletedSearch(page,route=>{
      const body=route.request().postDataJSON();cursors.push(body.cursor??null);
      if(cursors.length===2)return route.fulfill({status:503,json:{detail:'追加中断'}});
      return route.fulfill({json:{items:[{frame_id:body.cursor?'f2':'f1',video_id:'v0',display_name:'测试视频 0',timestamp_ms:1000,segment_start_ms:1000,segment_end_ms:2000,match_sources:['subtitle'],score:.9,match_details:[]}],next_cursor:body.cursor?null:'next',total_candidates:2}});
    });
    await page.goto('/');
    if(width<=720)await page.getByRole('button',{name:'搜索',exact:true}).click();else await page.locator('.nav-item-2').click();
    const input=page.getByRole('textbox',{name:width<=720?'搜索影片、人物、文字或字幕':'描述你想找的画面'});
    await input.fill('测试');await input.press('Enter');
    await expect(page.getByRole('alert')).toContainText('更多结果加载失败');
    await expect(page.getByRole('button',{name:'重试',exact:true})).toHaveCount(1);
    const results=page.locator(width<=720?'.mobile-result-row':'.search-result');
    await expect(results).toHaveCount(1);
    await page.getByRole('button',{name:'重试',exact:true}).click();
    await expect(results).toHaveCount(2);await expect(page.getByRole('alert')).toHaveCount(0);
    expect(cursors).toEqual([null,'next','next']);
  });
}

test('source scan reports failure, blocks duplicate submission and recovers',async({page})=>{
  await page.setViewportSize({width:1440,height:900});await fixtures(page);
  await page.route('**/api/v1/sources',route=>route.fulfill({json:[{id:'s',name:'测试来源',kind:'local',status:'idle',config:{path:'/media'}}]}));
  let requests=0;let release=()=>{};
  const pending=new Promise<void>(resolve=>{release=resolve});
  await page.route('**/api/v1/sources/s/scan',async route=>{
    requests++;
    if(requests===1){await pending;return route.fulfill({status:503,json:{detail:'暂时不可用'}})}
    return route.fulfill({status:202,json:{job_id:'job'}});
  });
  try{
    await page.goto('/');await page.locator('.sidebar').getByRole('button',{name:'资料库',exact:true}).click();
    await page.getByRole('button',{name:'媒体来源',exact:true}).click();
    await page.getByRole('button',{name:'管理文件与目录'}).click();
    await page.getByRole('button',{name:'扫描 测试来源',exact:true}).click();
    await expect(page.getByRole('button',{name:'正在提交扫描 测试来源'})).toBeDisabled();
    expect(requests).toBe(1);release();
    await expect(page.locator('.source-card [role=alert]')).toContainText('扫描提交失败');
    await page.getByRole('button',{name:'重试扫描 测试来源'}).click();
    await expect(page.locator('.source-card [role=status]')).toContainText('扫描任务已创建');
    expect(requests).toBe(2);
    await expect(page.locator('.source-card')).toBeInViewport();
    await page.screenshot({path:'../dist/ux-refinement/source-management-fixed.png'});
  }finally{release()}
});

for(const width of [390,1440])test(`empty collection organizer creates without losing context ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);
  let created=0,saved=0;
  await page.route('**/api/v1/collections',route=>{
    if(route.request().method()==='POST'){created++;expect(route.request().postDataJSON()).toEqual({name:'稍后整理',video_ids:[]});return route.fulfill({json:{id:'new',name:'稍后整理'}})}
    return route.fulfill({json:[]});
  });
  await page.route('**/api/v1/collections/new/videos',route=>++saved===1?route.fulfill({status:503,json:{detail:'暂时离线'}}):route.fulfill({json:{}}));
  await page.goto('/tests/fixtures/organize.html');
  await page.getByRole('button',{name:'创建合集',exact:true}).click();
  await page.getByRole('textbox',{name:'合集名称'}).fill('稍后整理');
  await page.getByRole('button',{name:'创建并选中'}).click();
  await expect(page.getByRole('radio',{name:'稍后整理'})).toBeChecked();
  await page.getByRole('button',{name:'加入所选'}).click();
  await expect(page.getByRole('alert')).toContainText('保存失败');
  await page.getByRole('button',{name:'重试保存'}).click();
  await expect(page.getByText('整理完成')).toBeVisible();
  expect(created).toBe(1);expect(saved).toBe(2);
});

test('library cursor request preserves retry cursor',async({page})=>{
  await page.setViewportSize({width:1440,height:900});await fixtures(page);
  const cursors:(string|null)[]=[];
  await page.route('**/api/v1/videos/page?*',route=>{
    const cursor=new URL(route.request().url()).searchParams.get('cursor');cursors.push(cursor);
    if(cursors.length===2)return route.fulfill({status:503,json:{detail:'暂时离线'}});
    return route.fulfill({json:{items:[{id:cursor?'next':'first',display_name:'游标视频',tag_items:[],actors:[],tags:[],source_name:'测试'}],next_cursor:cursor?null:'opaque-cursor'}});
  });
  await page.goto('/');await page.locator('.sidebar .nav-item-3').click();
  await page.locator('.media-browser .auto-load-more').scrollIntoViewIfNeeded();
  await page.getByRole('button',{name:'重试',exact:true}).click();
  await expect(page.locator('.browser-card')).toHaveCount(2);
  expect(cursors).toEqual([null,'opaque-cursor','opaque-cursor']);
});

test('media readiness separates playback from pending AI capabilities',async({page})=>{
  await fixtures(page);
  await page.route('**/api/v1/videos/v0',route=>route.fulfill({json:{id:'v0',available:true,playback_url:'/video',index_state:{visual:'pending',ocr:'ready',faces:'unavailable'}}}));
  await page.goto('/tests/fixtures/organize.html?readiness');
  const rows=page.locator('.media-readiness dl>div');
  await expect(rows.filter({hasText:'AI 画面检索'})).toContainText('待处理');
  await expect(rows.filter({hasText:'画面文字检索'})).toContainText('已就绪');
  await expect(rows.filter({hasText:'人物检索'})).toContainText('当前不可用');
  await page.getByRole('button',{name:'打开视频'}).click();
  await expect(page.getByText('已打开视频')).toBeVisible();
});

for(const width of [721,1440])test(`desktop touch controls retain 44px targets ${width}`,async({browser})=>{
  const context=await browser.newContext({viewport:{width,height:900},hasTouch:true});
  try{
    const page=await context.newPage();await fixtures(page);await page.goto('/');
    const targets=[page.getByRole('button',{name:'通知与活动',exact:true}),page.getByRole('button',{name:'账户菜单',exact:true}),page.getByRole('button',{name:/^外观与隐私/}),page.locator('.home-rail-paging button').first()];
    for(const target of targets){const box=await target.boundingBox();expect(box).not.toBeNull();expect(box!.width).toBeGreaterThanOrEqual(44);expect(box!.height).toBeGreaterThanOrEqual(44)}
    expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
  }finally{await context.close()}
});
