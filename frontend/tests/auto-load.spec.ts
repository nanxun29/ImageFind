import {test,expect} from '@playwright/test';
test.beforeEach(async({page})=>{await page.route('**/api/v1/videos/page?*',route=>route.fulfill({status:404,json:{detail:'old server'}}))});

function rows(start:number,count:number){return Array.from({length:count},(_,index)=>({id:`video-${start+index}`,
  title:`Video ${start+index}`,display_name:`Video ${start+index}`,tag_items:[],thumbnail_url:null,
  tags:[],actors:[],source_name:'Test',duration_ms:60000}));}

test('mobile browser automatically continues, pauses on failure, retries and stops at the end',async({page})=>{
  await page.setViewportSize({width:390,height:844});
  const offsets:number[]=[];
  let failed=false;
  await page.route('**/api/v1/videos?*',async route=>{
    const offset=Number(new URL(route.request().url()).searchParams.get('offset'));
    offsets.push(offset);
    if(offset===24&&!failed){failed=true;await route.fulfill({status:503,contentType:'application/json',body:JSON.stringify({detail:'offline'})});return;}
    await route.fulfill({contentType:'application/json',body:JSON.stringify(offset===0?rows(0,24):rows(24,5))});
  });
  await page.goto('/tests/fixtures/auto-load.html');
  await expect(page.locator('.browser-card')).toHaveCount(24);
  await expect(page.getByRole('button',{name:'加载更多',exact:true})).toHaveCount(0);
  await page.locator('.auto-load-more').scrollIntoViewIfNeeded();
  await expect(page.locator('.auto-load-more button')).toHaveText('重试');
  await page.waitForTimeout(300);
  expect(offsets).toEqual([0,24]);
  await page.locator('.auto-load-more button').click();
  await expect(page.locator('.browser-card')).toHaveCount(29);
  await expect(page.locator('.auto-load-more')).toHaveText('已显示全部');
  expect(offsets).toEqual([0,24,24]);
  await page.screenshot({path:'../dist/mobile-auto-load.png',fullPage:false});
});

test('desktop uses automatic continuation',async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await page.route('**/api/v1/videos?*',route=>route.fulfill({contentType:'application/json',body:JSON.stringify(rows(0,24))}));
  await page.goto('/tests/fixtures/auto-load.html');
  await expect(page.getByRole('button',{name:'加载更多',exact:true})).toHaveCount(0);
  await expect(page.locator('.auto-load-more')).toHaveCount(1);
});

for(const width of [320,768,1440]) test(`browser retry keeps loaded pages at ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});
  const offsets:number[]=[];let failed=false;
  await page.route('**/api/v1/videos?*',route=>{
    const offset=Number(new URL(route.request().url()).searchParams.get('offset'));offsets.push(offset);
    if(offset===24&&!failed){failed=true;return route.fulfill({status:503,json:{detail:'offline'}})}
    return route.fulfill({json:offset===0?rows(0,24):rows(24,3)});
  });
  await page.goto('/tests/fixtures/auto-load.html');
  await expect(page.locator('.browser-card')).toHaveCount(24);
  await page.locator('.auto-load-more').scrollIntoViewIfNeeded();
  await expect(page.getByRole('alert')).toContainText('加载下一页失败');
  await expect(page.getByRole('button',{name:'重试',exact:true})).toHaveCount(1);
  await page.getByRole('button',{name:'重试',exact:true}).click();
  await expect(page.locator('.browser-card')).toHaveCount(27);
  expect(offsets).toEqual([0,24,24]);
});

test('empty browser has an action without an end-of-list notice',async({page})=>{
 await page.setViewportSize({width:390,height:844});
 await page.route('**/api/v1/videos?*',route=>route.fulfill({json:[]}));
 await page.goto('/tests/fixtures/auto-load.html');
 await expect(page.getByRole('button',{name:'上传视频',exact:true})).toBeVisible();
 await expect(page.getByText('已显示全部',{exact:true})).toHaveCount(0);
});
