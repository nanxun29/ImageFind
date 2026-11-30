import {test,expect} from '@playwright/test';
import {mkdir} from 'node:fs/promises';
import {fixtures} from './fixtures/quality-support';

test('local upload history only queries known sessions and survives offline reload',async({page,browser})=>{
  const requested:string[]=[];let offline=false;
  await fixtures(page);
  await page.route('**/api/v1/uploads**',async route=>{
    const path=new URL(route.request().url()).pathname;requested.push(path);
    if(path==='/api/v1/uploads')throw new Error('Client must not list global server uploads');
    if(offline)return route.abort('internetdisconnected');
    return route.fulfill({json:{id:'mine',filename:'mine.mp4',status:'transferring',size_bytes:10,progress:.5}});
  });
  await page.goto('/');
  const initial=await page.evaluate(async()=>{
    const {UploadQueue}=await import('/src/uploadQueue.ts');
    const queue=new UploadQueue();await queue.setAccount('ownership-A');
    const db=await new Promise<IDBDatabase>((resolve,reject)=>{const r=indexedDB.open('imagefind-upload-queue',1);r.onsuccess=()=>resolve(r.result);r.onerror=()=>reject(r.error)});
    await new Promise<void>((resolve,reject)=>{const tx=db.transaction('entries','readwrite');tx.objectStore('entries').put({
      id:'local',account:'ownership-A',serverId:'mine',name:'mine.mp4',size:10,status:'transferring',createdAt:Date.now(),updatedAt:Date.now(),
    });tx.oncomplete=()=>resolve();tx.onerror=()=>reject(tx.error)});db.close();
    await queue.setAccount('ownership-B');await queue.setAccount('ownership-A');
    (window as unknown as {ownedQueue:UploadQueue}).ownedQueue=queue;
    return queue.clientRecords<{id:string}>();
  });
  expect(initial.map(r=>r.id)).toEqual(['mine']);expect(requested).not.toContain('/api/v1/uploads');
  offline=true;
  expect(await page.evaluate(async()=>{
    const {UploadQueue}=await import('/src/uploadQueue.ts');const queue=new UploadQueue();await queue.setAccount('ownership-A');
    return queue.clientRecords<{id:string}>();
  })).toEqual(initial);
  const other=await browser.newContext();const otherPage=await other.newPage();await fixtures(otherPage);await otherPage.goto('/');
  expect(await otherPage.evaluate(async()=>{const {UploadQueue}=await import('/src/uploadQueue.ts');const q=new UploadQueue();await q.setAccount('ownership-A');return q.clientRecords()})).toEqual([]);
  await other.close();
  await page.evaluate(async()=>{const q=(window as unknown as {ownedQueue:import('../src/uploadQueue').UploadQueue}).ownedQueue;await q.forgetServerRecords(['mine'])});
  expect(requested.every(p=>p==='/api/v1/uploads/mine')).toBe(true);
});

test('browser downloads are local and account isolated',async({page})=>{
  await fixtures(page);await page.goto('/');
  await expect.poll(()=>page.evaluate(async()=>{const {uploadQueue}=await import('/src/uploadQueue.ts');return uploadQueue.currentAccount})).toContain('|admin');
  await expect.poll(()=>page.evaluate(()=>document.querySelector('.mobile-top-avatar,.topbar .avatar')?.textContent)).toContain('N');
  const result=await page.evaluate(async()=>{
    const {uploadQueue}=await import('/src/uploadQueue.ts');
    const {recordClientDownload,clientDownloads,forgetClientDownload}=await import('/src/clientDownloads.ts');
    await uploadQueue.setAccount('download-A');const id=await recordClientDownload({id:'v',display_name:'mine.mp4'},'handed_to_browser');
    const mine=(await clientDownloads()).map(r=>r.display_name);
    await uploadQueue.setAccount('download-B');const other=await clientDownloads();
    await uploadQueue.setAccount('download-A');await forgetClientDownload(id);
    return {mine,other,after:await clientDownloads()};
  });
  expect(result).toEqual({mine:['mine.mp4'],other:[],after:[]});
});

for(const width of [390,1440])test(`deletion previews scope and keeps shared videos ${width}`,async({page})=>{
  await page.setViewportSize({width,height:900});await fixtures(page);
  const writes:Array<{path:string;body:Record<string,unknown>}>=[];
  await page.route('**/api/v1/media-deletions**',route=>{
    const path=new URL(route.request().url()).pathname;
    if(route.request().method()==='POST')writes.push({path,body:route.request().postDataJSON()});
    if(path.endsWith('/preview'))return route.fulfill({json:{revision:'fixture-revision',video_count:1,organization_count:1,protected_count:2}});
    if(route.request().method()==='POST')return route.fulfill({json:{job_id:'delete-job'}});
    return route.fulfill({json:{status:'completed',completed:2,failed:0,items:[]}});
  });
  await page.goto('/');
  await expect.poll(()=>page.evaluate(async()=>{const {uploadQueue}=await import('/src/uploadQueue.ts');return uploadQueue.currentAccount})).toContain('|admin');
  await expect.poll(()=>page.evaluate(()=>document.querySelector('.mobile-top-avatar,.topbar .avatar')?.textContent)).toContain('N');
  await page.evaluate(async()=>{const {openMediaDeletion}=await import('/src/components/MediaDeletionDialog.tsx');openMediaDeletion([{kind:'collection',id:'c'}],()=>{})});
  const dialog=page.getByRole('dialog',{name:'删除媒体或组织关系'});await expect(dialog).toBeVisible();
  for(const checkbox of await dialog.getByRole('checkbox').all())await expect(checkbox).not.toBeChecked();
  await dialog.getByText('同时删除合集或分组内的专属视频；共享视频保留').click();
  await dialog.getByRole('button',{name:'预览影响范围'}).click();
  await expect(dialog.getByRole('status')).toContainText('保护 2 个共享视频');
  expect(writes).toHaveLength(1);expect(writes[0].body.delete_source).toBe(false);
  await mkdir('../dist/client-transfer-review',{recursive:true});await page.screenshot({path:`../dist/client-transfer-review/deletion-${width}.png`});
  await dialog.getByRole('button',{name:'确认删除'}).click();
  await expect(dialog.getByRole('status')).toContainText('已完成 2 项');
  expect(writes[1].body.revision).toBe('fixture-revision');
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
});
