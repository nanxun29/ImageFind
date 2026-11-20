import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
import {isSupportedMediaFile} from '../src/media';
const images=Array.from({length:2},(_,i)=>({id:`photo${i}`,media_type:'image',title:`照片 ${i}`,display_name:`photo${i}.heic`,source_id:'s',source_name:'相册',source_key:`photo${i}.heic`,source_kind:'local',source_driver:'local',size_bytes:2048,width:3024,height:4032,image_format:'HEIC',duration_ms:null,playback_url:'',preview_url:'/candidate.svg',download_url:`/api/v1/media/photo${i}/download`,actors:[],tags:[],tag_items:[],favorited:false,available:true,status:'ready',progress_ms:0,completed:false}));
test('media upload accepts HEIC HEIF and images without accepting arbitrary files',()=>{
 for(const name of ['A.HEIC','a.heif','a.jpeg','a.png','a.tiff','a.mp4','a.mkv'])expect(isSupportedMediaFile({name})).toBe(true);
 for(const name of ['notes.txt','a.jpg.exe','a.pdf','a.avif'])expect(isSupportedMediaFile({name})).toBe(false);
});
for(const width of [390,1440])test(`independent image viewer zoom navigation information favorite download at ${width}`,async({page})=>{
 await page.setViewportSize({width,height:900});const writes=await fixtures(page);const kinds:string[]=[];
 await page.route('**/api/v1/media**',route=>{const url=new URL(route.request().url());if(url.pathname.endsWith('/page')){kinds.push(url.searchParams.get('media_type')||'');return route.fulfill({json:{items:images,next_cursor:null}})}if(/\/photo\d$/.test(url.pathname))return route.fulfill({json:images[Number(url.pathname.at(-1))]});return route.fulfill({json:images})});
 await page.addInitScript(()=>{history.replaceState({imagefindNavigation:{kind:'page',page:'library',scrollY:0}},'')});await page.goto('/');
 if(width===1440){const type=page.getByRole('combobox',{name:'媒体类型',exact:true});for(const [label,value] of [['图片','image'],['视频','video'],['全部媒体','all']]){await type.click();await page.getByRole('option',{name:label,exact:true}).click();await expect.poll(()=>kinds.at(-1)).toBe(value)}}
 const cover=page.getByRole('button',{name:'查看图片 照片 0',exact:true});await expect(cover).toBeVisible();await cover.click();
 const viewer=page.getByRole('region',{name:'图片查看器'});await expect(viewer).toBeVisible();await expect(page.locator('video')).toHaveCount(0);
 await viewer.getByRole('button',{name:'放大图片'}).click();await expect(viewer.locator('output')).toHaveText('125%');
 await viewer.getByRole('button',{name:'图片信息'}).click();await expect(viewer).toContainText('HEIC');await expect(viewer).toContainText('3024 × 4032');
 await viewer.getByRole('button',{name:'收藏',exact:true}).click();await expect.poll(()=>writes.some(item=>item.path==='/videos/photo0/state'&&(item.body as {favorited:boolean}).favorited)).toBe(true);
 await expect(viewer.getByRole('link',{name:'下载原图'})).toHaveAttribute('href','/api/v1/media/photo0/download');
 await viewer.getByRole('button',{name:'下一张'}).click();await expect(viewer.getByRole('heading')).toHaveText('照片 1');await expect(viewer.locator('output')).toHaveText('100%');
 await page.keyboard.press('ArrowLeft');await expect(viewer.getByRole('heading')).toHaveText('照片 0');
});
