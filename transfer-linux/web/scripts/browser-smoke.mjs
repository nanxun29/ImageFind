import {chromium} from '@playwright/test'
import {spawn} from 'node:child_process'
import {mkdtemp,mkdir,writeFile,readFile,rm} from 'node:fs/promises'
import os from 'node:os'
import path from 'node:path'
import assert from 'node:assert/strict'
import {fileURLToPath} from 'node:url'

const web=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..')
const executable=process.env.TRANSFER_TEST_SERVER
if(!executable)throw new Error('Set TRANSFER_TEST_SERVER to the built transferd executable')
const work=await mkdtemp(path.join(process.env.TRANSFER_TEST_TMP||os.tmpdir(),'imagefind-transfer-browser-'))
const screenshots=process.env.TRANSFER_TEST_SHOTS||path.join(web,'test-results')
const port=process.env.TRANSFER_TEST_PORT||'18081',origin=`http://127.0.0.1:${port}`
for(const folder of ['source','target','data'])await mkdir(path.join(work,folder))
await mkdir(screenshots,{recursive:true})
await writeFile(path.join(work,'password'),'browser-test-password-12345')
await writeFile(path.join(work,'source','000 中文文件.txt'),'copy verified content')
for(let i=1;i<1001;i++)await writeFile(path.join(work,'source',`条目 ${String(i).padStart(4,'0')}.txt`),'entry')
const roots={'1 来源':path.join(work,'source'),'2 目标':path.join(work,'target')}
const server=spawn(executable,[],{env:{...process.env,TRANSFER_ADDR:`127.0.0.1:${port}`,TRANSFER_DATA_DIR:path.join(work,'data'),TRANSFER_WEB_DIR:path.join(web,'dist'),TRANSFER_ROOTS:JSON.stringify(roots),TRANSFER_ADMIN_PASSWORD_FILE:path.join(work,'password')},stdio:['ignore','pipe','pipe'],windowsHide:true})
let logs='';server.stderr.on('data',v=>logs+=v);server.stdout.on('data',v=>logs+=v)
server.on('error',error=>{logs+=error.message})
let browser
try{
 for(let i=0;i<30;i++){try{if((await fetch(origin+'/healthz',{signal:AbortSignal.timeout(1000)})).ok)break}catch{};if(server.exitCode!==null||server.signalCode||i===29)throw new Error('server not ready: '+logs);await new Promise(r=>setTimeout(r,250))}
 browser=await chromium.launch({headless:true,...(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{})})
 const page=await browser.newPage({viewport:{width:1440,height:960}})
 const errors=[];page.on('pageerror',e=>errors.push(e.message))
 await page.addInitScript(()=>{localStorage.setItem('transfer-panes:v1',JSON.stringify([{location:{kind:'local',root_id:'1 来源',path:''}},{location:{kind:'local',root_id:'2 目标',path:''}}]))})
 await page.goto(origin)
 await page.getByLabel('管理员密码',{exact:true}).fill('browser-test-password-12345')
 await page.getByRole('button',{name:'登录控制台',exact:true}).click()
 await page.getByRole('button',{name:'选择 000 中文文件.txt',exact:true}).waitFor()
 assert(await page.locator('.file-row').count()<50,'virtualized directory renders too many rows')
 await page.screenshot({animations:'disabled',path:path.join(screenshots,'files-1440.png'),fullPage:true})
 await page.getByRole('button',{name:'选择 000 中文文件.txt',exact:true}).click()
 await page.getByRole('button',{name:'复制',exact:true}).click()
 await page.locator('.file-pane').nth(1).locator('.pane-source').click()
 await page.getByRole('button',{name:'粘贴',exact:true}).click()
 await page.getByRole('combobox',{name:'同名文件：'}).selectOption('rename')
 await page.getByRole('button',{name:'执行',exact:true}).click()
 for(let i=0;i<60;i++){try{assert.equal(await readFile(path.join(work,'target','000 中文文件.txt'),'utf8'),'copy verified content');break}catch(e){if(i===59)throw e;await new Promise(r=>setTimeout(r,250))}}
 await page.getByRole('link',{name:'文件',exact:true}).click();await page.waitForTimeout(3500)
 for(const [width,dark] of [[840,false],[390,true],[320,false]]){
  await page.setViewportSize({width,height:900})
  await page.evaluate(dark=>{document.documentElement.classList.toggle('dark',dark)},dark)
  await page.screenshot({animations:'disabled',path:path.join(screenshots,`files-${width}${dark?'-dark':''}.png`),fullPage:true})
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),`horizontal overflow at ${width}`)
 }
 await page.getByRole('link',{name:'设置',exact:true}).click()
 await page.screenshot({animations:'disabled',path:path.join(screenshots,'settings-320.png'),fullPage:true})
 assert.deepEqual(errors,[])
 console.log(JSON.stringify({passed:true,checks:['login','1001-entry virtualization','copy/paste backend verification','1440/840/390/320 layouts','settings','browser runtime errors'],screenshots},null,2))
}finally{
 await browser?.close();server.kill();await new Promise(resolve=>{if(server.exitCode!==null||server.signalCode)resolve();else{server.once('exit',resolve);setTimeout(resolve,2000)}})
 await rm(work,{recursive:true,force:true})
}
