import {createRequire} from 'node:module'
import {readFile,mkdir} from 'node:fs/promises'
import path from 'node:path'
import {fileURLToPath} from 'node:url'
import assert from 'node:assert/strict'
const require=createRequire(new URL('../package.json',import.meta.url)),{chromium}=require('@playwright/test')
const web=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..'),dist=path.join(web,'dist'),shots=path.join(web,'test-results/credentials');await mkdir(shots,{recursive:true})
const connections=[{id:'1'.repeat(32),name:'私人文件',type:'webdav',url:'https://dav.example.test/files',username:'nanxun'},{id:'2'.repeat(32),name:'移动云盘',type:'cloud139',url:'https://yun.139.com',username:'account'},{id:'3'.repeat(32),name:'SSH 文件',type:'sftp',url:'sftp://server.test/files',username:'nanxun'},{id:'4'.repeat(32),name:'家庭媒体库',type:'library',url:'https://nas.example.test',settings:{binding_id:'verified',cloud_root_path:'媒体'}}]
const writes=[];let authed=true,passwordChange
const browser=await chromium.launch({headless:true,...(process.env.CHROME_PATH?{executablePath:process.env.CHROME_PATH}:{})})
const page=await browser.newPage({viewport:{width:1440,height:960}}),errors=[];page.on('pageerror',e=>errors.push(e.message))
await page.addInitScript(()=>{window.EventSource=class{constructor(){setTimeout(()=>this.onmessage?.({data:'[]'}),10)}close(){}}})
await page.route('http://credential-ui.test/**',async route=>{
 const request=route.request(),url=new URL(request.url()),api=url.pathname.replace('/api/v1/','')
 const json=(body,status=200)=>route.fulfill({status,contentType:'application/json',body:JSON.stringify(body)})
 if(url.pathname.startsWith('/api/')){
  if(api==='auth/session')return json(authed?{csrf:'test-session',version:'0.1.0'}:{error:'请登录'},authed?200:401)
  if(api==='locations')return json({roots:[{id:'files',name:'文件'}],connections})
  if(api.startsWith('entries?')||api==='entries')return json({items:[],total:0,more:false,capabilities:{write:true,cut:true}})
  if(api==='connections'&&request.method()==='POST'){
   const body=request.postDataJSON();writes.push(body)
   if(body.secrets?.password==='invalid')return json({error:'验证失败，原凭证未更改'},400)
   return json(connections.find(c=>c.id===body.id))
  }
  if(api==='auth/password'){passwordChange=request.postDataJSON();authed=false;return json({ok:true})}
  return json([])
 }
 const asset=url.pathname.startsWith('/assets/')?url.pathname.slice(1):'index.html'
 return route.fulfill({body:await readFile(path.join(dist,asset)),contentType:asset.endsWith('.js')?'text/javascript':asset.endsWith('.css')?'text/css':'text/html'})
})
try{
 await page.goto('http://credential-ui.test/settings')
 const row=name=>page.locator('.connection-row').filter({hasText:name})
 await row('私人文件').getByRole('button',{name:'修改凭证',exact:true}).click()
 let dialog=page.getByRole('dialog',{name:'修改凭证 · 私人文件'})
 await dialog.getByLabel('新密码',{exact:true}).fill('invalid')
 await dialog.getByRole('button',{name:'验证并更新'}).click()
 await dialog.getByRole('alert').filter({hasText:'验证失败'}).waitFor()
 await dialog.getByLabel('新密码',{exact:true}).fill('new-credential')
 await dialog.getByRole('button',{name:'验证并更新'}).click();await dialog.waitFor({state:'hidden'})
 assert.equal(writes.at(-1).secrets.password,'new-credential');assert.equal(writes.at(-1).url,connections[0].url)
 await row('移动云盘').getByRole('button',{name:'修改凭证',exact:true}).click()
 dialog=page.getByRole('dialog',{name:'修改凭证 · 移动云盘'})
 await dialog.getByLabel('新的 Authorization').fill('new-cloud-authorization')
 await dialog.getByRole('button',{name:'验证并更新'}).click();await dialog.waitFor({state:'hidden'})
 assert.equal(writes.at(-1).secrets.authorization,'new-cloud-authorization')
 await row('SSH 文件').getByRole('button',{name:'修改凭证',exact:true}).click()
 dialog=page.getByRole('dialog',{name:'修改凭证 · SSH 文件'})
 await dialog.getByLabel('新密码',{exact:true}).fill('new-sftp-password')
 await dialog.getByRole('button',{name:'验证并更新'}).click();await dialog.waitFor({state:'hidden'})
 assert.equal(writes.at(-1).secrets.private_key,'');assert.equal(writes.at(-1).secrets.passphrase,'')
 await page.waitForTimeout(3500)
 for(const [width,dark] of [[1440,false],[390,false],[320,true]]){
  await page.setViewportSize({width,height:960});await page.evaluate(dark=>document.documentElement.classList.toggle('dark',dark),dark)
  assert(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth),'horizontal overflow at '+width)
  await page.screenshot({path:path.join(shots,`settings-${width}.png`),fullPage:true,animations:'disabled'})
 }
 const text=await page.locator('main').innerText();for(const word of ['Compose','凭据主密钥','数据与恢复','网络位置独立运行'])assert(!text.includes(word),'implementation copy on main page: '+word)
 await page.getByRole('button',{name:'修改登录密码'}).click();dialog=page.getByRole('dialog',{name:'修改登录密码'})
 await dialog.getByLabel('当前密码',{exact:true}).fill('old-console-password')
 await dialog.getByLabel('新密码',{exact:true}).fill('new-console-password')
 await dialog.getByLabel('确认新密码',{exact:true}).fill('mismatch')
 assert(await dialog.getByRole('button',{name:'保存密码'}).isDisabled())
 await dialog.getByLabel('确认新密码',{exact:true}).fill('new-console-password')
 await dialog.getByRole('button',{name:'保存密码'}).click()
 await page.getByRole('button',{name:'登录控制台'}).waitFor()
 assert.deepEqual(passwordChange,{old:'old-console-password',new:'new-console-password'});assert.deepEqual(errors,[])
 console.log(JSON.stringify({passed:true,checks:['credential failure keeps dialog open','password and cloud authorization forms','SFTP method rotation payload','console password confirmation and re-login','1440/390/320 layouts','technical copy removed'],shots},null,2))
}finally{await browser.close()}
