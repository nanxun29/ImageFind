import {expect,test} from '@playwright/test';

test('completed playback resumes from the beginning and can be played again',async({page})=>{
 await page.addInitScript(()=>{
  HTMLMediaElement.prototype.load=function(){};
  HTMLMediaElement.prototype.play=function(){Object.defineProperty(this,'paused',{configurable:true,value:false});this.dispatchEvent(new Event('play'));this.dispatchEvent(new Event('playing'));return Promise.resolve()};
 });
 const video={id:'finished',source_id:'s',source_name:'本地媒体库',source_kind:'local',title:'已看完的短片',display_name:'finished.mp4',duration_ms:6000,progress_ms:6000,completed:true,available:true,width:640,height:360,size_bytes:1000,actors:[],tags:[],tag_items:[],playback_url:'/api/v1/videos/finished/stream',download_url:'/api/v1/videos/finished/download'};
 await page.route('**/api/v1/**',route=>{const url=new URL(route.request().url()),p=url.pathname.replace('/api/v1','');if(p==='/videos/finished/stream')return;let data:unknown=[];if(p==='/status')data={configured:true,access_mode:'direct'};else if(p==='/auth/me')data={csrf:'test'};else if(p==='/home')data={video_count:1,recent:{id:'recent',title:'最近添加',total:1,items:[video]},collections:{total:0,items:[]},categories:[],people:[],unorganized:null};else if(p==='/videos')data=[video];else if(p==='/profile')data={nickname:'验收',avatar:{text:'N',color:'#2463eb'}};else if(p==='/preferences')data={theme:'system',autoplay:false,mask_covers:false,home_video_columns:2,upload_paths:{}};else if(p==='/activity')data={items:[],unread:0};else if(p==='/videos/finished')data=video;return route.fulfill({contentType:'application/json',body:JSON.stringify(data)})});
 await page.goto('/');await page.getByRole('button',{name:'播放 已看完的短片'}).click();
 const media=page.locator('video');await media.evaluate(element=>{Object.defineProperties(element,{duration:{configurable:true,value:6},currentTime:{configurable:true,writable:true,value:6},paused:{configurable:true,value:true}});element.dispatchEvent(new Event('loadedmetadata'));element.dispatchEvent(new Event('canplay'))});
 expect(await media.evaluate(element=>element.currentTime)).toBe(0);
 await media.evaluate(element=>{element.currentTime=6;Object.defineProperty(element,'paused',{configurable:true,value:true});element.dispatchEvent(new Event('pause'))});
 await page.locator('.player-control-row').getByRole('button',{name:'播放',exact:true}).click();
 expect(await media.evaluate(element=>({time:element.currentTime,paused:element.paused}))).toEqual({time:0,paused:false});
});

