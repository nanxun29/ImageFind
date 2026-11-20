import { mockCompletedSearch } from "./fixtures/search-tasks";
import {expect,test,type Page} from '@playwright/test';

async function openPlayerSetting(page:Page,name:string){
  const button=page.getByRole('button',{name,exact:true});
  if(!await button.isVisible())await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
  await page.getByRole('button',{name,exact:true}).click();
}
import {mkdir} from 'node:fs/promises';

const videos=Array.from({length:80},(_,i)=>({id:`v${i}`,source_id:'s',source_name:'云盘',source_kind:'webdav',source_mode:'direct',title:`测试视频 ${i}`,display_name:`v${i}.mp4`,duration_ms:120000,progress_ms:0,completed:false,available:true,width:1920,height:1080,size_bytes:1000,actors:[],tags:[],tag_items:[],collection_id:'c',playback_url:`/api/v1/videos/v${i}/stream`,download_url:`/api/v1/videos/v${i}/download`}));
const collection={id:'c',name:'测试合集',video_count:3,duration_ms:360000,description:'按合集顺序播放'};
async function fixtures(page:Page,autoplay=false){
  await page.addInitScript(()=>{
    const states=new WeakMap<HTMLMediaElement,{paused:boolean,time:number,src:string}>();
    const state=(v:HTMLMediaElement)=>{if(!states.has(v))states.set(v,{paused:true,time:0,src:''});return states.get(v)!};
    Object.defineProperties(HTMLMediaElement.prototype,{
      src:{configurable:true,get(){return state(this).src},set(value:string){state(this).src=new URL(value,location.href).toString()}},
      paused:{configurable:true,get(){return state(this).paused}},
      duration:{configurable:true,get(){return 120}},
      currentTime:{configurable:true,get(){return state(this).time},set(value:number){state(this).time=value}},
    });
    HTMLMediaElement.prototype.load=function(){state(this).time=0;queueMicrotask(()=>{this.dispatchEvent(new Event('loadedmetadata'));this.dispatchEvent(new Event('canplay'))})};
    HTMLMediaElement.prototype.play=function(){state(this).paused=false;this.dispatchEvent(new Event('play'));this.dispatchEvent(new Event('playing'));return Promise.resolve()};
    HTMLMediaElement.prototype.pause=function(){state(this).paused=true;this.dispatchEvent(new Event('pause'))};
  });
  const writes:{path:string;body:unknown}[]=[];
  await page.route('**/api/v1/**',route=>{
    const url=new URL(route.request().url()),p=url.pathname.replace('/api/v1','');let data:unknown=[];
    if(route.request().method()==='POST')writes.push({path:p,body:route.request().postDataJSON()});
    if(p==='/status')data={configured:true,access_mode:'direct'};
    else if(p==='/auth/me')data={csrf:'test'};
    else if(p==='/home')data={video_count:80,recent:{id:'recent',title:'最近添加',total:80,items:videos.slice(0,10)},collections:{total:1,items:[collection]},categories:[],people:[],unorganized:null};
    else if(p==='/videos'){const offset=Number(url.searchParams.get('offset')||0),limit=Number(url.searchParams.get('limit')||24);data=videos.slice(offset,offset+limit)}
    else if(p==='/profile')data={nickname:'验收',avatar:{text:'N',color:'#2463eb'}};
    else if(p==='/preferences')data={theme:'system',autoplay,mask_covers:false,home_video_columns:2,upload_paths:{}};
    else if(p==='/activity')data={items:[],unread:0};
    else if(p==='/collections')data=[collection];
    else if(p==='/collections/c')data={...collection,videos:videos.slice(0,3)};
    else if(p==='/tag-groups')data=[{id:'g',name:'类型',selection_mode:'single',tags:[{id:'t1',name:'旅行'},{id:'t2',name:'生活'}]}];
    else if(/\/direct-access$/.test(p))data={url:'https://media.example.test/clip.mp4',encoding:'identity',headers:{}};
    else if(/\/cover\/pending$/.test(p))data={};
    else if(/\/cover\/candidates$/.test(p))data={items:[{frame_id:'f1',timestamp_ms:1000,thumbnail_url:'/candidate.svg',person_count:1},{frame_id:'f2',timestamp_ms:2000,thumbnail_url:'/candidate.svg',person_count:2}],next_after_ms:null};
    else if(/^\/videos\/v\d+$/.test(p))data=videos[Number(p.split('/').at(-1)!.slice(1))];
    return route.fulfill({json:data});
  });
  await page.route('**/candidate.svg',route=>route.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="160" height="90"><rect width="160" height="90" fill="#657184"/></svg>'}));
  return writes;
}

test('home layout lives in the shared filter sheet and retained pages do not open together',async({page})=>{
  await page.setViewportSize({width:390,height:900});await fixtures(page);await page.goto('/');
  await expect(page.locator('.mobile-home-layout')).toHaveCount(0);
  await page.getByRole('banner').getByRole('button',{name:'筛选与管理',exact:true}).click();
  await expect(page.getByRole('dialog',{name:'筛选与管理'})).toHaveCount(1);
  await page.getByRole('button',{name:'单列',exact:true}).click();
  await page.getByRole('button',{name:'关闭',exact:true}).click();
  await page.getByRole('button',{name:'打开我的菜单',exact:true}).click();
  await page.getByRole('button',{name:'资料库',exact:true}).click();
  await page.getByRole('banner').getByRole('button',{name:'筛选与管理',exact:true}).click();
  await expect(page.getByRole('dialog',{name:'筛选与管理'})).toHaveCount(1);
  await expect(page.getByRole('group',{name:'资料库视图'})).toBeVisible();
  await page.getByRole('button',{name:'关闭',exact:true}).click();
  await page.getByRole('button',{name:'首页',exact:true}).click();
  await expect(page.locator('.mobile-home-grid:visible')).toHaveCSS('grid-template-columns',/^[\d.]+px$/);
  await page.getByRole('banner').getByRole('button',{name:'筛选与管理',exact:true}).click();
  await expect(page.getByRole('dialog',{name:'筛选与管理'})).toHaveCount(1);
  await expect(page.getByRole('group',{name:'首页视频布局'})).toBeVisible();
});

for(const width of [320,390,768,1440])test(`player fixes: menus, source switch and picture fit at ${width}px`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);await page.goto('/');
  await page.locator('.video-card:visible').first().click();
  const media=page.locator('video');await expect(media).toHaveJSProperty('paused',false);
  await media.evaluate(v=>v.pause());
  await expect(page.getByRole('button',{name:'上一集',exact:true})).toHaveCount(0);
  await page.getByRole('button',{name:'播放速度',exact:true}).click();
  const menu=page.locator('.player-options');await expect(menu).toBeVisible();
  const bounds=await menu.boundingBox(),stage=await page.locator('.custom-player').boundingBox();
  expect(bounds!.y).toBeGreaterThanOrEqual(stage!.y);expect(bounds!.x).toBeGreaterThanOrEqual(0);expect(bounds!.x+bounds!.width).toBeLessThanOrEqual(width);
  await page.getByRole('menuitemradio',{name:'1.5×',exact:true}).click();
  await media.evaluate(v=>{v.currentTime=37;v.pause()});
  await openPlayerSetting(page,'播放线路');await page.getByRole('menuitemradio',{name:'服务端中转',exact:true}).click();
  await expect(media).toHaveJSProperty('paused',true);await expect(media).toHaveJSProperty('currentTime',37);await expect(media).toHaveJSProperty('playbackRate',1.5);
  expect(await media.evaluate(v=>v.src)).toContain('mode=proxy');
  await openPlayerSetting(page,'画面设置');await page.getByRole('menuitemradio',{name:'拉伸',exact:true}).click();await expect(media).toHaveCSS('object-fit','fill');
  await page.getByRole('menuitemradio',{name:'铺满',exact:true}).click();await expect(media).toHaveCSS('object-fit','cover');
  await page.getByRole('menuitemradio',{name:'自定义',exact:true}).click();await page.getByRole('slider',{name:'缩放',exact:true}).fill('1.5');await expect(page.locator('.player-picture-plane')).not.toHaveCSS('transform','none');
  await mkdir('../dist/media-player-fixes',{recursive:true});await page.screenshot({path:`../dist/media-player-fixes/player-${width}.png`});
});

