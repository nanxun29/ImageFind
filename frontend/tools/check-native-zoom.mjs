import {chromium} from '@playwright/test';
import path from 'node:path';
const extension=path.resolve('tools/chrome-native-zoom');
const context=await chromium.launchPersistentContext('',{channel:'chromium',headless:true,args:[`--disable-extensions-except=${extension}`,`--load-extension=${extension}`],viewport:{width:1440,height:900}});
try{
 const worker=context.serviceWorkers()[0]||await context.waitForEvent('serviceworker');
 const page=await context.newPage();await page.goto('http://127.0.0.1:8765/');
 const before=await page.evaluate(()=>({width:innerWidth,dpr:devicePixelRatio}));
 await worker.evaluate(async()=>{const tabs=await chrome.tabs.query({url:'http://127.0.0.1/*'});for(const tab of tabs)await chrome.tabs.setZoom(tab.id,1.25)});
 await page.waitForFunction(()=>devicePixelRatio>=1.25);
 const after=await page.evaluate(()=>({width:innerWidth,dpr:devicePixelRatio}));
 console.log(JSON.stringify({before,after,method:'chrome.tabs.setZoom native browser zoom'}));
}finally{await context.close()}
