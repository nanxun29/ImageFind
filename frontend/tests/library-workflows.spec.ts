import {expect,test,type Page} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

async function navigate(page:Page,name:string){
  if(await page.locator('.mobile-top').isVisible()){
    await page.getByRole('button',{name:'打开我的菜单'}).click();
    await page.getByRole('dialog').getByRole('button',{name,exact:true}).click();
  }else await page.locator('.sidebar').getByRole('button',{name:new RegExp(`^${name}(?:，|$)`)}).click();
}
for(const width of [320,360,390,430]) test(`mobile header keeps touch targets separate at ${width}`,async({page})=>{
  await page.setViewportSize({width,height:844});await fixtures(page);await page.goto('/');
  await expect(page.locator('.video-card:visible').first()).toBeVisible();
  async function verify(){
    await expect(page.locator('.mobile-top button:visible').first()).toBeVisible();
    // Read one rendered frame; navigation can replace indexed button locators.
    const boxes=await page.locator('.mobile-top button:visible').evaluateAll(items=>items.map(item=>{const box=item.getBoundingClientRect();return {x:box.x,y:box.y,width:box.width,height:box.height}}));
    expect(boxes.length).toBeGreaterThan(0);
    for(const box of boxes){expect(box.x).toBeGreaterThanOrEqual(-1);expect(box.x+box.width).toBeLessThanOrEqual(width+1);expect(box.height).toBeGreaterThanOrEqual(44)}
    for(let a=0;a<boxes.length;a++)for(let b=a+1;b<boxes.length;b++){
      const x=Math.min(boxes[a].x+boxes[a].width,boxes[b].x+boxes[b].width)-Math.max(boxes[a].x,boxes[b].x);
      const y=Math.min(boxes[a].y+boxes[a].height,boxes[b].y+boxes[b].height)-Math.max(boxes[a].y,boxes[b].y);
      expect(x>1&&y>1,`buttons ${a} and ${b} overlap`).toBeFalsy();
    }
  }
  await verify();await navigate(page,'资料库');await verify();await navigate(page,'合集');await verify();
  await page.getByRole('banner').getByRole('button',{name:'搜索',exact:true}).click();
  await expect(page.locator('.mobile-top-search input:not([type=file])')).toBeVisible();await verify();
  const field=await page.locator('.mobile-top-search input:not([type=file])').boundingBox();expect(field!.width).toBeGreaterThan(30);
  await mkdir('../dist/library-workflows',{recursive:true});await page.screenshot({path:`../dist/library-workflows/header-${width}.png`});
});
for(const width of [390,1440])test(`player information reports the current route at ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});
  await page.addInitScript(()=>{
    Object.defineProperty(navigator,'clipboard',{value:undefined,configurable:true});
    document.execCommand=(command:string)=>{
      const area=document.querySelector('.playback-information textarea') as HTMLTextAreaElement|null;
      if(command!=='copy'||!area)return false;
      document.documentElement.dataset.copiedAddress=area.value;return true;
    };
  });
  await fixtures(page);await page.goto('/');
  await page.locator('.video-card:visible').first().click();
  await page.getByRole('button',{name:'更多播放设置',exact:true}).click();await page.getByRole('button',{name:'播放信息',exact:true}).click();
  const info=page.getByRole('region',{name:'视频与播放信息'});
  await expect(info).toBeVisible();await expect(info).toContainText('1920 × 1080');await expect(info).toContainText('https://media.example.test/clip.mp4');
  await info.getByRole('button',{name:/复制.*地址/}).first().click();
  await expect(info.getByRole('status')).toHaveText('已复制');
  await expect(page.locator('html')).toHaveAttribute('data-copied-address',/^https?:/);
  const bounds=await info.boundingBox();expect(bounds!.x).toBeGreaterThanOrEqual(0);expect(bounds!.x+bounds!.width).toBeLessThanOrEqual(width);
  await page.keyboard.press('Escape');await expect(info).not.toBeVisible();
});

test('example tag can choose frames and preview without applying tags',async({page})=>{
  await page.setViewportSize({width:1440,height:1000});await fixtures(page);
  const writes:{path:string;body:unknown}[]=[];
  const tag={id:'t',name:'示例分类',ai_enabled:true,ai_method:'examples',ai_description:'',ai_threshold:.28,example_threshold:.75,match_terms:[],video_count:0};
  await page.route('**/api/v1/tag-groups',r=>r.fulfill({json:[{id:'g',name:'类型',selection_mode:'multi',tags:[tag]}]}));
  await page.route('**/api/v1/tags/t',r=>{writes.push({path:'/tags/t',body:r.request().postDataJSON()});return r.fulfill({json:{ok:true}})});
  await page.route('**/api/v1/tags/t/examples',r=>{if(r.request().method()==='PUT')writes.push({path:'/tags/t/examples',body:r.request().postDataJSON()});return r.fulfill({json:r.request().method()==='GET'?[]:{ok:true}})});
  await page.route('**/api/v1/videos/*/reference-frames**',r=>r.fulfill({json:[{id:'frame',video_id:'v0',timestamp_ms:1000,thumbnail_url:'/candidate.svg'}]}));
  await page.route('**/api/v1/tags/t/examples/preview',r=>{writes.push({path:'/preview',body:r.request().postDataJSON()});return r.fulfill({json:{results:[{video_id:'v1',matched:true,similarity:.91,evidence:[{timestamp_ms:1000,thumbnail_url:'/candidate.svg'}]}],examples:[]}})});
  await page.goto('/');await navigate(page,'分类标签');
  await page.locator('.tag-pill').filter({hasText:'示例分类'}).click();
  await page.getByRole('button',{name:'选择示例视频与画面'}).click();
  let picker=page.getByRole('dialog',{name:'选择视频',exact:true});
  await picker.getByRole('checkbox',{name:/测试视频 0$/}).check();await picker.getByRole('button',{name:/使用所选视频/}).click();
  const frames=page.getByRole('dialog',{name:/选择最多 3 张代表画面/});await frames.getByRole('checkbox').check();await frames.getByRole('button',{name:'使用所选画面'}).click();
  await page.getByRole('button',{name:'选择视频试运行'}).click();picker=page.getByRole('dialog',{name:'选择视频',exact:true});
  await picker.getByRole('checkbox',{name:/测试视频 1$/}).check();await picker.getByRole('button',{name:/使用所选视频/}).click();
  await expect(page.getByText('相似度 0.910',{exact:true})).toBeVisible();
  expect(writes.some(w=>w.path==='/tags/t/examples'&&JSON.stringify(w.body).includes('frame'))).toBeTruthy();
  expect(writes.some(w=>w.path==='/preview')).toBeTruthy();
  expect(writes.some(w=>w.path.includes('/decide'))).toBeFalsy();
});
