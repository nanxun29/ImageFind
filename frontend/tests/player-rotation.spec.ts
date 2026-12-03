import {test,expect} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';
for(const width of [390,1024,1440])for(const portrait of [false,true])test(`rotation composes with fit and resets ${width} portrait=${portrait}`,async({page})=>{
 await page.setViewportSize({width,height:900});await fixtures(page);
 await page.addInitScript(({portrait})=>{
  Object.defineProperties(HTMLVideoElement.prototype,{videoWidth:{configurable:true,get:()=>portrait?1080:1920},videoHeight:{configurable:true,get:()=>portrait?1920:1080}});
  history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',scrollY:0}},'');
 },{portrait});await page.goto('/');
 const stage=page.locator('.player-stage'),video=stage.locator('video');
 await expect(stage).toHaveCSS('aspect-ratio','16 / 9');
 await video.evaluate(v=>v.pause());
 await expect.poll(async()=>stage.evaluate(el=>{const r=el.getBoundingClientRect();return r.width/r.height})).toBeCloseTo(16/9,2);
 await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
 await page.getByRole('button',{name:'画面设置',exact:true}).click();
 const panel=page.getByRole('dialog',{name:'画面设置',exact:true});
 for(let turn=0;turn<4;turn++){
  for(const [label,fit] of [['原始比例','contain'],['铺满','cover'],['拉伸','fill'],['自定义','contain']]){
   await panel.getByRole('menuitemradio',{name:label,exact:true}).click();
   await expect(video).toHaveCSS('object-fit',fit);
   await expect.poll(async()=>video.evaluate(el=>{const v=el.getBoundingClientRect(),s=el.parentElement!.getBoundingClientRect();return Math.max(Math.abs(v.width-s.width),Math.abs(v.height-s.height))})).toBeLessThan(2);
  }
  await panel.getByRole('button',{name:'顺时针旋转 90°',exact:true}).click();
 }
 await panel.getByRole('button',{name:'重置画面',exact:true}).click();await expect(video).toHaveCSS('object-fit','contain');
 await expect(panel).toContainText('当前 0°');
 await panel.locator('.player-options-body').evaluate(el=>el.scrollTop=0);
 if(process.env.CAPTURE_UI)await page.screenshot({path:`../dist/rotation-layout/player-${width}-${portrait?'portrait':'landscape'}.png`});
 await panel.getByRole('button',{name:'关闭播放设置',exact:true}).click();await expect(panel).toHaveCount(0);
 await page.getByRole('button',{name:'更多播放设置',exact:true}).click();await page.getByRole('button',{name:'播放信息',exact:true}).click();
 await expect(page.getByRole('region',{name:'视频与播放信息'})).toBeVisible();
 await page.getByRole('button',{name:'关闭视频信息'}).click();
 const fullscreen=page.getByRole('button',{name:'全屏',exact:true});
 const f=await fullscreen.boundingBox(),s=await stage.boundingBox();expect(f!.x+f!.width).toBeLessThanOrEqual(s!.x+s!.width+1);
 expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
});