for(const width of [390,1440])test(`player fixes: return preserves long feed and keeps loading at ${width}px`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);await page.goto('/');
  if(width<720){await page.getByRole('banner').getByRole('button',{name:'筛选与管理',exact:true}).click();await page.getByRole('button',{name:'单列',exact:true}).click();await page.getByRole('button',{name:'关闭',exact:true}).click();await expect(page.locator('.mobile-home-grid')).toHaveCSS('grid-template-columns',/^[\d.]+px$/)}
  else await page.locator('.sidebar .nav-item-3').click();
  const cards=width<720?page.locator('.mobile-home-grid .video-card'):page.locator('.browser-card');
  if(width>=720)await page.locator('.media-browser .auto-load-more').scrollIntoViewIfNeeded();
  else {await page.locator('.content').evaluate(el=>{el.scrollTop=el.scrollHeight});await expect.poll(()=>cards.count()).toBeGreaterThan(24)}
  await expect.poll(()=>cards.count()).toBeGreaterThan(24);
  const count=await cards.count();
  const target=cards.nth(25);await target.scrollIntoViewIfNeeded();
  const before=await page.evaluate(()=>innerWidth<720?document.querySelector('.content')!.scrollTop:scrollY);expect(before).toBeGreaterThan(500);
  if(width<720)await target.click();else await target.locator('.browser-cover').click();
  await page.locator('.player-back').click();
  await expect.poll(()=>page.evaluate(()=>innerWidth<720?document.querySelector('.content')!.scrollTop:scrollY)).toBeCloseTo(before,0);
  expect(await cards.count()).toBe(count);
  if(width<720){await page.locator('.content').evaluate(el=>{el.scrollTop=el.scrollHeight});await expect.poll(()=>cards.count()).toBeGreaterThan(count)}
  else {await page.locator('.media-browser .auto-load-more').scrollIntoViewIfNeeded();await expect.poll(()=>cards.count()).toBeGreaterThan(count)}
});

