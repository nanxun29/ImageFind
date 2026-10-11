/* Optional development verification; opening index.html requires no dependencies. */
const { chromium } = require('../../frontend/node_modules/playwright');
const path = require('node:path');
const fs = require('node:fs');
const { pathToFileURL } = require('node:url');
const assert = require('node:assert/strict');
const base = pathToFileURL(path.join(__dirname,'index.html')).href;
const round = process.argv[2] || process.env.UI_ROUND || 'initial';
const out = path.join(__dirname,'review',round);
fs.mkdirSync(out,{recursive:true});
const only=process.argv[3]?.startsWith('--')?undefined:process.argv[3];
const reportPath=path.join(out,'report.json');
const report=only&&fs.existsSync(reportPath)?JSON.parse(fs.readFileSync(reportPath,'utf8')):{layout:[],checks:[],errors:[]};
if(only)report.checks=report.checks.filter(c=>!c.name.startsWith(only));
(async()=>{
 const browser=await chromium.launch({headless:true});
 const page=await browser.newPage({viewport:{width:1440,height:1000},deviceScaleFactor:1,reducedMotion:'reduce'});
 page.on('pageerror',e=>report.errors.push(e.message));
 const capture=options=>process.argv.includes('--no-screenshots')?Promise.resolve():page.screenshot(options);
 const routes=['home','search','library','collections','collection/0','player/v1','uploads','tasks','tags','people','people/0','profile','profile/history','settings','login'];
 for(const width of (only?[]:[1440,768,390,320])){
  await page.setViewportSize({width,height:width>720?1000:844});
  for(const route of routes){
   await page.goto(base+'#/'+route);
   await page.waitForLoadState('load');
   await page.evaluate(async()=>{await Promise.all([...document.images].map(async img=>{img.loading='eager';try{await img.decode()}catch{}}))});
   const measure=await page.evaluate(()=>({overflow:document.documentElement.scrollWidth>innerWidth,missing:[...document.images].filter(i=>!i.complete||i.naturalWidth===0).map(i=>i.src),title:document.querySelector('h1')?.textContent}));
   report.layout.push({width,route,...measure});
   if(['home','search','player/v1','tasks','settings'].includes(route)&&(width===1440||width===390))await capture({path:path.join(out,`${width}-${route.replaceAll('/','-')}.png`),fullPage:true});
  }
 }
 const check=async(name,fn)=>{if(only&&!name.startsWith(only))return;try{await fn();report.checks.push({name,passed:true})}catch(e){report.checks.push({name,passed:false,error:e.message})}};
 await page.setViewportSize({width:1440,height:1000});
 await check('home → playback → chapter → timeline',async()=>{
  await page.goto(base+'#/home');await page.getByRole('link',{name:'继续播放',exact:true}).click();await page.waitForURL('**#/player/v1');
  await page.locator('[data-action="seek"][data-value="963"]').click();assert.equal(await page.locator('#timeline').inputValue(),'963');
  await page.locator('.player-center').click();await page.waitForTimeout(1100);assert(Number(await page.locator('#timeline').inputValue())>963);await page.locator('.player-center').click();
 });
 await check('search → exact hit → position',async()=>{
  await page.goto(base+'#/search');await page.locator('#page-search input').fill('日落');await page.locator('#page-search [type=submit]').click();assert.equal(await page.locator('.result').count(),2);await page.locator('.timestamp').first().click();await page.waitForURL('**/754');assert.equal(await page.locator('#timeline').inputValue(),'754');
 });
 await check('upload → new task progress',async()=>{
  await page.goto(base+'#/home');await page.locator('.top-actions [data-action=upload]').click();await page.locator('[data-action=start-upload]').click();await page.waitForURL('**#/uploads');await page.getByText('山间的一天.mp4',{exact:true}).waitFor({state:'visible'});assert(await page.getByText('山间的一天.mp4',{exact:true}).isVisible());
 });
 await check('failed task → detail → retry',async()=>{
  await page.goto(base+'#/tasks');await page.locator('[data-action=job-detail][data-id=t2]').click();assert(await page.locator('#modal .error-msg').isVisible());await page.locator('#modal [data-action=retry]').click();assert((await page.locator('[data-job=t2]').innerText()).includes('进行中'));
 });
 await check('filters / list / batch / local favorite persistence',async()=>{
  await page.goto(base+'#/library');await page.locator('[data-action=category][data-value=城市]').click();assert.equal(await page.locator('.media-card').count(),1);await page.locator('[data-action=view][data-value=list]').click();assert(await page.locator('.single-column').isVisible());await page.locator('[data-action=batch]').click();await page.locator('.selector').check();await page.locator('[data-action=batch-save]').click();await page.goto(base+'#/profile');await page.locator('[data-action=profile-tab][data-value=收藏]').click();assert(await page.getByRole('heading',{name:'城市醒来之前'}).isVisible());await page.reload();assert(await page.getByRole('heading',{name:'城市醒来之前'}).isVisible());
 });
 await check('dark theme persists and screenshot',async()=>{
  await page.goto(base+'#/settings');await page.locator('[data-action=set-theme][data-value=dark]').click();await page.reload();assert.equal(await page.locator('html').getAttribute('data-theme'),'dark');await page.goto(base+'#/home');await capture({path:path.join(out,'1440-home-dark.png'),fullPage:true});await page.locator('[data-action=theme]').click();
 });
 await check('login validation / password visibility / demo success',async()=>{
  await page.goto(base+'#/login');await page.locator('[name=username]').fill('wrong');await page.locator('[name=password]').fill('wrong');await page.locator('[type=submit]').click();assert(await page.locator('#login-error').isVisible());await page.locator('[data-action=show-password]').click();assert.equal(await page.locator('[name=password]').getAttribute('type'),'text');await page.locator('[name=username]').fill('demo');await page.locator('[name=password]').fill('imagefind');await page.locator('[type=submit]').click();await page.waitForURL('**#/home');
 });
 await check('dialog focus / escape / keyboard search',async()=>{
  await page.locator('.top-actions [data-action=upload]').click();assert(await page.locator('dialog').isVisible());await page.keyboard.press('Escape');assert.equal(await page.locator('dialog').isVisible(),false);assert(await page.locator('.top-actions [data-action=upload]').evaluate(e=>e===document.activeElement));await page.keyboard.press('Control+k');assert(await page.locator('#global-search input').evaluate(e=>e===document.activeElement));
 });
 await check('empty / loading / error recovery',async()=>{
  await page.locator('[data-action=demo-toggle]').click();for(const state of ['空状态','加载','错误']){await page.locator(`[data-action=demo-state][data-value="${state}"]`).click();assert(await page.locator('#main').isVisible());}await page.locator('#main [data-action=reset-demo]').click();assert(await page.locator('.feature').isVisible());await page.locator('.demo-controller [data-action=demo-toggle]').click();
 });
 await check('collection creation / people / settings panels',async()=>{
  await page.goto(base+'#/collections');await page.locator('[data-action=new-collection]').click();await page.locator('#collection-name').fill('测试旅程');await page.locator('[data-action=save-collection]').click();assert(await page.getByRole('heading',{name:'测试旅程'}).isVisible());await page.goto(base+'#/settings');for(const title of ['AI 识别','网络','存储','备份','账户','外观']){await page.locator(`[data-action=settings-tab][data-value="${title}"]`).click();assert(await page.locator('.settings-section h2').isVisible());}
 });
 await check('mobile navigation / sheet / upload / touch targets',async()=>{
  await page.setViewportSize({width:390,height:844});await page.goto(base+'#/home');await page.locator('.bottom-nav [data-action=more]').click();await page.locator('#modal a[href="#/library"]').click();await page.waitForURL('**#/library');await page.locator('.bottom-nav [data-action=upload]').click();assert(await page.locator('[data-file-for=upload-input]').isVisible());assert.equal(await page.locator('#upload-input').isVisible(),false);await page.keyboard.press('Escape');
  const small=await page.evaluate(()=>[...document.querySelectorAll('button,input,select')].filter(e=>{const r=e.getBoundingClientRect();return r.width>0&&r.height>0&&(r.height<43.9||r.width<43.9)&&!e.closest('.sidebar')}).map(e=>({label:e.getAttribute('aria-label')||e.textContent,width:e.getBoundingClientRect().width,height:e.getBoundingClientRect().height})));report.mobileSmallTargets=small;assert.equal(small.length,0);
 });
 await check('refresh retains route / browser back',async()=>{
  await page.goto(base+'#/collections');await page.locator('.collection').first().click();await page.reload();assert(page.url().includes('#/collection/0'));await page.locator('.back').click();assert(page.url().endsWith('#/collections'));
 });
 await check('missing cover / long title / 200%-equivalent reduced viewport',async()=>{
  await page.setViewportSize({width:384,height:450});await page.goto(base+'#/library');await page.evaluate(()=>{document.querySelector('.media-card h3').textContent='这是一段非常非常长的私人影像记录名称，用来检查中文标题的截断与布局稳定性';document.querySelector('.media-card img').src='assets/missing-cover-example.jpg'});await page.locator('.missing-cover').waitFor();assert.equal(await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth),false);await capture({path:path.join(out,'zoom-and-fallback.png'),fullPage:true});
 });
 await check('focus-visible search containers',async()=>{
  for(const width of [1440,390]){
   await page.setViewportSize({width,height:844});await page.goto(base+'#/search');await page.keyboard.press('Control+k');
   const selector=width===1440?'#page-search':'#page-search';
   await page.locator(selector+' input').focus();
   assert.equal(await page.locator(selector).evaluate(e=>getComputedStyle(e).outlineStyle),'solid');
   await capture({path:path.join(out,`${width}-search-focus.png`),fullPage:true});
   if(width===1440){await page.locator('#global-search input').focus();assert.equal(await page.locator('#global-search').evaluate(e=>getComputedStyle(e).outlineStyle),'solid');await capture({path:path.join(out,'1440-global-search-focus.png'),fullPage:true})}
  }
 });
 fs.writeFileSync(path.join(out,'report.json'),JSON.stringify(report,null,2));
 console.log(JSON.stringify({layoutCases:report.layout.length,overflow:report.layout.filter(r=>r.overflow),missingImages:report.layout.filter(r=>r.missing.length),checks:report.checks,errors:report.errors,mobileSmallTargets:report.mobileSmallTargets},null,2));
 await browser.close();
 if(report.errors.length||report.layout.some(r=>r.overflow||r.missing.length)||report.checks.some(c=>!c.passed))process.exitCode=1;
})().catch(e=>{console.error(e);process.exitCode=1});
