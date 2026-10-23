import {test,expect} from '@playwright/test';
import {execFileSync} from 'node:child_process';
import {fixtures} from './fixtures/quality-support';

for(const width of [390,1440])for(const portrait of [false,true])test(`decoded frame stays visible after rotation ${width} portrait=${portrait}`,async({page})=>{
 test.setTimeout(180_000);
 await fixtures(page,false,false);
 await page.goto('about:blank');
 const bytes=await page.evaluate(async(portrait)=>{
  const c=document.createElement('canvas');c.width=portrait?180:320;c.height=portrait?320:180;
  const ctx=c.getContext('2d')!;
  const draw=()=>{ctx.fillStyle='#ee2020';ctx.fillRect(0,0,c.width/2,c.height);ctx.fillStyle='#2050ee';ctx.fillRect(c.width/2,0,c.width/2,c.height)};draw();
  const stream=c.captureStream(20),parts:BlobPart[]=[];
  const recorder=new MediaRecorder(stream,{mimeType:'video/webm;codecs=vp8'});
  recorder.ondataavailable=e=>parts.push(e.data);
  const recorded=new Promise<void>(resolve=>recorder.onstop=()=>resolve());recorder.start();
  const timer=setInterval(draw,40);
  await new Promise(resolve=>setTimeout(resolve,600));recorder.stop();await recorded;clearInterval(timer);stream.getTracks().forEach(t=>t.stop());
  return Array.from(new Uint8Array(await new Blob(parts,{type:'video/webm'}).arrayBuffer()));
 },portrait);
 for(const url of ['**/api/v1/videos/*/stream','https://media.example.test/**'])await page.route(url,r=>r.fulfill({contentType:'video/webm',body:Buffer.from(bytes)}));
 await page.addInitScript(()=>{if(window.MediaSource)MediaSource.isTypeSupported=()=>false;history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0',scrollY:0}},'')});
 await page.setViewportSize({width,height:900});await page.goto('/');
 const stage=page.locator('.player-stage'),video=stage.locator('video');await expect(video).toBeVisible();
 await video.evaluate(async(v:HTMLVideoElement)=>{v.muted=true;const frame=new Promise<void>(resolve=>v.requestVideoFrameCallback(()=>resolve()));await v.play();await frame;v.pause()});
 if(width<=720)await page.getByRole('button',{name:'更多播放设置',exact:true}).click();
 await page.getByRole('button',{name:'画面设置',exact:true}).click();
 const panel=page.getByRole('dialog',{name:'画面设置',exact:true});
 for(let turn=0;turn<8;turn++){
  if(turn===4)await page.getByRole('button',{name:'全屏',exact:true}).click();
  for(const fit of ['原始比例','铺满','拉伸','自定义']){
   await panel.getByRole('menuitemradio',{name:fit,exact:true}).click();
   await expect.poll(()=>video.evaluate(v=>v.videoWidth)).toBe(portrait?180:320);
   const shot=await stage.screenshot({style:'.player-controls,.player-options,.player-gesture,.player-quality-feedback {visibility:hidden!important}'});
   const stats=JSON.parse(execFileSync('../.release-venv/bin/python',['-c',`import sys,io,json
from PIL import Image
im=Image.open(io.BytesIO(sys.stdin.buffer.read())).convert('RGB');im.thumbnail((240,240)); pts=[(x,y) for y in range(im.height) for x in range(im.width) if (lambda p:p[0]>130 and p[0]>p[1]*2 and p[0]>p[2]*2)(im.getpixel((x,y)))];print(json.dumps({'fraction':len(pts)/(im.width*im.height),'x':sum(x for x,y in pts)/max(1,len(pts))/im.width,'y':sum(y for x,y in pts)/max(1,len(pts))/im.height}))`],{input:shot}).toString());
   const box=await stage.boundingBox();const vw=portrait?180:320,vh=portrait?320:180;const scale=Math.min(box!.width/(turn%2?vh:vw),box!.height/(turn%2?vw:vh));const expected=fit==='原始比例'||fit==='自定义'?(vw*vh*scale*scale)/(box!.width*box!.height)*.5:.5;
   expect(stats.fraction,`${turn*90} ${fit}: ${JSON.stringify(stats)}`).toBeGreaterThan(expected*.8);
   if(turn%4===0)expect(stats.x).toBeLessThan(.48);if(turn%4===1)expect(stats.y).toBeLessThan(.48);if(turn%4===2)expect(stats.x).toBeGreaterThan(.52);if(turn%4===3)expect(stats.y).toBeGreaterThan(.52);
  }
  if(turn===1)await page.screenshot({path:`../dist/player-overlays/rotation-${width}-${portrait}.png`});
  await panel.getByRole('button',{name:'顺时针旋转 90°',exact:true}).click();
 }
});