test('player fixes: collection episodes replace player entry and disable endpoints',async({page})=>{
  await fixtures(page,true);await page.goto('/');await page.locator('.sidebar .nav-item-4').click();
  await page.locator('.collection-grid .collection').first().click();
  await page.locator('.collection-preview-page .video-card').first().click();
  await expect(page.getByRole('button',{name:'上一集',exact:true})).toHaveCount(0);
  await page.getByRole('button',{name:'下一集',exact:true}).click();await expect(page.locator('.player-title h1')).toHaveText('测试视频 1');
  await page.getByRole('button',{name:'下一集',exact:true}).click();await expect(page.locator('.player-title h1')).toHaveText('测试视频 2');
  await expect(page.getByRole('button',{name:'下一集',exact:true})).toBeDisabled();
  await page.locator('video').evaluate(v=>v.dispatchEvent(new Event('ended')));await expect(page.locator('.player-title h1')).toHaveText('测试视频 2');
  await page.locator('.player-back').click();await expect(page.locator('.collection-preview-page .video-card').first()).toBeVisible();
});

test('player fixes: organize menu respects single-choice groups and cover frames stay 16:9',async({page})=>{
  await page.setViewportSize({width:390,height:844});const writes=await fixtures(page);await page.goto('/');
  const card=page.locator('.video-card:visible').first();
  await card.scrollIntoViewIfNeeded();
  await card.dispatchEvent('pointerdown',{pointerId:1,pointerType:'touch',clientX:100,clientY:150});
  await expect(page.getByRole('dialog')).toBeVisible();
  await card.dispatchEvent('pointerup',{pointerId:1,pointerType:'touch',clientX:100,clientY:150});
  await page.getByRole('button',{name:'加入分类',exact:true}).click();
  const dialog=page.getByRole('dialog',{name:'加入分类',exact:true});await dialog.getByLabel('旅行').check();await dialog.getByLabel('生活').check();await expect(dialog.getByLabel('旅行')).not.toBeChecked();
  await dialog.getByRole('button',{name:'加入所选'}).click();expect(writes.find(w=>w.path==='/videos/tags/bulk')?.body).toEqual({video_ids:['v0'],tag_ids:['t2'],action:'add'});
  await page.locator('.video-card:visible').first().click();await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'设置封面',exact:true}).click();
  const cover=page.getByRole('dialog',{name:'设置视频封面'});await expect(cover.locator('.cover-candidates .thumb-media')).toHaveCount(2);
  for(const frame of await cover.locator('.cover-candidates .thumb-media').all()){const box=await frame.boundingBox();expect(box!.width/box!.height).toBeCloseTo(16/9,1)}
  await mkdir('../dist/media-player-fixes',{recursive:true});await page.screenshot({path:'../dist/media-player-fixes/cover-390.png'});
});

