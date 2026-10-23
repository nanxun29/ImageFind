import {test,expect} from '@playwright/test';
import {playbackBufferPercent} from '../src/playbackBuffer';
import {fixtures} from './fixtures/quality-support';
test('buffer percentage counts only connected ranges and remaining duration',()=>{
 expect(playbackBufferPercent(10,100,[])).toBe(0);
 expect(playbackBufferPercent(10,100,[{start:10,end:11.5},{start:50,end:90}])).toBe(50);
 expect(playbackBufferPercent(10,100,[{start:11,end:12},{start:9,end:11}])).toBe(66);
 expect(playbackBufferPercent(10,100,[{start:0,end:40}])).toBe(99);
 expect(playbackBufferPercent(99,100,[{start:99,end:99.5}])).toBe(50);
 expect(playbackBufferPercent(50,100,[{start:0,end:40}])).toBe(0);
 expect(playbackBufferPercent(0,Infinity,[])).toBe(0);
});
test('picture in picture waits for metadata and failure does not fail playback',async({page})=>{
 await fixtures(page);await page.addInitScript(()=>{
  Object.defineProperty(document,'pictureInPictureEnabled',{get:()=>true});
  HTMLVideoElement.prototype.requestPictureInPicture=()=>Promise.reject(new Error('unsupported test'));
  history.replaceState({imagefindNavigation:{kind:'page',page:'player',videoId:'v0'}},'');
 });await page.setViewportSize({width:1440,height:900});await page.goto('/');
 const pip=page.getByRole('button',{name:'画中画',exact:true});await expect(pip).toBeDisabled();
 await page.locator('video').evaluate(v=>{Object.defineProperties(v,{readyState:{get:()=>2},videoWidth:{get:()=>1920},videoHeight:{get:()=>1080}});v.dispatchEvent(new Event('loadedmetadata'));v.pause()});
 await expect(pip).toBeEnabled();await pip.click();await expect(page.locator('.player-center-status.error')).toHaveCount(0);await expect(page.locator('.player-gesture')).toHaveText('暂时无法打开画中画，请稍后重试');
 await page.locator('video').evaluate(v=>v.dispatchEvent(new Event('emptied')));await expect(pip).toBeDisabled();
});
