import {test,expect,type Page} from '@playwright/test';
import {fixtures} from './fixtures/quality-support';

async function setup(page:Page){
 await fixtures(page);
 const writes:{path:string;body:Record<string,unknown>}[]=[];
 let selected='auto';
 await page.route('**/api/v1/sources',r=>r.fulfill({json:[{id:'s',name:'测试云盘',kind:'webdav',enabled:true,config:{writable:true,driver:'alist',mode:'direct'}}]}));
 await page.route('**/api/v1/models?*',r=>r.fulfill({json:{components:{},operational_components:{},accelerator:{devices:['GPU.0','GPU.1'],device_names:{'GPU.0':'核显','GPU.1':'独显'},components:{}}}}));
 await page.route('**/api/v1/system/resources',r=>{
  if(r.request().method()==='PATCH'){const body=r.request().postDataJSON();selected=body.ai_gpu_device||selected;writes.push({path:'resources',body})}
  return r.fulfill({json:{profile:'balanced',ai_gpu_device:selected,ai_gpu_mode:'balanced',manual_pause:false,cpu_percent:10,memory_available_bytes:8*1024**3,running_jobs:0,paused_jobs:0,policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:10,disk_reserve_gb:5},accelerator:{devices:['GPU.0','GPU.1'],device_names:{'GPU.0':'核显','GPU.1':'独显'},effective_device:selected==='auto'?'GPU.0':selected}}});
 });
 await page.route('**/api/v1/storage/usage*',r=>r.fulfill({json:{disk:{total_bytes:10*1024**3,used_bytes:3*1024**3,available_bytes:7*1024**3},app_bytes:1024,categories:{upload_recovery:{bytes:1024,available:true}}}}));
 await page.route('**/api/v1/duplicate-suggestions?*',r=>r.fulfill({json:{items:[],next_cursor:null}}));
 await page.route('**/api/v1/storage/content-hashes',r=>r.fulfill({json:{total:0,verified:0,paused:false}}));
 await page.route('**/api/v1/sources/s/capacity*',r=>r.fulfill({json:{source_id:'s',scope:'remote',status:'available',total_bytes:1024**4,used_bytes:0,available_bytes:1024**4,provider:'test',collected_at:'2026-10-26T00:00:00Z',cached_seconds:30}}));
 await page.route('**/api/v1/storage/locations',r=>r.fulfill({json:{target_root:'/data',categories:[]}}));
 await page.route('**/api/v1/uploads/recovery/cleanup',r=>{const body=r.request().postDataJSON();writes.push({path:'cleanup',body});return r.fulfill({json:{matched:1,removed:body.dry_run?0:1,freed_bytes:body.dry_run?0:1024,will_free_bytes:1024,skipped_active:0,errors:[]}})});
 await page.route('**/api/v1/uploads/server-directory/browse?*',r=>r.fulfill({json:{path:'/videos',parent:'/',directories:[{name:'剧集',path:'/videos/剧集'}]}}));
 await page.route('**/api/v1/uploads/server-directory/preview',r=>r.fulfill({json:{path:'/videos',count:2,size_bytes:1024**3,collections:['剧集'],skipped:[]}}));
 await page.route('**/api/v1/uploads/server-directory',r=>{writes.push({path:'start',body:r.request().postDataJSON()});return r.fulfill({status:202,json:{id:'batch',job_id:'job',count:2}})});
 return writes;
}
for(const width of [390,1440])for(const theme of ['light','dark'] as const)test(`server upload recovery and GPU ${width} ${theme}`,async({page})=>{
 await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme});
 const writes=await setup(page);const errors:string[]=[];page.on('pageerror',e=>errors.push(e.message));
 await page.goto('/#/settings/resources');
 const select=page.locator('.gpu-device-select .ui-select-trigger');
 await select.click();await page.getByRole('option',{name:'独显 · GPU.1',exact:true}).click();
 await expect.poll(()=>writes.filter(w=>w.path==='resources').at(-1)?.body).toEqual({ai_gpu_device:'GPU.1'});
 await expect(page.locator('.gpu-device-select')).toContainText('当前设备：GPU.1');
 await page.screenshot({path:`../dist/zentao-requirements/gpu-${width}-${theme}.png`});
 await page.locator('.settings-segments').getByRole('button',{name:'存储',exact:true}).click();
 await page.getByRole('button',{name:'清理全部恢复副本',exact:true}).click();
 await expect.poll(()=>writes.filter(w=>w.path==='cleanup').length).toBe(1);
 await page.locator('.recovery-purge').click();
 const confirm=page.getByRole('alertdialog');await expect(confirm).toContainText('保留任务记录');await confirm.getByRole('button',{name:'继续',exact:true}).click();
 await expect.poll(()=>writes.filter(w=>w.path==='cleanup').at(-1)?.body).toEqual({dry_run:false});
 await expect(page.locator('.storage-notice').last()).toContainText('已清理 1 个任务的副本');
 await page.screenshot({path:`../dist/zentao-requirements/recovery-${width}-${theme}.png`});
 await page.getByRole('banner').getByRole('button',{name:width<=720?'上传中心':'上传',exact:true}).click();
 await page.getByRole('button',{name:'服务端路径',exact:true}).click();
 const server=page.getByRole('region',{name:'服务端路径上传'});
 await server.getByRole('button',{name:'浏览目录',exact:true}).click();
 await expect(server.getByRole('textbox',{name:'服务端目录',exact:true})).toHaveValue('/videos');
 await server.getByRole('button',{name:'预览视频',exact:true}).click();
 await expect(server).toContainText('2 个视频');await expect(server).toContainText('一级子目录各生成独立合集');
 await page.screenshot({path:`../dist/zentao-requirements/server-${width}-${theme}.png`});
 expect(await page.locator('.upload-dialog').evaluate(el=>el.scrollWidth>el.clientWidth+1)).toBe(false);
 await server.getByRole('button',{name:'开始后台上传',exact:true}).click();
 await expect.poll(()=>writes.find(w=>w.path==='start')?.body).toEqual({path:'/videos',source_id:'s'});
 await expect(server).toContainText('已创建 2 个视频的后台批次');
 expect(errors).toEqual([]);
});

test('server batches expose durable file errors and retry in upload centre',async({page})=>{
 await setup(page);
 let retried=false;
 await page.route('**/api/v1/uploads/server-directory/batches',r=>r.fulfill({json:[{id:'batch',root:'/videos/剧集',job_id:'job',status:retried?'queued':'failed',progress:.5,file_count:2,error:retried?'':'一个文件准备失败'}]}));
 await page.route('**/api/v1/uploads/server-directory/batch',r=>r.fulfill({json:{files:[{id:'file',relative_path:'剧集/第一集.mp4',size_bytes:1024,copied_bytes:0,error:'源文件已变化，请重新创建批次'}]}}));
 await page.route('**/api/v1/jobs/job/retry',r=>{retried=true;return r.fulfill({json:{id:'new-job'}})});
 await page.goto('/');
 await page.locator('.sidebar').getByRole('button',{name:'上传中心',exact:true}).click();
 const panel=page.getByRole('region',{name:'服务端上传批次'});
 await expect(panel).toContainText('/videos/剧集');
 await panel.getByRole('button',{name:'查看文件',exact:true}).click();
 await expect(panel).toContainText('源文件已变化');
 await panel.getByRole('button',{name:'重试批次',exact:true}).click();
 await expect.poll(()=>retried).toBe(true);
 await expect(panel).toContainText('排队中');
});