test('player fixes: touch hold opens organizing without starting playback',async({page})=>{
  await page.setViewportSize({width:390,height:844});await fixtures(page);await page.goto('/');
  const card=page.locator('.video-card:visible').first();
  await card.scrollIntoViewIfNeeded();
  await card.dispatchEvent('pointerdown',{pointerType:'touch',pointerId:1,clientX:40,clientY:150});
  await expect(page.getByRole('dialog')).toBeVisible();
  await card.dispatchEvent('pointerup',{pointerType:'touch',pointerId:1,clientX:40,clientY:150});await card.dispatchEvent('click');
  await expect(page.locator('video')).toHaveCount(0);await expect(page.getByRole('button',{name:'加入合集',exact:true})).toBeVisible();
});

test('player fixes: direct errors fall back without overwriting preference',async({page})=>{
  await fixtures(page);await page.goto('/');await page.locator('.video-card:visible').first().click();
  const media=page.locator('video');await expect.poll(()=>media.evaluate(v=>v.src)).toContain('media.example.test');
  await media.evaluate(v=>{v.currentTime=28;v.dispatchEvent(new Event('error'))});
  await expect.poll(()=>media.evaluate(v=>v.src)).toContain('mode=proxy');await expect(media).toHaveJSProperty('currentTime',28);
  await expect(page.getByRole('status').filter({hasText:'直连播放失败'})).toHaveCount(0);
  expect(await page.evaluate(()=>localStorage.getItem('imagefind:playback-route'))).not.toBe('proxy');
  await page.locator('.custom-player').dispatchEvent('pointermove',{pointerType:'mouse'});
  await openPlayerSetting(page,'播放线路');await page.getByRole('menuitemradio',{name:'直连',exact:true}).click();
  await expect.poll(()=>media.evaluate(v=>v.src)).toContain('media.example.test');
});

test('player fixes: fullscreen landscape menus support keyboard close',async({page})=>{
  await page.setViewportSize({width:844,height:390});await fixtures(page);await page.goto('/');await page.locator('.video-card:visible').first().click();
  await page.keyboard.press('f');await expect.poll(()=>page.evaluate(()=>!!document.fullscreenElement)).toBe(true);
  const speed=page.getByRole('button',{name:'播放速度',exact:true});await speed.click();
  await expect(page.getByRole('menuitemradio',{name:'1×',exact:true})).toBeFocused();
  await page.keyboard.press('ArrowDown');await expect(page.getByRole('menuitemradio',{name:'1.25×',exact:true})).toBeFocused();
  await page.keyboard.press('Escape');await expect(page.locator('.player-options')).toHaveCount(0);await expect(speed).toBeFocused();
});

test('player fixes: a late direct response cannot replace a newer proxy selection',async({page})=>{
  await fixtures(page);
  let release!:()=>void,requests=0;
  const gate=new Promise<void>(resolve=>{release=resolve});
  await page.route('**/api/v1/videos/*/direct-access',async route=>{requests++;await gate;await route.fulfill({json:{url:'https://media.example.test/stale.mp4',encoding:'identity',headers:{}}}).catch(()=>{})});
  try {
    await page.goto('/');await page.locator('.video-card:visible').first().click();await expect.poll(()=>requests).toBeGreaterThan(0);
    await openPlayerSetting(page,'播放线路');await page.getByRole('menuitemradio',{name:'服务端中转',exact:true}).click();
    await expect.poll(()=>page.locator('video').evaluate(v=>v.src)).toContain('mode=proxy');
    release();await page.waitForTimeout(100);
    expect(await page.locator('video').evaluate(v=>v.src)).toContain('mode=proxy');
    expect(await page.evaluate(()=>localStorage.getItem('imagefind:playback-route'))).toBe('proxy');
  } finally {release()}
});

for (const width of [320,390,768,1440]) test(`search keeps results and retries submitted conditions at ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);
  const requests:Record<string,unknown>[]=[];let failed=false;
  await mockCompletedSearch(page,route=>{
    const body=route.request().postDataJSON();requests.push(body);
    if(body.text==='second'&&!failed){failed=true;return route.fulfill({status:503,json:{detail:'temporary offline'}})}
    return route.fulfill({json:{items:[{frame_id:'f',video_id:'v0',display_name:'测试视频 0',timestamp_ms:1000,segment_start_ms:1000,segment_end_ms:2000,match_sources:['subtitle'],score:.9,match_details:[]}],next_cursor:null,total_candidates:1}});
  });
  await page.goto('/');
  if(width<=720) await page.getByRole('button',{name:'搜索',exact:true}).click();
  else await page.locator('.nav-item-2').click();
  const input=width<=720?page.getByRole('textbox',{name:'搜索影片、人物、文字或字幕'}):page.getByRole('textbox',{name:'描述你想找的画面'});
  await input.fill('first');await input.press('Enter');
  const results=page.locator(width<=720?'.mobile-result-row':'.search-result');
  await expect(results).toHaveCount(1);
  await input.fill('second');await input.press('Enter');
  await expect(page.getByRole('alert')).toContainText('搜索失败');
  await expect(results).toHaveCount(1);
  await expect(page.getByText('当前显示：first',{exact:true})).toBeVisible();
  await input.fill('draft');
  await page.getByRole('button',{name:'重试',exact:true}).click();
  await expect(page.getByRole('alert')).toHaveCount(0);
  expect(requests.map(r=>r.text)).toEqual(['first','second','second']);
  await expect(results).toHaveCount(1);
  for(const colorScheme of ['light','dark'] as const){
    await page.emulateMedia({colorScheme,reducedMotion:'reduce'});
    await expect(page.locator('html')).toHaveAttribute('data-theme',colorScheme);
    await expect(page.locator('.recognition-filter button').first()).toHaveCSS('background-color',colorScheme==='dark'?'rgb(36, 54, 83)':'rgb(234, 240, 254)');
    expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
    await page.screenshot({animations:"disabled",path:`../dist/ux-refinement/search-${width}-${colorScheme}.png`});
  }
});

 test('image search retry reuses uploaded image and keeps empty-result feedback',async({page})=>{
  await page.setViewportSize({width:1440,height:900});await fixtures(page);
  let uploads=0;const requests:Record<string,unknown>[]=[];
  await page.route('**/api/v1/query-images',route=>{uploads++;return route.fulfill({json:{id:'query-image'}})});
  await mockCompletedSearch(page,route=>{
    requests.push(route.request().postDataJSON());
    return requests.length===1?route.fulfill({status:503,json:{detail:'offline'}}):route.fulfill({json:{items:[],next_cursor:null,total_candidates:0}});
  });
  await page.goto('/');
  await page.locator('.global-search input[type=file]').setInputFiles({name:'image.png',mimeType:'image/png',buffer:Buffer.from('image')});
  await expect(page.getByRole('alert')).toContainText('搜索失败');
  await page.getByRole('button',{name:'重试',exact:true}).click();
  await expect(page.getByRole('heading',{name:'没有找到相关片段'})).toBeVisible();
  expect(uploads).toBe(1);expect(requests.map(r=>r.image_id)).toEqual(['query-image','query-image']);
  await expect(page.getByText('已显示全部',{exact:true})).toHaveCount(0);
 });

for(const width of [320,360,390,430,844])test(`compact footer touch targets and settings at ${width}px`,async({browser})=>{
  const context=await browser.newContext({viewport:{width,height:width===844?390:900},hasTouch:true,isMobile:true});
  const page=await context.newPage();await fixtures(page);await page.goto('/');
  await page.locator('.video-card:visible').first().click();
  await page.locator('video').evaluate(v=>v.pause());
  const row=page.locator('.player-control-row');
  await row.getByRole('button',{name:'播放',exact:true}).tap();
  await expect(page.locator('video')).toHaveJSProperty('paused',false);
  await row.getByRole('button',{name:'暂停',exact:true}).tap();
  await expect(page.locator('video')).toHaveJSProperty('paused',true);
  await expect(row.getByRole('button')).toHaveCount(5);
  const rects=await row.locator('button:visible,.player-time').evaluateAll(items=>items.map(item=>{const r=item.getBoundingClientRect();return {x:r.x,y:r.y,width:r.width,height:r.height,button:item.tagName==='BUTTON'}}));
  for(const r of rects){expect(r.x).toBeGreaterThanOrEqual(0);expect(r.x+r.width).toBeLessThanOrEqual(width);if(r.button){expect(r.width).toBeGreaterThanOrEqual(44);expect(r.height).toBeGreaterThanOrEqual(44)}}
  const sorted=rects.sort((a,b)=>a.x-b.x);for(let i=1;i<sorted.length;i++)expect(sorted[i].x).toBeGreaterThanOrEqual(sorted[i-1].x+sorted[i-1].width-1);
  await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
  const panel=page.getByRole('dialog',{name:'更多播放设置',exact:true});await expect(panel).toBeVisible();
  for(const name of ['画质','播放线路','画面设置','视频时间点'])await expect(panel.getByRole('button',{name,exact:true})).toBeVisible();
  await panel.getByRole('button',{name:'播放线路',exact:true}).click();
  await expect(page.getByRole('menuitemradio',{name:'直连',exact:true})).toBeVisible();
  await page.getByRole('button',{name:'全部播放设置',exact:true}).click();
  await page.keyboard.press('Escape');
  await expect(page.getByRole('button',{name:'更多播放设置',exact:true})).toBeFocused();
  await mkdir('../dist/mobile-player-controls',{recursive:true});
  await page.screenshot({path:`../dist/mobile-player-controls/footer-${width}.png`});
  if(width===844){
    await page.getByRole('button',{name:'全屏',exact:true}).click();
    await expect.poll(()=>page.evaluate(()=>!!document.fullscreenElement)).toBe(true);
    await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
    const box=await page.getByRole('dialog',{name:'更多播放设置',exact:true}).boundingBox();
    expect(box!.y).toBeGreaterThanOrEqual(0);expect(box!.y+box!.height).toBeLessThanOrEqual(390);
    expect(await page.getByRole('dialog',{name:'更多播放设置',exact:true}).evaluate(el=>document.fullscreenElement!.contains(el))).toBe(true);
    await page.getByRole('button',{name:'关闭播放设置',exact:true}).click();
    await page.evaluate(()=>document.exitFullscreen());
  }
  await context.close();
});
