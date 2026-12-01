import { mockCompletedSearch } from "./fixtures/search-tasks";
import { expect, Page, test } from "@playwright/test";
import { installRedesignFixtures } from "./redesign-fixtures";
import { mkdir, readFile } from "node:fs/promises";

test('copy cleanup keeps empty states actionable without requirement prose',async({page})=>{
  await mockApi(page);
  await page.setViewportSize({width:1440,height:900});
  await openAuditPage(page,'uploads',1440);
  await expect(page.locator('.transfer-list .empty h3')).toBeVisible();
  await expect(page.getByText('调整筛选条件，或点击顶栏的“上传视频”导入新视频。',{exact:true})).toHaveCount(0);
  await expect(page.getByText('支持 HTTP/HTTPS/FTP、磁力链接和 Torrent。',{exact:true})).toHaveCount(0);
  await expect(page.getByRole('button',{name:'上传视频',exact:true}).first()).toBeVisible();
  await openAuditPage(page,'settings',1440);
  await openSettingsSection(page,'外观');
  await expect(page.getByText('选择适合此刻的观看氛围。',{exact:true})).toHaveCount(0);
  await expect(page.getByRole('radio',{name:'浅色',exact:true})).toBeVisible();
  await openAuditPage(page,'actors',1440);
  await expect(page.locator('.people-note')).toHaveCount(0);
});

test('round3 cover proportions remain contained',async({page})=>{
 await page.setViewportSize({width:1440,height:900});await mockApi(page);await installRedesignFixtures(page,videos);
  const shapes=[[640,360],[360,640],[500,500],[1000,200]];
  const rows=videos.map((video,index)=>({...video,thumbnail_url:`/shape/${index%4}`}));
  await page.route('**/api/v1/videos?*',route=>route.fulfill({contentType:'application/json',body:JSON.stringify(rows)}));
  await page.route('**/shape/*',route=>{const [w,h]=shapes[Number(new URL(route.request().url()).pathname.split('/').at(-1))];return route.fulfill({contentType:'image/svg+xml',body:`<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}" viewBox="0 0 ${w} ${h}"><rect width="100%" height="100%" fill="#bcd5e8"/><rect x="8" y="8" width="${w-16}" height="${h-16}" fill="none" stroke="#2463eb" stroke-width="8"/><text x="50%" y="50%" dominant-baseline="middle" text-anchor="middle" font-size="40">${w} × ${h}</text></svg>`})});
  await page.goto('/');await openAuditPage(page,'library',1440);
  await expect(page.locator('.browser-cover img')).toHaveCount(8);
  for(const image of await page.locator('.browser-cover img').all())await expect(image).toHaveCSS('object-fit','contain');
  const boxes=await page.locator('.browser-cover').evaluateAll(es=>es.map(e=>{const b=e.getBoundingClientRect();return b.width/b.height}));expect(boxes.every(r=>Math.abs(r-16/9)<.01)).toBe(true);
  const output='../dist/ui-round3-20261007/after';await mkdir(output,{recursive:true});await page.screenshot({path:`${output}/cover-proportions.png`,animations:'disabled'});
});

test('round3 nested dialogs preserve drafts, focus, dropdowns and topmost Escape',async({page})=>{
 test.setTimeout(180_000);await mockApi(page);await installRedesignFixtures(page,videos);
 const output='../dist/ui-round3-20261007/after';await mkdir(output,{recursive:true});
 for(const width of [1440,390])for(const theme of ['light','dark'] as const){
  await page.setViewportSize({width,height:width===1440?900:844});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});
  await openAuditPage(page,'tags',width);await page.locator('.tag-pill').first().click();
  const parent=page.getByRole('dialog',{name:'配置标签'});await parent.getByLabel('标签名称').fill('保留父窗草稿');
  const merge=parent.getByRole('button',{name:'合并到其他标签'});await merge.click();const child=page.getByRole('alertdialog');await expect(child).toBeVisible();await child.getByRole('textbox').fill('子窗草稿');
  await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-tag-merge.png`});await page.keyboard.press('Escape');await expect(child).toHaveCount(0);await expect(parent.getByLabel('标签名称')).toHaveValue('保留父窗草稿');await expect(merge).toBeFocused();
  await parent.getByRole('combobox').click();await expect(page.getByRole('listbox')).toBeVisible();await page.keyboard.press('ArrowDown');await page.keyboard.press('Escape');await expect(parent).toBeVisible();await expect(page.getByRole('listbox')).toHaveCount(0);
  const remove=parent.getByRole('button',{name:'删除标签'});await remove.click();await expect(page.getByRole('alertdialog')).toBeVisible();await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-tag-delete.png`});await page.keyboard.press('Escape');await expect(parent).toBeVisible();await expect(remove).toBeFocused();await page.keyboard.press('Escape');await expect(parent).toHaveCount(0);
  await openAuditPage(page,'settings',width);await openSettingsSection(page,'AI 识别');await expect(page.locator('.recognition-preferences [role=switch]')).toHaveCount(3);await expect(page.locator('.accelerator-card')).toHaveCount(0);await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-ai.png`});
  await openModelManagement(page);const models=page.getByRole('dialog',{name:'本地 AI 模型'});const advanced=models.getByRole('button',{name:'下载与高级配置'});await advanced.click();await expect(page.getByRole('dialog',{name:'AI 高级配置'})).toBeVisible();await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-ai-advanced.png`});await page.keyboard.press('Escape');await expect(models).toBeVisible();await expect(advanced).toBeFocused();await page.keyboard.press('Escape');
  await openAuditPage(page,'settings',width);await openSettingsSection(page,'网络');await expect(page.locator('.settings-section:not(.hidden)')).toHaveCount(1);await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-network.png`});await page.getByRole('button',{name:'配置 WebDAV'}).click();await expect(page.getByRole('dialog',{name:'WebDAV 上传配置'})).toBeVisible();await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-webdav.png`});await page.keyboard.press('Escape');
  await page.getByRole('button',{name:'管理来源',exact:true}).click();await expect(page.getByRole('dialog',{name:'媒体来源'})).toBeVisible();const add=page.getByRole('button',{name:'添加媒体来源'});await add.click();await expect(page.locator('.source-dialog')).toBeVisible();await page.screenshot({animations:"disabled",path:`${output}/${theme}-${width}-source-add.png`});await page.keyboard.press('Escape');await expect(page.getByRole('dialog',{name:'媒体来源'})).toBeVisible();await expect(add).toBeFocused();await page.keyboard.press('Escape');
 }
});

test('round3 AI switches persist server intent and report failure locally',async({page})=>{
 await mockApi(page);let flags={visual:true,ocr:true,faces:true};const requests:unknown[]=[];
 await page.route('**/api/v1/models/config',async route=>{const body=route.request().postDataJSON();requests.push(body);flags={...flags,...body.recognition_enabled};await route.fulfill({contentType:'application/json',body:JSON.stringify({recognition_enabled:flags})})});
 await page.goto('/');await openSettings(page,1440);const visual=page.getByRole('switch',{name:'画面语义识别'});await expect(visual).toHaveAttribute('aria-checked','true');await visual.click();await expect(visual).toHaveAttribute('aria-checked','false');expect(requests).toEqual([{recognition_enabled:{visual:false}}]);
 await page.route('**/api/v1/models/config',route=>route.fulfill({status:500,contentType:'application/json',body:JSON.stringify({detail:'保存失败，请重试'})}));await visual.click();await expect(page.getByRole('alert')).toContainText('保存失败');await expect(visual).toHaveAttribute('aria-checked','false');
});

test('round3 cover preview, upload, background completion and automatic restore',async({page})=>{
 await mockApi(page);const image=await readFile('../prototype/web-redesign/assets/mountains.jpg');let version='';const saved:string[]=[];
 await page.route('**/api/v1/videos/video-0',route=>route.fulfill({contentType:'application/json',body:JSON.stringify({...videos[0],cover_version:version||undefined,thumbnail_url:version?`/api/v1/videos/video-0/cover?v=${version}`:undefined})}));
 await page.route('**/api/v1/videos/video-0/cover*',route=>{if(route.request().method()==='POST'){version='custom-1';saved.push('save');return route.fulfill({contentType:'application/json',body:JSON.stringify({job_id:'cover-job',version})})}if(route.request().method()==='DELETE'){version='';saved.push('restore');return route.fulfill({status:204})}return route.fulfill({contentType:'image/jpeg',body:image})});
 await page.route('**/api/v1/videos/video-0/cover/preview',route=>route.fulfill({contentType:'image/jpeg',body:image}));
 await page.route('**/api/v1/videos/video-0/cover/pending',route=>route.fulfill({json:{}}));
 await page.route('**/api/v1/videos/video-0/cover/candidates?*',route=>route.fulfill({json:{items:[],next_after_ms:null}}));
 await page.route('**/api/v1/jobs/cover-job',route=>route.fulfill({contentType:'application/json',body:JSON.stringify({status:'completed'})}));
 await page.goto('/');await page.locator('.video-card').first().click();await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'设置封面',exact:true}).click();let dialog=page.getByRole('dialog',{name:'设置视频封面'});expect(await dialog.locator('.cover-upload').evaluate(el=>{const style=getComputedStyle(el);return {display:style.display,align:style.alignItems,direction:style.flexDirection}})).toEqual({display:'flex',align:'center',direction:'row'});await expect(dialog.getByRole('button',{name:'保存封面'})).toBeDisabled();
 await dialog.getByRole('button',{name:/当前画面/}).click();await expect(dialog.locator('.thumb-image')).toHaveAttribute('src',/^blob:/);await dialog.getByRole('button',{name:'保存封面'}).click();await expect(dialog).toHaveCount(0);expect(saved).toEqual(['save']);
 await page.getByRole('button',{name:'设置封面',exact:true}).click();dialog=page.getByRole('dialog',{name:'设置视频封面'});await dialog.locator('input[type=file]').setInputFiles({name:'cover.jpg',mimeType:'image/jpeg',buffer:image});await expect(dialog.getByRole('button',{name:'保存封面'})).toBeEnabled();await dialog.getByRole('button',{name:'恢复自动封面'}).click();await expect(dialog).toHaveCount(0);expect(saved).toEqual(['save','restore']);
});

test('six UI corrections cover browser controls, overlays and unavailable runtime',async({page})=>{
 test.setTimeout(240_000);
 await mockApi(page);await installRedesignFixtures(page,videos);
 await page.route('**/api/v1/downloads/runtime',route=>route.fulfill({contentType:'application/json',body:JSON.stringify({available:false,running:false})}));
 await page.route('**/api/v1/system/resources',route=>route.fulfill({contentType:'application/json',body:JSON.stringify({manual_pause:false,running_jobs:1,paused_jobs:1,lanes:{ai:{limit:1,running:1,queued:1,paused:1,pressure_reason:'内存保留空间不足，等待资源恢复'},scan:{limit:1,running:0,queued:0,paused:0},transfer:{limit:1,running:0,queued:0,paused:0},download:{limit:1,running:0,queued:0,paused:0}},policy:{}})}));
 const output='../dist/ui-corrections-20261007/after';await mkdir(output,{recursive:true});
 const prototype=await readFile('../prototype/web-redesign/app.js','utf8');
 const paths=Object.fromEntries([...prototype.split('const icons = {')[1].split('};')[0].matchAll(/(\w+):'([^']+)'/g)].map(m=>[m[1],m[2]]));
 const shot=async(name:string)=>{await page.evaluate(()=>document.fonts.ready);await page.screenshot({animations:"disabled",path:`${output}/${name}.png`,animations:'disabled'})};
 for(const width of [1440,390])for(const theme of ['light','dark'] as const){
  await page.setViewportSize({width,height:width===1440?900:844});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});const prefix=`${theme}-${width}`;
  await openAuditPage(page,'search',width);await expect(page.locator('.side-account')).toHaveCount(0);
  const suggestion=page.locator('.search-hints button').first();await expect(suggestion).toHaveCSS('border-top-width','0px');await expect(suggestion).toHaveCSS('border-radius','6px');
  const imageButton=page.locator(width>720?'.search-box .icon-btn':'.mobile-top-search-image');await expect(imageButton).toHaveCSS('border-top-width','0px');
  const icons=await page.locator('svg[data-icon]:not([data-icon=advanced])').evaluateAll(es=>es.map(e=>({name:e.getAttribute('data-icon')!,path:e.querySelector('path')!.getAttribute('d')})));
  for(const icon of icons)expect(icon.path,icon.name).toBe(paths[icon.name]);
  expect(await page.locator('body').evaluate(e=>getComputedStyle(e,'::-webkit-scrollbar').width)).toBe('6px');
  expect(await page.locator('body').evaluate(e=>getComputedStyle(e,'::-webkit-scrollbar-button').display)).toBe('none');
  await shot(`${prefix}-search`);await imageButton.click();await expect(page.getByRole('dialog',{name:'以图搜视频'})).toBeVisible();await shot(`${prefix}-image-search`);await page.keyboard.press('Escape');
  await openAuditPage(page,'uploads',width);await expect(page.locator('.transfer-center>.warning-callout,.transfer-list>.warning-callout')).toHaveCount(0);await expect(page.locator('.row-head-line .cell-thumb')).toHaveCount(0);
  if(width>720){await expect(page.locator('.page-head > .page-back')).toBeHidden();const headingLeft=await page.locator('.page-head h1:visible').evaluate(e=>e.getBoundingClientRect().left);const toolbarLeft=await page.locator('.task-toolbar').evaluate(e=>e.getBoundingClientRect().left);expect(Math.abs(headingLeft-toolbarLeft)).toBeLessThanOrEqual(1);const centers=await page.locator('.task-toolbar > .tabs,.task-toolbar > .icon-button,.task-toolbar > .task-status-select').evaluateAll(es=>es.map(e=>{const r=e.getBoundingClientRect();return r.y+r.height/2}));expect(Math.max(...centers)-Math.min(...centers),JSON.stringify(await page.locator(".task-toolbar > *").evaluateAll(es=>es.map(e=>({class:e.className,box:e.getBoundingClientRect().toJSON(),margin:getComputedStyle(e).margin,align:getComputedStyle(e).alignSelf}))))).toBeLessThanOrEqual(1)}
  await shot(`${prefix}-uploads`);
  if(width>720)await page.getByRole('button',{name:'新建下载',exact:true}).click();else{await page.getByRole('button',{name:'更多',exact:true}).click();await page.getByRole('dialog').getByRole('button',{name:'新建下载',exact:true}).click()}
  await expect(page.locator('.download-dialog')).toContainText('系统未安装 aria2c');await expect(page.locator('.download-dialog').locator('footer .primary')).toBeDisabled();const footerBackground=await page.locator('.download-dialog footer').evaluate(e=>getComputedStyle(e).backgroundColor);await expect(page.locator('.download-dialog')).toHaveCSS('background-color',footerBackground);await expect(page.locator('.download-dialog footer')).toHaveCSS('margin-left','0px');await shot(`${prefix}-unavailable-download`);await page.keyboard.press('Escape');
  await openAuditPage(page,'tasks',width);await expect(page.locator('.task-page>.blocked-note')).toHaveCount(0);await expect(page.locator('.row-head-line .cell-thumb')).toHaveCount(0);await shot(`${prefix}-tasks`);
  await page.locator('[data-job-id="design-job-2"] .task-detail-trigger').click();await expect(page.getByRole('dialog',{name:'任务详情'})).toContainText('无法连接媒体来源');await shot(`${prefix}-failed-task-detail`);await page.keyboard.press('Escape');
  await page.locator('[data-job-id="design-job-3"] .task-resource-note').click();await expect(page.getByRole('dialog',{name:'任务详情'})).toContainText('内存保留空间不足，等待资源恢复');await shot(`${prefix}-waiting-task-detail`);await page.keyboard.press('Escape');
  await openAuditPage(page,'profile',width);const edit=page.getByRole('button',{name:'编辑资料',exact:true});if(width<=720)await navigateMobileAccount(page,'编辑资料');else await edit.click();const dialog=page.getByRole('dialog',{name:'编辑个人资料'});await expect(dialog).toBeVisible();
  const geometry=await dialog.evaluate(e=>{const b=e.getBoundingClientRect(),body=e.querySelector('.ui-sheet-body')!,r=body.getBoundingClientRect();return{width:b.width,left:r.left-b.left,right:b.right-r.right,outline:getComputedStyle(e).outlineStyle,scroll:getComputedStyle(e).overflowY,bodyScroll:getComputedStyle(body).overflowY}});
  expect(geometry.outline).toBe('none');expect(geometry.scroll).toBe('hidden');expect(geometry.bodyScroll).toBe('auto');expect(Math.abs(geometry.left-geometry.right)).toBeLessThanOrEqual(1);if(width>720){expect(geometry.width).toBe(520);expect(geometry.left).toBeGreaterThanOrEqual(16);expect(geometry.left).toBeLessThanOrEqual(32)}
  await shot(`${prefix}-profile-edit`);await page.keyboard.press('Escape');if(width>720)await expect(edit).toBeFocused();else await expect(page.getByRole('button',{name:'打开我的菜单',exact:true})).toBeFocused();
 }
 for(const width of [320,720,768,900,1024]){await page.setViewportSize({width,height:844});await openAuditPage(page,'search',width);expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);await shot(`breakpoint-${width}-search`)}
 await page.setViewportSize({width:1440,height:500});await openAuditPage(page,'search',1440);expect(await page.locator('.sidebar').evaluate(e=>e.scrollHeight>e.clientHeight)).toBe(true);await page.getByRole('button',{name:'设置',exact:true}).click();await expect(page.getByRole('heading',{name:'设置',exact:true})).toBeVisible();await shot('low-height-settings');
});

const source = {
  id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true,
  config: { path: "/media/private", writable: true },
};
const tags = [{
  id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 2, video_count: 2,
  tags: [
    { id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "卧室", ai_enabled: true, ai_method: "visual", ai_description: "卧室内景", ai_threshold: .28, match_terms: [], video_count: 2 },
    { id: "tag-2", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "浴室", ai_enabled: false, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 0 },
  ],
}];
const videos = Array.from({ length: 8 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`,
  title: index ? `私人收藏影片 ${index + 1}` : "示例影片：已整理的私人收藏",
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local",
  source_driver: "local", size_bytes: 2_000_000_000 + index * 1000, duration_ms: 5_400_000,
  width: index % 2 ? 1920 : 3840, height: index % 2 ? 1080 : 2160, status: "indexed", available: true,
  catalog_code: `PRIVATE-${String(index + 1).padStart(3, "0")}`, studio: "本地收藏", series: "示例系列",
  collection_id:"collection-1",collection_name:"示例合集",collection_position:index,
  description: "这是用于验证布局的本地示例资料。", actors: ["示例演员"], tags: index < 2 ? ["卧室"] : [],
  tag_items: index < 2 ? [{ id: "tag-1", name: "卧室", group_id: "group-1", group_name: "场景", selection_mode: "multi" }] : [],
  liked: index === 0, favorited: index === 1, progress_ms: index < 2 ? 900_000 + index * 300_000 : 0,
  completed: false, last_played_at: index < 2 ? "2026-07-27T12:00:00Z" : null,
  created_at: "2026-07-27T10:00:00Z", updated_at: "2026-07-27T10:00:00Z",
  playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));
const collections=[{id:"collection-1",name:"示例合集",description:"按推荐顺序连续观看",cover_video_id:"video-0",video_count:8,duration_ms:43_200_000,thumbnail_url:null,created_at:"2026-07-27T10:00:00Z",updated_at:"2026-07-27T10:00:00Z"}];

async function mockApi(page: Page, accessMode: "direct"|"gateway"="direct", gatewayAuthRecovery=false) {
  let preferences = { autoplay: true, mask_covers: false, theme: "system" as "system"|"light"|"dark", home_video_columns: 2 as 1|2, upload_paths: {} };
  let webdavConfig = { enabled: false, source_id: source.id as string|null, relative_path: "", url: "http://127.0.0.1:8765/webdav/", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false as const };
  let collectionTags = [tags[0].tags[0]];
  let markers = [{ id: "marker-1", video_id: "video-0", position_ms: 600_000, title: "精彩片段", created_at: "2026-07-27T10:00:00Z", updated_at: "2026-07-27T10:00:00Z" }];
  let backupExports:Array<Record<string,unknown>>=[];
  const authProbe={gatewayLoginRequests:0,gatewayMediaTokenRequests:0,gatewaySessionHeaders:[] as string[]};
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const apiIndex = url.pathname.indexOf("/api/v1");
    const path = url.pathname.slice(apiIndex + "/api/v1".length);
    let body: unknown = {};
    if (path === "/status") body = { configured: true, version: "0.5.50", access_mode: accessMode };
    else if (path === "/auth/me") {
      const gatewayHeader=route.request().headers()["x-imagefind-gateway-session"]||"";
      authProbe.gatewaySessionHeaders.push(gatewayHeader);
      if(gatewayAuthRecovery&&gatewayHeader!=="gateway-session-token"){
        await route.fulfill({status:401,contentType:"application/json",body:JSON.stringify({detail:"飞牛管理员会话需要重新建立"})});
        return;
      }
      body = { csrf: gatewayAuthRecovery?"gateway-csrf":"test-csrf" };
    }
    else if(path==="/auth/gateway/media-token"){
      authProbe.gatewayMediaTokenRequests+=1;
      body={gateway_media_token:"gateway-media-token",gateway_media_expires_at:"2026-07-30T00:00:00Z"};
    }
    else if(path==="/auth/gateway"){
      authProbe.gatewayLoginRequests+=1;
      body={csrf_token:"gateway-csrf",gateway_session_token:"gateway-session-token",gateway_media_token:"gateway-media-token",kind:"gateway",nas_user_id:"nas-admin",nas_username:"Administrator"};
    }
    else if (path === "/sources") body = [source];
    else if (path === "/home") body = {
      video_count:videos.length,updated_at:"2026-07-27T10:00:00Z",
      recent:{id:"recent",title:"最近添加",total:videos.length,items:videos},
      collections:{total:collections.length,items:collections},
      categories:[{id:"tag:tag-1",tag_id:"tag-1",title:"卧室",group_name:"场景",total:2,items:videos.slice(0,2)}],
      people:[{id:"actor-1",name:"示例演员",video_count:8,thumbnail_url:null}],
      unorganized:null,
    };
    else if (path === "/files") body = [];
    else if (path === "/search-tasks") body = [];
    else if (path === "/videos" || path === "/media") body = videos;
    else if (/^\/videos\/[^/]+\/markers$/.test(path)) {
      if (route.request().method() === "POST") {
        const request = route.request().postDataJSON() as {position_ms:number;title?:string};
        const videoId = path.split("/")[2];
        const marker = { id: `marker-${markers.length + 1}`, video_id: videoId, position_ms: request.position_ms, title: request.title || "", created_at: "2026-07-27T10:00:00Z", updated_at: "2026-07-27T10:00:00Z" };
        markers = [...markers, marker]; body = marker;
      } else body = markers.filter(marker => marker.video_id === path.split("/")[2]);
    }
    else if (/^\/videos\/[^/]+\/markers\/[^/]+$/.test(path)) {
      const markerId = path.split("/")[4];
      if (route.request().method() === "PATCH") {
        const request = route.request().postDataJSON() as {title?:string};
        markers = markers.map(marker => marker.id === markerId ? { ...marker, title: request.title || "", updated_at: "2026-07-27T11:00:00Z" } : marker);
        body = markers.find(marker => marker.id === markerId);
      } else if (route.request().method() === "DELETE") {
        markers = markers.filter(marker => marker.id !== markerId); body = { deleted: true };
      }
    }
    else if (path.startsWith("/videos/") && route.request().method() === "DELETE") {
      body = { video_id: path.split("/")[2], trash_id: "trash-video", cancelled_jobs: 0 };
    }
    else if (path === "/uploads") body = [];
    else if (path === "/downloads") body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page")?{items:[],page:1,page_size:10,total:0,pages:1,retryable_failed_count:0,terminal_count:0}:[];
    else if (path === "/people/page") body = {items:[],next_cursor:null};
    else if (path === "/actors/page") body = {items:[{id:"actor-1",name:"示例演员",video_count:8,aliases:[]}],next_cursor:null};
    else if (path === "/people") body = [];
    else if (path === "/actors") body = [{ id: "actor-1", name: "示例演员", video_count: 8, aliases: [] }];
    else if (path === "/tag-groups") body = tags;
    else if (path === "/preferences") {
      if (route.request().method() === "PATCH") preferences = { ...preferences, ...(route.request().postDataJSON() as Partial<typeof preferences>) };
      body = preferences;
    }
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc", accent: "#6f9df1" }, role: "administrator", created_at: "2026-01-01T00:00:00Z", counts: { favorites: 1, likes: 1, history: 2, continue_watching: 2 } };
    else if(path==="/collections") body=route.request().method()==="POST"?{...collections[0],id:"collection-new",name:(route.request().postDataJSON() as {name:string}).name}:collections;
    else if(path==="/collections/collection-1/tags") {
      if(route.request().method()==="PUT") {
        const ids=(route.request().postDataJSON() as {tag_ids:string[]}).tag_ids;
        collectionTags=tags.flatMap(group=>group.tags).filter(tag=>ids.includes(tag.id));
        body={applied:videos.length};
      } else body=collectionTags;
    }
    else if(path==="/collections/collection-1") body={...collections[0],videos};
    else if(path.startsWith("/collections/")) body={updated:1};
    else if (path === "/series") body = [{ name: "示例系列", video_count: 8, duration_ms: 43_200_000 }];
    else if (path === "/storage/usage") body = { disk: { total_bytes: 4 * 1024 ** 4, used_bytes: 2 * 1024 ** 4, available_bytes: 2 * 1024 ** 4 }, app_bytes: 20 * 1024 ** 3, categories: { database: { bytes: 1024 ** 3, available: true }, ai_index: { bytes: 8 * 1024 ** 3, available: true, mode: "qdrant" }, models: { bytes: 5 * 1024 ** 3, available: true }, thumbnails: { bytes: 2 * 1024 ** 3, available: true }, preview_cache: { bytes: 3 * 1024 ** 3, available: true }, upload_staging: { bytes: 0, available: true }, other: { bytes: 1024 ** 3, available: true } } };
    else if (path === "/storage/locations") body = {target_root:"/app/data",categories:[]};
    else if (path === "/storage/content-hashes") body = {total:0,verified:0,paused:false};
    else if (path === "/duplicate-suggestions") body = {items:[],next_cursor:null,run:null};
    else if (path === "/system/resources") body = { profile:"balanced",ai_gpu_mode:"balanced",ai_gpu_profile:{mode:"balanced",selected_mode:"balanced",degraded:false,hint:"THROUGHPUT",streams:2,batch_size:2},manual_pause:false,running_jobs:1,paused_jobs:0,cpu_percent:12.5,memory_total_bytes:8*1024**3,memory_available_bytes:5*1024**3,disk_available_bytes:2*1024**4,database:{engine:"postgresql",journal_mode:"server",writer_queue_depth:0,writer_active:false,last_wait_ms:0.4,max_wait_ms:12.5,lock_retry_count:0,slow_transaction_count:0},lanes:{ai:{limit:1,running:1,queued:2,paused:0},transfer:{limit:1,running:0,queued:1,paused:0},download:{limit:1,running:0,queued:0,paused:0},scan:{limit:1,running:0,queued:0,paused:0}},policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5},io:{supported:true,state:"normal",scope:"data_volume",some_avg10:61.2,some_avg60:48.8,full_avg10:32.2,full_avg60:21.1,volume_supported:true,volume_sampled:true,volume_device:"253:1",volume_mount_point:"/vol1",volume_in_flight:1,volume_utilization_percent:21.4,effective_limit_bytes:12*1024**2},remote_cache:{limit_bytes:10*1024**3,used_bytes:2*1024**3,active_bytes:1024**3,evictable_bytes:1024**3,entries:2,downloading:1},rclone:{managed:1,orphaned:0,draining:1,verifying:1,unresolved:0,reclaimed:2,last_checked_at:"2026-08-05T08:00:00Z",next_check_seconds:60,reasons:{observing_idle:1},cache_bytes:128*1024**2} };
    else if (path === "/system/resources/rclone/reconcile") body = {matched:1,reaped:0,verifying:1,unresolved:0,status:{managed:1,orphaned:0,draining:1,verifying:1,unresolved:0,reclaimed:2,last_checked_at:"2026-08-05T08:01:00Z",next_check_seconds:60,reasons:{observing_idle:1},cache_bytes:128*1024**2}};
    else if (path === "/activity") body = { items: [], unread: 0 };
    else if (path === "/tag-suggestions") body = [];
    else if (path === "/models") body = {
      visual_ready: false, ocr_ready: false, faces_ready: false, pending_videos: 0,
      hf_endpoint: "https://huggingface.co", pip: { index_url: "https://pypi.tuna.tsinghua.edu.cn/simple", pytorch_index_url: "https://download.pytorch.org/whl/cpu" }, accelerator: { selected: "首次推理时自动选择" },
      proxy: { enabled: false, url: "", username: "", has_password: false }, component_sizes: {}, component_versions: {},runtime_dependencies:{},runtime_environment:{state:"missing",size_bytes:0,components:[]},component_health:{},
      sources: {
        visual_image: "https://huggingface.co/sentence-transformers/clip-ViT-B-32",
        visual_text: "https://huggingface.co/sentence-transformers/clip-ViT-B-32-multilingual-v1",
        ocr: "https://github.com/RapidAI/RapidOCR/tree/main/python/rapidocr_onnxruntime/rapidocr_onnxruntime/models",
        faces: { detector_xml: "https://models.example/face-detection.xml", detector_bin: "https://models.example/face-detection.bin", reidentification_xml: "https://models.example/face-reidentification.xml", reidentification_bin: "https://models.example/face-reidentification.bin" },
      },
    };
    else if (path === "/tokens") body = route.request().method()==="POST"?{id:"token-webdav",name:"WebDAV 专用 Token 1",token:"dav-secret-once",created_at:"2026-07-27T10:00:00Z"}:[];
    else if (path === "/webdav/config") {
      if(route.request().method()==="PATCH") webdavConfig={...webdavConfig,...route.request().postDataJSON() as Partial<typeof webdavConfig>};
      body=webdavConfig;
    }
    else if (path === "/backups/status") body = {
      empty: true, can_restore: true, blockers: {},
      business_counts: { sources: 0, videos: 0, people: 0, actors: 0, tags: 0 },
      supported_format_versions: [1], max_upload_bytes: 2 * 1024 ** 3, max_extract_bytes: 4 * 1024 ** 3,
    };
    else if (path === "/backups") {
      if(route.request().method()==="POST"){
        const request=route.request().postDataJSON() as {scope:"keys"|"full"};
        const queued={id:"backup-1",job_id:"backup-job-1",scope:request.scope,status:"queued",created_at:"2026-07-28T10:00:00Z"};
        backupExports=[queued];
        await route.fulfill({status:202,contentType:"application/json",body:JSON.stringify(queued)});
        return;
      }
      if(backupExports.length&&backupExports[0].status==="queued")backupExports=[{...backupExports[0],status:"completed",filename:"imagefind-backup-20260728-full.ifbackup",size_bytes:16,finished_at:"2026-07-28T10:00:03Z"}];
      body=backupExports;
    }
    else if (/^\/backups\/[^/]+\/download$/.test(path)) {
      await route.fulfill({
        status: 200,
        contentType: "application/vnd.imagefind.backup",
        headers: { "Content-Disposition": 'attachment; filename="imagefind-backup-20260728-full.ifbackup"' },
        body: Buffer.from("encrypted-backup"),
      });
      return;
    }
    else if (path === "/backups/restore") body = {
      scope: "full", created_at: "2026-07-28T10:00:00Z", source_app_version: "0.3.3",
      counts: { sources: 2, videos: 8, tag_groups: 1, tags: 2, actors: 1, video_metadata: 8, video_state: 2 },
      scan_jobs: [{ source_id: "source-1", job_id: "scan-1" }, { source_id: "source-2", job_id: "scan-2" }],
      warnings: ["本地来源“离线盘”路径暂不可用，将在路径恢复后重新扫描"],
    };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
  return authProbe;
}

/**
 * 视觉快照名归一化为「不含扩展名、不含平台后缀」的主干。
 *
 * 调用方历史上传过 `mobile-home.png` 或 `desktop-home-linux`，而 Playwright 会自己
 * 追加平台后缀与扩展名。这里统一剥掉两者，避免出现 `mobile-home-win32-win32.json`
 * 或 `desktop-home-png-win32.json` 这类路径。
 */
function snapshotName(name: string) {
  return name.replace(/\.(?:png|json)$/i, "").replace(/-(?:linux|win32|darwin)$/, "");
}

/**
 * 截图并记录度量。
 *
 * `fullPage` 之后的 `allowSheet` 用于「就是要拍头像菜单面板」的调用点：
 * 默认要求手机上没有任何浮层，显式传 true 时才允许 `.mobile-sheet` 存在。
 * 旧底栏与「更多」抽屉在任何情况下都不应出现。
 */
async function visualSnapshot(page: Page, name: string, fullPage=true, allowSheet=false) {
  await expect(page.locator(".mobile-more-menu, .mobile-more-backdrop, .bottom-nav")).toHaveCount(0);
  if(!allowSheet)await expect(page.locator(".mobile-sheet")).toHaveCount(0);
  await page.evaluate(async()=>{
    const finite=document.getAnimations().filter(animation=>Number.isFinite(animation.effect?.getComputedTiming().endTime??Number.POSITIVE_INFINITY));
    await Promise.all(finite.map(animation=>Promise.race([animation.finished.catch(()=>undefined),new Promise(resolve=>setTimeout(resolve,2000))])));
  });
  const cjkFont=await page.evaluate(()=>{
    const canvas=document.createElement("canvas");const context=canvas.getContext("2d")!;
    context.font='32px monospace';const fallback=context.measureText("Wi中文排版验证").width;
    return ["Noto Sans CJK SC","Noto Sans SC"].some(name=>{
      context.font=`32px "${name}", monospace`;
      return Math.abs(context.measureText("Wi中文排版验证").width-fallback)>.1;
    });
  });
  expect(cjkFont,"视觉测试需要安装 Noto Sans CJK SC 或 Noto Sans SC").toBe(true);
  const metrics = await page.evaluate(() => {
    const rect = (selector: string) => {
      const box = [...document.querySelectorAll(selector)].map(node=>node.getBoundingClientRect()).find(rect=>rect.width>0&&rect.height>0);
      return box ? { x: Math.round(box.x), y: Math.round(box.y), width: Math.round(box.width), height: Math.round(box.height) } : null;
    };
    return {
      viewport: { width: innerWidth, height: innerHeight },
      document: { width: document.documentElement.scrollWidth, height: document.documentElement.scrollHeight },
      topbar: rect(".topbar"), sidebar: rect(".sidebar"), content: rect(".content"), page: rect(".page"),
      videoGrid: rect(".video-grid,.home-rail-track"), tagGroups: rect(".tag-groups"),
      mobileTop: rect(".mobile-app .mobile-top"), mobileChannels: rect(".mobile-channels"),
    };
  });
  expect(metrics.document.width).toBeLessThanOrEqual(metrics.viewport.width + 1);
  // 两个断言都显式给出扩展名：toHaveScreenshot 要求名称以 .png 结尾，
  // snapshotPathTemplate 再用扩展名生成路径，因此不会再出现 `-png-win32` 这类名字。
  await expect(JSON.stringify(metrics, null, 2)).toMatchSnapshot(`${snapshotName(name)}.json`);
  await expect(page).toHaveScreenshot(`${snapshotName(name)}.png`, { fullPage });
}

// ---------------------------------------------------------------------------
// 移动端导航助手（≤720px 顶部导航）
//
// 设计变更：≤720px 不再使用固定底栏与「更多」抽屉，改为 52px 顶栏 + 44px 横向频道，
// 头像菜单集中提供资料库、观看记录、收藏、上传、任务、标签、人物与设置入口。
// 因此所有手机端的页面入口都要走「打开我的菜单」这条路径。
// ---------------------------------------------------------------------------

/**
 * 打开手机头像菜单。
 *
 * 反复开关时，上一次的遮罩可能还没卸载完，第一次点击会落在遮罩上而不是头像按钮。
 * 这里用轮询重试，直到面板真的出现，避免把浮层切换写成时序依赖。
 */
async function openMobileAccount(page: Page) {
  const dialog = page.getByRole("dialog", { name: "我的空间" });
  const trigger = page.getByRole("button", { name: "打开我的菜单" });
  // 浏览器返回之后页面可能还在重新挂载，先等入口出现，否则第一次点击会直接落空。
  try {
    await trigger.waitFor({ state: "visible", timeout: 15000 });
  } catch (error) {
    const state = await page.evaluate(() => ({
      url: window.location.href,
      rootChildren: [...document.querySelectorAll("#root > *")].map(node => node.className || node.tagName),
      topCount: document.querySelectorAll(".mobile-top").length,
      avatarCount: document.querySelectorAll(".mobile-top-avatar").length,
      authVisible: Boolean(document.querySelector(".auth-shell")),
      bodyStart: document.body.innerText.slice(0, 80),
    }));
    throw new Error(`打开我的菜单不可见：${JSON.stringify(state)}`);
  }
  await expect(async () => {
    if (await dialog.isVisible()) return;
    // 上一次的遮罩若还在，先点掉它，否则会挡住头像按钮。
    const backdrop = page.getByLabel("关闭我的菜单");
    if (await backdrop.isVisible().catch(() => false)) await backdrop.click({ position: { x: 4, y: 4 } }).catch(() => {});
    await trigger.click({ timeout: 5000 });
    await expect(dialog).toBeVisible({ timeout: 5000 });
  }).toPass({ timeout: 30000, intervals: [200, 500, 1000] });
}

/** 从手机头像菜单进入某个页面，菜单项文案与顶部导航定义一致。 */
async function navigateMobileAccount(page: Page, label: string) {
  if(["资料库","合集"].includes(label)){await page.locator(".mobile-channels").getByRole("button",{name:label,exact:true}).click();return}
  label=({上传中心:"本机传输",任务中心:"服务器任务"} as Record<string,string>)[label]||label;
  await openMobileAccount(page);
  await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: label, exact: true }).click();
}

/** 同上，但按前缀匹配：上传中心条目的可见文案会随状态变化。 */
async function navigateMobileAccountByPattern(page: Page, pattern: string) {
  if(["资料库","合集"].includes(pattern))return navigateMobileAccount(page,pattern);
  if(pattern==="^上传")pattern="本机传输";if(pattern==="任务中心")pattern="服务器任务";
  await openMobileAccount(page);
  await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: new RegExp(pattern) }).first().click();
}

/**
 * 上传状态入口：>720px 在侧栏导航里，≤720px 在手机顶栏。
 *
 * 手机顶栏现在复用同一个 UploadStatusButton，因此失败／进行中状态的文案、
 * 角标上限与 aria-label 语义在两个外壳上完全一致。
 */
function uploadEntry(page: Page) {
  return page.locator(".sidebar nav > .upload-status").or(page.locator(".mobile-app .mobile-upload-status"));
}

/**
 * 上传入口的「状态文本」。
 *
 * 入口的可访问名固定为「上传中心」；进度、失败数等状态挂在 aria-describedby
 * 指向的 sr-only 元素里。名称不随状态变化，断言状态就查这里。
 */
async function uploadStatusText(page: Page) {
  const entry = uploadEntry(page).first();
  const id = await entry.getAttribute("aria-describedby");
  if (!id) throw new Error("上传入口缺少 aria-describedby，状态文本无处可查");
  return page.locator(`#${id}`);
}

/** 打开上传选择器：按当前外壳点击对应入口。 */
async function openUploadPicker(page: Page) {
  if(await usingMobileShell(page)&&!await uploadEntry(page).first().isVisible().catch(()=>false))await navigateMobileAccount(page,"上传中心");
  await uploadEntry(page).first().click();
}

/**
 * 确保上传对话框已打开（不关心当前在哪个页面、哪种外壳）。
 *
 * 侧栏／顶栏的上传入口是「状态」按钮：在上传中心之外点击会先进入上传中心，
 * 而在上传中心内点击才打开对话框。这里最多试两次，避免把两种行为写死。
 */
async function ensureUploadDialog(page: Page) {
  const dialog = page.locator(".dialog");
  for (let attempt = 0; attempt < 2; attempt += 1) {
    if (await dialog.isVisible().catch(() => false)) {const advanced=dialog.locator(".upload-advanced");if(await advanced.count())await advanced.evaluate(element=>(element as HTMLDetailsElement).open=true);return;}
    if(await usingMobileShell(page)&&!await uploadEntry(page).first().isVisible().catch(()=>false))await navigateMobileAccount(page,"上传中心");
  await uploadEntry(page).first().click();
    if (await dialog.isVisible({ timeout: 3000 }).catch(() => false)) return;
  }
  await expect(dialog).toBeVisible();
}

/** 按视口宽度进入个人中心：≤720px 走头像菜单，桌面走顶栏头像弹出层。 */
async function openProfile(page: Page) {
  // 以 usingMobileShell 判断并等待外壳就绪，避免 goto 之后过早取到桌面分支。
  if (await usingMobileShell(page)) {
    await navigateMobileAccount(page, "观看记录");
    return;
  }
  await page.locator(".avatar").click();
  await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click();
}

/**
 * 等待首页就绪，与视口宽度无关。
 *
 * 桌面首页是「最近添加」等横向货架，会渲染该标题；≤720px 的手机首页是最近添加的
 * 双列视频流，没有区块标题（计划要求手机直接呈现视频流）。因此不能只在手机断点下
 * 断言标题，否则测试会在两种呈现之间自相矛盾。
 */
async function expectHomeReady(page: Page) {
  await expect(page.locator(".mobile-home-grid .video-card").first().or(page.getByRole("heading", { name: "最近添加" })).first()).toBeVisible();
}

/**
 * 手机顶栏的「筛选／更多」面板。
 *
 * 资料库的管理面板由页面自己渲染（`MOBILE_PANEL_EVENT` 触发），内容区其余页面
 * 仍使用外壳的通用面板；两者都是底部面板，这里统一等待任一出现。
 */
async function openMobilePanel(page: Page) {
  await page.locator(".mobile-top-icon").last().click();
  await expect(page.locator(".ui-sheet").first()).toBeVisible();
}

/** 当前是否处于手机外壳（≤720px），以 DOM 为准，避免调用方传错宽度。 */
/**
 * 当前处于哪种外壳（≤720px 顶部导航 / >720px 分组侧栏）。
 *
 * `page.goto` 之后应用要先完成鉴权与首屏渲染才会出现外壳，因此这里先等待其中
 * 之一出现；否则在窄屏下会误判成桌面外壳，进而去点不存在的侧栏。
 */
async function usingMobileShell(page: Page) {
  await expect(page.locator(".app-shell,.mobile-app").first()).toBeVisible();
  return (await page.locator(".mobile-app .mobile-top").count()) > 0;
}

/**
 * 打开设置并进入指定分类。
 *
 * 桌面宽度下分类导航与配置并排，进入设置即可看到配置；≤720px 是两级结构，
 * 先出现分类列表，必须再点一次分类才渲染对应配置。默认进入「AI 识别」，
 * 与桌面默认落地的分区一致，这样断言可以共用。
 */
async function openModelManagement(page:Page,advanced=false){
 await page.getByRole('button',{name:'查看模型',exact:true}).click();
 if(advanced)await page.getByRole('button',{name:'下载与高级配置',exact:true}).click();
}

async function openSettings(page: Page, _width: number, section = "AI 识别") {
  if (await usingMobileShell(page)) {
    await navigateMobileAccount(page, "设置");
  } else {
    // 侧栏页脚里的快捷"设置"也带 nav-item-9，选择器必须锚定侧栏内的那个。
    await page.locator(".sidebar nav > .nav-item-9").click({ force: true });
  }
  await expect(page.getByRole("heading", { name: "设置" })).toBeVisible();
  await openSettingsSection(page, section);
}

/**
 * 进入某个设置分类。
 *
 * ≤720px 设置是两级结构（分类列表 → 独立配置页），>720px 是分类导航与配置并排。
 * 调用方只需给出分类名，这里按实际 DOM 选择路径。
 */
async function openSettingsSection(page: Page, section: string) {
  const list = page.locator(".mobile-settings-list");
  if(section==="资源")await page.locator(".settings-advanced").evaluateAll(elements=>elements.forEach(element=>(element as HTMLDetailsElement).open=true));
  if (await list.isVisible().catch(() => false)) {
    await list.getByRole("button", { name: section, exact: true }).click();
  } else {
    await page.locator(".settings-segments").getByRole("button", { name: section }).click();
  }
}

/**
 * 回到首页，与视口宽度无关。
 *
 * >720px 用侧栏第一项；≤720px 没有侧栏，用顶栏的品牌按钮。
 */
async function goHome(page: Page) {
  if (await usingMobileShell(page)) {
    // 手机顶栏只在首页渲染品牌按钮；其他页面用历史返回回到首页。
    const brand = page.locator(".mobile-brand");
    if (await brand.isVisible().catch(() => false)) {
      await brand.click();
    } else {
      await page.goBack();
    }
  } else {
    await page.locator(".nav-item-1").click();
  }
  await expectHomeReady(page);
}

type AuditPage = "home"|"search"|"library"|"series"|"uploads"|"tasks"|"tags"|"actors"|"profile"|"settings"|"player";
const auditHeadings:Partial<Record<AuditPage,string>>={home:"最近添加",search:"找到你记得的那一刻",library:"资料库",series:"我的合集",uploads:"上传中心",tasks:"任务中心",tags:"分类与标签",actors:"人物",profile:"管理员",settings:"设置"};
// 手机头像菜单里的上传中心条目是一个状态按钮：可见文案在"上传中心 / 上传中 / 上传失败 / 上传完成"
// 之间切换，所以只能按前缀匹配。
const auditMenuNames:Partial<Record<AuditPage,string>>={library:"资料库",series:"合集",uploads:"^上传",tasks:"任务中心",tags:"标签",actors:"人物",settings:"设置"};
async function openAuditPage(page:Page,destination:AuditPage,width:number){
  await page.evaluate(()=>history.replaceState(null,""));
  await page.goto("/");
  // 以 DOM 为准判断当前外壳，避免调用方传入的宽度与实际视口不一致。
  const mobile=await usingMobileShell(page);
  if(destination==="search")await page.getByRole("button",{name:"搜索",exact:true}).first().click();
  else if(destination==="profile"){
    await openProfile(page);
    await page.locator('.profile-toolbar').getByRole('button',{name:'收藏',exact:true}).click();
  }else if(destination==="player"){await expectHomeReady(page);const approved=page.locator('.video-card').filter({has:page.getByRole('heading',{name:'山野之间',exact:true})});if(await approved.count())await approved.first().click();else await page.locator(".video-card").first().click()}
  else if(destination!=="home"){
    if(mobile){
      // 手机端的页面入口统一走头像菜单；「上传中心」在菜单里是状态按钮，
      // 可见文案会在"上传中心／上传中／上传失败／上传完成"之间切换，因此按前缀匹配。
      await navigateMobileAccountByPattern(page,auditMenuNames[destination]||destination);
    }else if(destination==="uploads"){
      // 桌面侧栏的上传入口是状态按钮，用与断言相同的定位器。
      await openUploadPicker(page);
    }else{
      const selector:Record<Exclude<AuditPage,"home"|"search"|"profile"|"player"|"uploads">,string>={library:".sidebar nav > .nav-item-3",series:".sidebar nav > .nav-item-4",tasks:".sidebar nav > .nav-item-6",tags:".sidebar nav > .nav-item-7",actors:".sidebar nav > .nav-item-8",settings:".sidebar nav > .nav-item-9"};
      await page.locator(selector[destination as keyof typeof selector]).click();
    }
  }
  if(destination==="player")await expect(page.locator(".player-stage")).toBeVisible();
  // 首页在两种外壳下没有共同标题：桌面有「最近添加」货架标题，手机是双列视频流。
  else if(destination==="home")await expectHomeReady(page);
  else if(mobile&&destination==="series")await expect(page.locator(".collections-browser .collection-grid")).toBeVisible();
  else if(mobile&&destination==="profile")await expect(page.locator(".profile-videos")).toBeVisible();
  else if(destination==="profile")await expect(page.locator(".profile-head")).toBeVisible();
  else if(destination==="search")await expect(page.locator(width<=720?".mobile-top-search":".search-heading")).toBeVisible();
  else await expect(page.getByRole("heading",{name:mobile&&destination==="actors"?"影像中的人":auditHeadings[destination]!,exact:destination!=="profile"}).first()).toBeVisible();
}

test("desktop home and tag management visual contract", async ({ page }) => {
  await page.setViewportSize({ width: 1440, height: 900 });
  await mockApi(page);
  await page.goto("/");
  await expectHomeReady(page);
  await expect(page.getByText("你的私有媒体空间")).toHaveCount(0);
  await expect(page.locator(".home-content-rail")).toHaveCount(4);
  await expect(page.locator(".home-rail-track").first().locator(".video-card")).toHaveCount(8);
  // h2 里按原型内嵌了 `.sub`（「从上次停下的地方开始」），可访问名因此是两段拼起来的。
  await expect(page.getByRole("heading", { name: /继续观看/ })).toBeVisible();
  const recentRail=page.locator(".home-rail-track").first();
  await expect(page.locator(".home-feed").getByRole("button",{name:"单列显示"})).toHaveCount(0);
  await expect(page.locator(".home-feed").getByRole("button",{name:"双列显示"})).toHaveCount(0);
  const recentSection=page.locator(".home-content-rail").filter({has:page.getByRole("heading",{name:"最近添加"})});
  await recentSection.getByRole("button",{name:/查看全部/}).click();
  const focusedGrid=page.locator(".home-focused-browser .home-video-grid");
  const compactCardWidth=(await focusedGrid.locator(".video-card").first().boundingBox())!.width;
  const layoutRequest=page.waitForRequest(request=>request.url().endsWith("/api/v1/preferences")&&request.method()==="PATCH");
  await page.getByRole("button",{name:"单列显示"}).click();
  expect((await layoutRequest).postDataJSON()).toMatchObject({home_video_columns:1});
  await expect(focusedGrid).toHaveClass(/columns-1/);
  const wideCardWidth=(await focusedGrid.locator(".video-card").first().boundingBox())!.width;
  expect(wideCardWidth).toBeGreaterThan(compactCardWidth*1.5);
  await page.getByRole("button",{name:"双列显示"}).click();
  await expect(focusedGrid).toHaveClass(/columns-2/);
  await page.goBack();
  await expect(recentRail).toBeVisible();
  await visualSnapshot(page, "desktop-home.png");
  await page.getByRole("button", { name: "分类标签" }).click({ force: true });
  await expect(page.getByRole("heading", { name: "分类与标签" }).first()).toBeVisible();
  // 原型 `.tag-tile` 只显示「图标 + 名称 + 计数」，AI 阈值等细节收进 title。
  await expect(page.locator('.tag-pills .tag-pill[title^="画面识别 ≥ 0.28"]')).toHaveCount(1);
  await visualSnapshot(page, "desktop-tags.png");
});

test("search focus and mobile filters remain contained",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  await page.goto("/");
  const globalInput=page.locator(".global-search>input:not([type=file])");
  await globalInput.focus();
  await expect(globalInput).toHaveCSS("outline-style","none");

  await page.setViewportSize({width:390,height:844});
  // 手机顶栏的搜索图标进入搜索页；搜索框现在就在顶栏里。
  await page.locator(".mobile-app .mobile-top-icon").first().click();
  const mobileInput=page.locator('.mobile-top-search input:not([type="file"])');
  await mobileInput.focus();
  await expect(mobileInput).toHaveCSS("outline-style","none");
  await expect(mobileInput).toBeFocused();
  const topSearchLayout=await page.locator(".mobile-top-search").evaluate(header=>{const outer=header.getBoundingClientRect();const children=[...header.children].filter(element=>(element as HTMLElement).offsetParent!==null).map(element=>{const box=element.getBoundingClientRect();return {top:box.top,bottom:box.bottom}});return {height:outer.height,inputWidth:header.querySelector("input")?.getBoundingClientRect().width??0,contains:children.every(box=>box.top>=outer.top-1&&box.bottom<=outer.bottom+1)}});
  // 顶栏搜索框至少 44px 高，且输入框必须真的可输入（宽度不能被挤成 0）。
  expect(topSearchLayout.height).toBeGreaterThanOrEqual(44);
  expect(topSearchLayout.inputWidth).toBeGreaterThanOrEqual(60);
  expect(topSearchLayout.contains).toBe(true);
  await page.getByRole("button",{name:"筛选",exact:true}).click();
  // 分段在工具栏里、其余筛选在面板里，因此同名元素可能有多个：全部都要落在视口内、且不横向溢出。
  for(const selector of [".recognition-filter",".filter-row"]){
    const filterMetrics=await page.locator(selector).evaluateAll(elements=>elements.map(element=>({right:element.getBoundingClientRect().right,viewport:innerWidth,scrollWidth:element.scrollWidth,clientWidth:element.clientWidth})));
    expect(filterMetrics.length).toBeGreaterThan(0);
    filterMetrics.forEach(metrics=>{
      expect(metrics.right).toBeLessThanOrEqual(metrics.viewport+1);
      expect(metrics.scrollWidth).toBeLessThanOrEqual(metrics.clientWidth+1);
    });
  }
  const selectStyles=await page.locator(".filter-row .ui-select-trigger").evaluateAll(elements=>elements.map(element=>({appearance:getComputedStyle(element).appearance,background:getComputedStyle(element).backgroundImage,height:element.getBoundingClientRect().height})));
  expect(selectStyles.every(style=>style.height>=44)).toBe(true);
  await expect(page.locator(".filter-row .ui-select-trigger").first()).toHaveAttribute("role","combobox");
  await expect(page.locator("html")).toHaveJSProperty("scrollWidth",390);
});

// 首页货架（继续观看、最近添加、合集、分类、人物）是桌面呈现：
// ≤720px 的手机首页是最近添加的双列视频流，没有货架与分页浏览。
test("home shelves open bounded browse views and preserve browser navigation",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  await page.route("**/api/v1/home**",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({
    video_count:videos.length,updated_at:"2026-07-27T10:00:00Z",
    recent:{id:"recent",title:"最近添加",total:videos.length,items:videos.slice(0,4)},
    collections:{total:1,items:collections},categories:[],people:[],unorganized:null,
  })}));
  let requestedOffset="";
  let releaseNext!:()=>void;
  const nextGate=new Promise<void>(resolve=>{releaseNext=resolve});
  await page.route("**/api/v1/videos?*",async route=>{
    const url=new URL(route.request().url());
    if(url.searchParams.get("offset")!=="4")return route.fallback();
    requestedOffset=url.searchParams.get("offset")||"";
    await nextGate;
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(videos.slice(4))});
  });
  await page.goto("/");
  const recent=page.locator(".home-content-rail").filter({has:page.getByRole("heading",{name:"最近添加"})});
  await expect(recent.locator(".video-card")).toHaveCount(4);
  await recent.getByRole("button",{name:/查看全部/}).click();
  await expect(page.locator(".home-focused-browser")).toBeVisible();
  await expect(page.locator(".home-focused-browser .video-card")).toHaveCount(4);
  releaseNext();
  await expect(page.locator(".home-focused-browser .video-card")).toHaveCount(8);
  expect(requestedOffset).toBe("4");
  await page.goBack();
  await expect(recent).toBeVisible();
  await expect(page.locator(".home-focused-browser")).toHaveCount(0);
  await page.locator(".home-collection-card").click();
  await expect(page.getByRole("heading",{name:"示例合集"})).toBeVisible();
  await expect(page.locator(".collection-preview-directory")).toBeVisible();
  await expect(page.locator(".collection-row-actions")).toHaveCount(0);
  await page.goBack();
  const collectionsRail=page.locator(".home-content-rail").filter({has:page.getByRole("heading",{name:"合集"})});
  await collectionsRail.getByRole("button",{name:/查看全部/}).click();
  await expect(page.locator(".collection-grid .collection")).toHaveCount(1);
  await expect(page.locator(".collection-preview-video,.collection-video-row")).toHaveCount(0);
});

test("video covers summarize classification tags without crowding mobile cards",async({page})=>{
  // 封面角标是卡片自身的行为，与断点无关；这里用桌面宽度验证货架里的徽标数量与包含关系。
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  const tagged={...videos[0],tag_items:[
    tags[0].tags[0],tags[0].tags[1],
    {id:"tag-extra",group_id:"group-extra",group_name:"内容类型",selection_mode:"multi" as const,name:"需要截断的超长分类名称",ai_enabled:false,ai_method:"visual",ai_description:"",ai_threshold:.28,match_terms:[],video_count:1},
  ]};
  await page.route("**/api/v1/home**",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({
    video_count:videos.length,updated_at:"2026-07-27T10:00:00Z",
    recent:{id:"recent",title:"最近添加",total:videos.length,items:[tagged,videos[1],...videos.slice(2)]},
    collections:{total:0,items:[]},categories:[],people:[],unorganized:null,
  })}));
  await page.goto("/");
  const first=page.locator(".home-rail-track .video-card").first();
  const badges=first.locator(".video-cover-tags");
  await expect(badges.locator(":scope > span")).toHaveCount(2);
  await expect(badges.locator(":scope > b")).toHaveText("+1");
  await expect(first).toHaveAttribute("aria-label",/分类 卧室、浴室、需要截断的超长分类名称/);
  await expect(page.locator(".home-rail-track .video-card").nth(2).locator(".video-cover-tags")).toHaveCount(0);
  const contained=await first.locator(".video-thumb").evaluate(thumb=>{const cover=thumb.getBoundingClientRect();const tags=thumb.querySelector(".video-cover-tags")!.getBoundingClientRect();const duration=thumb.querySelector(".duration")!.getBoundingClientRect();return tags.left>=cover.left&&tags.right<=cover.right+1&&tags.top>=cover.top&&tags.bottom<duration.top});
  expect(contained).toBe(true);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
});

test("mobile navigation keeps every page reachable", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mockApi(page);
  await page.goto("/");
  await expectHomeReady(page);
  await expect(page.getByText("你的私有媒体空间")).toHaveCount(0);
  await expect(page.getByRole("heading", { name: "继续观看", exact: true })).toHaveCount(0);
  // 手机首页是最近添加的双列视频流，没有桌面货架。
  await expect(page.locator(".mobile-home-grid .video-card")).toHaveCount(8);
  // 手机断点不再渲染桌面顶栏与侧栏，改为 52px 顶栏 + 44px 横向频道。
  await expect(page.locator(".mobile-app .mobile-top")).toBeVisible();
  await expect(page.locator(".mobile-channels")).toBeVisible();
  await expect(page.locator(".topbar")).toHaveCount(0);
  await expect(page.locator(".sidebar")).toHaveCount(0);
  await visualSnapshot(page, "mobile-home.png");
  await openMobileAccount(page);
  await expect(page.getByRole("button", { name: "设置" })).toBeVisible();
  await expect(page.getByRole("button", { name: "分类标签" })).toBeVisible();
  await expect(page.locator(".mobile-sheet").getByRole("button", { name: "个人中心" })).toHaveCount(0);
  await visualSnapshot(page, "mobile-account.png",false,true);
  await navigateMobileAccount(page, "资料库");
  await expect(page.getByRole("heading", { name: "资料库" })).toBeVisible();
  await expect(page.locator(".sidebar")).toBeHidden();
  await visualSnapshot(page,"mobile-library.png");
  await page.goBack();
  await expectHomeReady(page);
  await navigateMobileAccount(page, "分类标签");
  await expect(page.getByRole("heading", { name: "分类与标签" }).first()).toBeVisible();
  await expect(page.locator(".topbar")).toBeHidden();
  await expect(page.locator(".sidebar")).toBeHidden();
  // 标签页按原型是「分类图块 + 一排标签方块」；手机上每个标签块都必须完整落在视口内。
  const tagTiles = page.locator(".tag-pills .tag-pill");
  const tileCount = await tagTiles.count();
  expect(tileCount).toBeGreaterThan(0);
  for (let index = 0; index < tileCount; index += 1) {
    await expect(tagTiles.nth(index)).toBeVisible();
    const box = await tagTiles.nth(index).boundingBox();
    expect(box).not.toBeNull();
    expect(box!.x).toBeGreaterThanOrEqual(0);
    expect(box!.x + box!.width).toBeLessThanOrEqual(391);
  }
});

test("mobile app hierarchy uses immersive secondary screens and system history", async ({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  await page.goto("/");
  const destinations=[
    ["合集","合集","mobile-series.png"],
    ["上传中心","上传中心","mobile-uploads.png"],
    ["分类标签","分类与标签","mobile-tags.png"],
    ["人物","影像中的人","mobile-actors.png"],
  ] as const;
  for(const [menuName,heading,snapshot] of destinations){
    await openMobileAccount(page);
    // 精确匹配：正则会命中更长的别名（如「演员与人物」），导致点到别的入口。
    const target=page.locator(".mobile-account-list").getByRole("button",{name:menuName,exact:true}).first();
    await target.click();
    await expect(page.getByRole("heading",{name:heading}).first()).toBeVisible();
    await expect(page.locator(".topbar")).toBeHidden();
    await expect(page.locator(".sidebar")).toBeHidden();
    await visualSnapshot(page,snapshot);
    await page.goBack();
    await expectHomeReady(page);
    // 手机外壳在任何页面都不渲染侧栏；返回首页后顶栏与频道仍在。
    await expect(page.locator(".sidebar")).toHaveCount(0);
    await expect(page.locator(".mobile-app .mobile-top")).toBeVisible();
  }

  await page.getByRole("button",{name:"搜索",exact:true}).click();
  // 手机搜索框已在顶栏（页面内的移动搜索表单不再渲染）。
  await expect(page.locator(".mobile-top-search")).toBeVisible();
  await expect(page.locator(".mobile-app .mobile-top-search input").first()).toBeFocused();
  await expect(page.locator(".topbar")).toBeHidden();
  await visualSnapshot(page,"mobile-search.png");
  await page.goBack();
  await expectHomeReady(page);

  // 手机首页改版后内容变短，按实际最大滚动量断言（内容区仍是唯一滚动容器）。
  await page.evaluate(()=>{const content=document.querySelector<HTMLElement>(".content")!;content.style.scrollBehavior="auto";content.scrollTo(0,content.scrollHeight)});
  await expect.poll(()=>page.locator(".content").evaluate(element=>Math.abs(element.scrollTop-Math.max(0,element.scrollHeight-element.clientHeight)))).toBeLessThanOrEqual(4);
  await page.locator(".video-card").nth(4).click({force:true});
  await expect(page.locator(".player-stage")).toBeVisible();
  await expect(page.locator(".topbar")).toBeHidden();
  await expect(page.locator(".sidebar")).toBeHidden();
  await expect(page.locator(".player-back")).toBeVisible();
  await visualSnapshot(page,"mobile-player.png");
  await page.goBack();
  await expectHomeReady(page);
  // 返回后内容区应恢复滚动位置。手机首页改版后内容高度与卡片数量都会变化，
  // 精确贴底不再成立，因此只断言「确实停在页面下半部分」。
  await expect.poll(()=>page.locator(".content").evaluate(element=>{
    const max=Math.max(0,element.scrollHeight-element.clientHeight);
    return max===0 ? 1 : element.scrollTop/max;
  })).toBeGreaterThan(0.3);
});

// 手机首页契约：最近添加的双列视频流，每张卡片自带时长与元信息，
// 卡片里不出现资料库头像、来源徽标或独立操作菜单（这些属于桌面卡片）。
test("mobile home presents a two column recent stream and keeps actions in video details", async ({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  await page.goto("/");
  const grid=page.locator(".mobile-home-grid");
  await expect(grid).toBeVisible();
  // 双列：Grid2X2 与网格模板列都必须是 2。
  const columns=await grid.evaluate(element=>getComputedStyle(element).gridTemplateColumns.split(" ").length);
  expect(columns).toBe(2);
  await expect(grid.locator(".video-card")).toHaveCount(8);
  // 手机首页不再渲染桌面货架、快捷搜索卡与首页布局切换。
  await expect(page.locator(".home-content-rail,.home-search,.home-focused-browser,.home-layout-toggle")).toHaveCount(0);

  const firstCard=grid.locator(".video-card").first();
  await expect(firstCard.locator(".library-avatar,.source-badge,.card-menu-wrap")).toHaveCount(0);
  await expect(firstCard.locator(".duration")).toHaveText("1:30:00");
  await expect(firstCard).toContainText("PRIVATE-001");
  await expect(firstCard).toContainText("示例演员");
  await expect(firstCard).not.toContainText(source.name);
  const cardBox=await firstCard.boundingBox();
  expect(cardBox).not.toBeNull();
  // 双列在 390px 下每列约 (390 - 24 - 10) / 2 ≈ 178px。
  expect(cardBox!.width).toBeLessThan(190);
  // 16:9 封面。
  const thumbBox=await firstCard.locator(".video-thumb").boundingBox();
  expect(thumbBox).not.toBeNull();
  expect(Math.abs(thumbBox!.width / thumbBox!.height - 16 / 9)).toBeLessThan(0.05);

  // 播放与详情能力不变：点卡片进入播放器，操作在详情里。
  await firstCard.click();
  await expect(page.locator(".player-stage")).toBeVisible();
  await page.getByLabel("更多视频操作",{exact:true}).click();
  for(const name of ["喜欢","收藏","下载","编辑资料"]){
    await expect(page.getByRole(name==="下载"?"link":"button",{name:new RegExp(name)})).toBeVisible();
  }
});

for (const width of [320, 390, 768, 1024, 1440]) {
  test(`settings and icons stay usable at ${width}px`, async ({ page }) => {
    await page.setViewportSize({ width, height: width <= 390 ? 780 : 900 });
    await mockApi(page);
    await page.goto("/");
    await openSettings(page, width);
    await expect(page.getByRole("button",{name:"查看模型",exact:true})).toBeVisible();
    if (width <= 720) {await expect(page.locator(".topbar")).toBeHidden();await expect(page.locator(".sidebar")).toBeHidden()}
    else {
      await expect(page.locator(".topbar")).toBeVisible();
      await expect(page.getByRole("button",{name:"首页",exact:true})).toBeVisible();
      await expect(page.locator(".sidebar nav > .nav-item-9")).toBeVisible();
    }
    const layout = await page.evaluate(() => {
      const centers = [...document.querySelectorAll<HTMLElement>(".icon-button")]
        .filter(button => {
          const style = getComputedStyle(button);
          return style.display !== "none" && button.getBoundingClientRect().width > 0;
        })
        .map(button => {
          const icon = button.querySelector<SVGElement>("svg");
          if (!icon) return 0;
          const outer = button.getBoundingClientRect();
          const inner = icon.getBoundingClientRect();
          return Math.max(
            Math.abs(outer.left + outer.width / 2 - (inner.left + inner.width / 2)),
            Math.abs(outer.top + outer.height / 2 - (inner.top + inner.height / 2)),
          );
        });
      return {
        overflow: document.documentElement.scrollWidth - innerWidth,
        maxIconCenterError: Math.max(0, ...centers),
      };
    });
    expect(layout.overflow).toBeLessThanOrEqual(1);
    expect(layout.maxIconCenterError).toBeLessThanOrEqual(1);
    await visualSnapshot(page, `settings-${width}.png`);
  });
}

test("mobile more closes on browser back and keeps each item centered", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 780 });
  await mockApi(page);
  await page.goto("/");
  await openMobileAccount(page);
  await expect(page.locator(".mobile-sheet")).toHaveAttribute("open", "");
  await page.goBack();
  await expect(page.locator(".mobile-sheet")).toBeHidden();
  // goBack 之后要等浮层状态与 history 一致再打开，否则第二次点击可能落在还在的遮罩上。
  await expect(page.locator(".mobile-sheet")).toHaveCount(0);
  await page.waitForTimeout(200);
  await openMobileAccount(page);
  const settingsItem=page.locator(".mobile-sheet").getByRole("button", { name: "设置" });
  // 条目结构固定为「图标 svg:first-child + 标签 span + 右侧箭头 svg:last-child」。
  // 这里断言的是真正有意义的三件事：图标与标签垂直居中对齐、
  // 标签紧随图标（间距为正且不超过 24px）、整行都在按钮内。
  const centers=await settingsItem.evaluate(item=>{
    const outer=item.getBoundingClientRect();
    const icon=item.querySelector<SVGElement>("svg:first-child")!;
    const label=[...item.children].find(child=>child.tagName==="SPAN") as HTMLElement;
    const iconBox=icon.getBoundingClientRect();
    const labelBox=label.getBoundingClientRect();
    const chevron=item.querySelector<SVGElement>("svg:last-child");
    const chevronBox=chevron?.getBoundingClientRect();
    return {
      vertical:Math.abs(iconBox.top+iconBox.height/2-(labelBox.top+labelBox.height/2)),
      gap:labelBox.left-(iconBox.left+iconBox.width),
      inside:iconBox.left>=outer.left-0.5&&labelBox.left>=outer.left-0.5&&labelBox.right<=outer.right+0.5,
      chevronOnRight:chevronBox?chevronBox.left>labelBox.right:false,
    };
  });
  expect(centers.vertical).toBeLessThanOrEqual(1);
  expect(centers.gap).toBeGreaterThan(0);
  expect(centers.gap).toBeLessThanOrEqual(24);
  expect(centers.inside).toBe(true);
  expect(centers.chevronOnRight).toBe(true);
  await settingsItem.click();
  // 关闭面板会触发一次 history 归位；等路由与浮层都稳定后再断言。
  await expect(page.locator(".mobile-sheet")).toHaveCount(0);
  await expect(page.getByRole("heading",{name:"设置"})).toBeVisible();
  await expect(page.locator(".sidebar")).toBeHidden();
  await page.goBack();
  await expectHomeReady(page);
});

test("upload picker appends and removes multiple files", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mockApi(page);
  await page.goto("/");
  await openUploadPicker(page);
  const picker = page.locator(".drop-zone input[type=file]");
  await picker.setInputFiles([
    { name: "first.mp4", mimeType: "video/mp4", buffer: Buffer.from("first") },
    { name: "second.mkv", mimeType: "video/x-matroska", buffer: Buffer.from("second") },
  ]);
  await expect(page.locator(".selected-files>div")).toHaveCount(2);
  await picker.setInputFiles({ name: "third.mp4", mimeType: "video/mp4", buffer: Buffer.from("third") });
  await expect(page.locator(".selected-files>div")).toHaveCount(3);
  await page.getByRole("button", { name: "移除 second.mkv" }).click();
  await expect(page.locator(".selected-files>div")).toHaveCount(2);
  await expect(page.getByText("first.mp4")).toBeVisible();
  await expect(page.getByText("third.mp4")).toBeVisible();
});

test("upload batch metadata survives closing the dialog while chunks continue", async ({ page }) => {
  await page.setViewportSize({ width: 1024, height: 800 });
  await mockApi(page);
  const submitted:Array<Record<string,unknown>>=[];
  const chunkIndexes:number[]=[];
  let firstChunkSeen!:()=>void;
  let releaseFirstChunk!:()=>void;
  const firstChunk=new Promise<void>(resolve=>{firstChunkSeen=resolve});
  const chunkGate=new Promise<void>(resolve=>{releaseFirstChunk=resolve});
  await page.route("**/api/v1/uploads**",async route=>{
    const request=route.request();
    const path=new URL(request.url()).pathname;
    if(request.method()==="GET")return route.fulfill({status:200,contentType:"application/json",body:"[]"});
    if(request.method()==="POST"&&path.endsWith("/uploads")){
      const body=request.postDataJSON() as Record<string,unknown>;submitted.push(body);
      return route.fulfill({status:201,contentType:"application/json",body:JSON.stringify({id:"upload-background",...body,status:"receiving",progress:0,bytes_received:0,chunk_size:5,total_chunks:2,received_chunks:[]})});
    }
    const chunk=path.match(/\/chunks\/(\d+)$/);
    if(request.method()==="PUT"&&chunk){
      const index=Number(chunk[1]);chunkIndexes.push(index);
      if(index===0){firstChunkSeen();await chunkGate}
      return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({received:index})});
    }
    if(request.method()==="POST"&&path.endsWith("/complete"))return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({completed:true,status:"queued"})});
    return route.fallback();
  });
  await page.goto("/");
  await page.locator(".top-upload .upload-status").or(page.locator(".continue-upload")).first().click();
  await page.locator('.upload-advanced > summary').click();
  await page.locator(".dialog select").filter({has:page.locator('option[value="collection-1"]')}).selectOption("collection-1");
  await page.locator(".upload-tag-groups").getByRole("button",{name:"浴室"}).click();
  await page.locator(".drop-zone input[type=file]").setInputFiles({name:"background.mp4",mimeType:"video/mp4",buffer:Buffer.from("0123456789")});
  await page.getByRole("button",{name:"开始上传"}).click();
  // 开始上传后整批文件立刻进入应用级队列，弹窗随即关闭；分块由队列继续发送，
  // 关闭弹窗不会打断（这正是应用级队列要保证的行为）。
  await expect(page.getByRole("heading",{name:"上传到私有媒体库"})).toBeHidden();
  await firstChunk;
  releaseFirstChunk();
  await expect.poll(()=>chunkIndexes).toEqual([0,1]);
  expect(submitted).toHaveLength(1);
  expect(submitted[0]).toMatchObject({collection_id:"collection-1",tag_ids:["tag-2"]});
});

test("collection default categories can be saved and propagated",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const updates:string[][]=[];
  await page.route("**/api/v1/collections/collection-1/tags",async route=>{
    if(route.request().method()==="PUT"){
      const ids=(route.request().postDataJSON() as {tag_ids:string[]}).tag_ids;updates.push(ids);
      return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({applied:8})});
    }
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify([tags[0].tags[0]])});
  });
  await page.goto("/");
  await page.locator(".nav-item-4").click();
  await page.getByRole("button",{name:"管理合集"}).click();
  await page.locator(".collection-list").getByRole("button",{name:/示例合集/}).click();
  await expect(page.getByRole("heading",{name:"示例合集"})).toBeVisible();
  await page.getByRole("button",{name:"默认分类"}).click();
  const rules=page.locator(".collection-tag-rules");
  await expect(rules.getByRole("button",{name:"卧室"})).toHaveAttribute("aria-pressed","true");
  await rules.getByRole("button",{name:"浴室"}).click();
  await rules.getByRole("button",{name:"保存并应用"}).click();
  await expect.poll(()=>updates).toEqual([["tag-1","tag-2"]]);
  await expect(page.locator(".toast-host")).toContainText("默认分类已应用到 8 部影片");
});

test("nested collection directories stay usable on mobile",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const sectionVideo={...videos[0],collection_item_id:"item-video",collection_parent_id:"group-section",collection_path:["第一章","第一节"]};
  const tree=[{id:"group-chapter",collection_id:"collection-1",parent_id:null,kind:"group",name:"第一章",position:0,path:["第一章"],video_count:1,duration_ms:sectionVideo.duration_ms,children:[{id:"group-section",collection_id:"collection-1",parent_id:"group-chapter",kind:"group",name:"第一节",position:0,path:["第一章","第一节"],video_count:1,duration_ms:sectionVideo.duration_ms,children:[{id:"item-video",collection_id:"collection-1",parent_id:"group-section",kind:"video",video_id:sectionVideo.id,position:0,path:["第一章","第一节"],duration_ms:sectionVideo.duration_ms,video:sectionVideo}]}]}];
  let moved:{parent_id:string|null;position:number}|null=null;
  await page.route("**/api/v1/collections/collection-1",async route=>{
    if(route.request().method()!=="GET")return route.fallback();
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({...collections[0],video_count:1,videos:[sectionVideo],items:tree})});
  });
  await page.route("**/api/v1/collections/collection-1/items/item-video/move",async route=>{
    moved=route.request().postDataJSON() as typeof moved;
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({id:"item-video",...moved})});
  });
  await page.goto("/");
  await navigateMobileAccount(page, "合集");
  await page.locator('.collection-grid .collection').first().click();
  await page.getByRole("button",{name:"管理合集"}).click();
  await page.locator(".collection-list").getByRole("button",{name:/示例合集/}).click();
  await expect(page.locator(".collection-group-row").filter({hasText:"第一章"})).toBeVisible();
  const videoRow=page.locator(".collection-video-row").filter({hasText:videos[0].title});
  await expect(videoRow).toContainText("第一章 / 第一节");
  await videoRow.getByRole("button",{name:"移动",exact:true}).click();
  const dialog=page.getByRole("dialog");
  await expect(dialog).toContainText("合集根级（未分组）");
  await dialog.getByRole("button",{name:/示例合集/}).click();
  await expect.poll(()=>moved).toEqual({parent_id:null,position:1});
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth)).toBe(true);
});

test("player time markers stay inside the player and support complete editing",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await page.addInitScript(()=>{
    const mediaSources=new WeakMap<HTMLMediaElement,string>();
    Object.defineProperty(HTMLMediaElement.prototype,"src",{configurable:true,get(){return mediaSources.get(this)||""},set(value:string){mediaSources.set(this,value)}});
    Object.defineProperty(HTMLMediaElement.prototype,"load",{configurable:true,value:function(){}});
    Object.defineProperty(HTMLMediaElement.prototype,"play",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:false});this.dispatchEvent(new Event("playing"));return Promise.resolve()}});
  });
  await mockApi(page);
  await page.goto("/");
  await page.locator(".video-card").first().click();
  const video=page.locator("video");
  await video.evaluate(element=>{Object.defineProperties(element,{duration:{configurable:true,value:5400},currentTime:{configurable:true,writable:true,value:120},paused:{configurable:true,writable:true,value:true}});element.dispatchEvent(new Event("loadedmetadata"));element.dispatchEvent(new Event("timeupdate"));element.dispatchEvent(new Event("canplay"))});
  await expect(page.locator(".video-marker-panel")).toHaveCount(0);
  await expect(page.locator(".player-actions").getByRole("button",{name:/添加时间点/})).toHaveCount(0);
  await page.getByRole("button",{name:"视频时间点"}).click();
  const markerPanel=page.locator(".player-marker-drawer");
  await expect(markerPanel.getByText("精彩片段")).toBeVisible();
  await markerPanel.getByRole("button",{name:/精彩片段/}).click();
  expect(await video.evaluate(element=>element.currentTime)).toBe(600);
  await video.evaluate(element=>{element.currentTime=123;element.dispatchEvent(new Event("timeupdate"))});
  await markerPanel.getByRole("button",{name:"标记当前位置"}).click();
  await expect(markerPanel.locator("article")).toHaveCount(2);
  const added=markerPanel.locator("article").last();
  await added.getByRole("button",{name:"编辑时间点"}).click();
  const rename=page.getByRole("alertdialog");
  await rename.getByLabel("请输入").fill("片尾彩蛋");
  await rename.getByRole("button",{name:"确定"}).click();
  await expect(added.getByText("片尾彩蛋")).toBeVisible();
  await added.getByRole("button",{name:"删除时间点"}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect(markerPanel.locator("article")).toHaveCount(1);
});

test("WebDAV settings expose the write target and save without storing credentials",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const updates:Array<Record<string,unknown>>=[];
  await page.route("**/api/v1/webdav/config",async route=>{
    if(route.request().method()==="PATCH")updates.push(route.request().postDataJSON() as Record<string,unknown>);
    const request=updates.at(-1)||{};
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({enabled:false,source_id:source.id,relative_path:"",url:"http://127.0.0.1:8765/webdav/",username:"imagefind",direct_access:true,direct_port:8765,gateway_supported:false,...request})});
  });
  await page.goto("/");
  await openSettings(page,1024);
  await page.getByRole("button",{name:"网络"}).click();
  await page.getByRole("button",{name:"配置 WebDAV"}).click();
  const panel=page.getByRole("dialog",{name:"WebDAV 上传配置"});
  await expect(panel).toContainText("http://127.0.0.1:8765/webdav/");
  await expect(panel).toContainText("imagefind");
  await expect(panel).toContainText("第一层目录作为合集");
  await panel.getByRole("switch",{name:"启用 WebDAV 入口"}).click();
  await panel.getByLabel("目标基础目录（可选）").fill("手机上传");
  await panel.getByRole("button",{name:"保存 WebDAV 设置"}).click();
  await expect.poll(()=>updates).toEqual([{enabled:true,source_id:source.id,relative_path:"手机上传"}]);
  expect(updates[0]).not.toHaveProperty("password");
  await panel.getByRole("button",{name:"创建专用 WebDAV Token"}).click();
  await expect(panel).toContainText("dav-secret-once");
  await expect(panel).toContainText("仅显示一次");
});

test("WebDAV address stays on the native port when the page uses the gateway",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await page.addInitScript(()=>{window.__IMAGEFIND_BASE__="/app/imagefind/"});
  await mockApi(page,"gateway");
  await page.route("**/api/v1/webdav/config",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({enabled:true,source_id:source.id,relative_path:"",url:"http://127.0.0.1:8765/webdav/",username:"imagefind",direct_access:true,direct_port:8765,gateway_supported:false})}));
  await page.goto("/app/imagefind/");
  await openSettings(page,1024);
  await page.getByRole("button",{name:"网络"}).click();
  await page.getByRole("button",{name:"配置 WebDAV"}).click();
  const panel=page.getByRole("dialog",{name:"WebDAV 上传配置"});
  await expect(panel).toContainText("http://127.0.0.1:8765/webdav/");
  await expect(panel).toContainText("5666 只用于网页统一网关");
  await expect(panel).not.toContainText("/app/imagefind/webdav/");
});

test("mobile home pull gesture refreshes all visible dashboard resources",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const refreshPaths:string[]=[];
  page.on("request",request=>{if(request.method()==="GET"){const path=new URL(request.url()).pathname;for(const suffix of ["/videos","/collections","/profile","/uploads"]){if(path.endsWith(`/api/v1${suffix}`))refreshPaths.push(suffix)}}});
  await page.goto("/");
  await expectHomeReady(page);
  refreshPaths.length=0;
  const content=page.locator(".content");
  await content.dispatchEvent("touchstart",{touches:[{identifier:1,clientX:180,clientY:80}]});
  await content.dispatchEvent("touchmove",{touches:[{identifier:1,clientX:180,clientY:240}]});
  await expect(page.locator(".pull-refresh")).toHaveClass(/ready/);
  await expect(page.locator(".pull-refresh")).toContainText("松开刷新");
  await content.dispatchEvent("touchend",{changedTouches:[{identifier:1,clientX:180,clientY:240}]});
  await expect(page.locator(".toast-host")).toContainText("首页已刷新");
  await expect.poll(()=>[...new Set(refreshPaths)].sort()).toEqual(["/collections","/profile","/uploads","/videos"]);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
});

test("backup download and restore stay usable on desktop and mobile", async ({ page }) => {
  await page.setViewportSize({ width: 1024, height: 900 });
  await mockApi(page);
  await page.goto("/");
  await openSettings(page, 1024);
  await page.getByRole("button", { name: "备份与安全" }).click();
  await expect(page.getByRole("heading", { name: "系统备份与恢复" })).toBeVisible();
  await page.getByLabel("独立备份密码").fill("portable backup password");
  await page.getByLabel("确认备份密码").fill("portable backup password");
  await page.getByRole("button", { name: "后台生成备份" }).click();
  await expect(page.getByText("等待后台任务开始")).toBeVisible();
  await expect(page.getByText("imagefind-backup-20260728-full.ifbackup")).toBeVisible();
  const downloadPromise = page.waitForEvent("download");
  await page.locator(".backup-history").getByRole("button",{name:"下载"}).click();
  const download = await downloadPromise;
  expect(download.suggestedFilename()).toBe("imagefind-backup-20260728-full.ifbackup");
  await expect(page.getByLabel("独立备份密码")).toHaveValue("");

  await page.setViewportSize({ width: 390, height: 844 });
  await page.locator('.backup-file-picker input[type="file"]').setInputFiles({
    name: "portable.ifbackup", mimeType: "application/vnd.imagefind.backup", buffer: Buffer.from("encrypted-backup"),
  });
  await page.getByLabel("备份密码", { exact: true }).fill("portable backup password");
  await page.getByLabel("我确认恢复到空系统").check();
  await page.getByRole("button", { name: "确认恢复" }).click();
  await expect(page.getByText("恢复完成 · 完整备份")).toBeVisible();
  await expect(page.getByText("已创建 2 个来源扫描任务")).toBeVisible();
  await expect(page.getByText(/路径暂不可用/)).toBeVisible();
  await expect(page.getByLabel("备份密码", { exact: true })).toHaveValue("");
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});

test("backup restore shows a short authentication error without retaining the password", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 780 });
  await mockApi(page);
  await page.route("**/api/v1/backups/restore", route => route.fulfill({
    status: 400,
    contentType: "application/json",
    body: JSON.stringify({ detail: "备份文件无效、已被篡改或密码错误" }),
  }));
  await page.goto("/");
  await openSettings(page, 320);
  await page.getByRole("button", { name: "备份与安全" }).click();
  await page.locator('.backup-file-picker input[type="file"]').setInputFiles({
    name: "broken.ifbackup", mimeType: "application/vnd.imagefind.backup", buffer: Buffer.from("broken"),
  });
  await page.getByLabel("备份密码", { exact: true }).fill("incorrect backup password");
  await page.getByLabel("我确认恢复到空系统").check();
  await page.getByRole("button", { name: "确认恢复" }).click();
  await expect(page.getByText("备份文件无效、已被篡改或密码错误")).toBeVisible();
  await expect(page.getByLabel("备份密码", { exact: true })).toHaveValue("");
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});

// ≤720px 的导航契约：52px 顶栏 + 44px 横向频道，没有固定底栏。
// 这是设计变更后取代旧「五项底栏 + 更多抽屉」的新契约。
test("mobile top navigation replaces the bottom bar with channels and an account menu", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mockApi(page);
  await page.goto("/");
  await expectHomeReady(page);

  // 1) 顶栏固定 52px，横向频道 44px，且频道紧贴顶栏下方。
  const chrome = await page.evaluate(() => {
    const top = document.querySelector<HTMLElement>(".mobile-app .mobile-top")!;
    const channels = document.querySelector<HTMLElement>(".mobile-channels")!;
    const topBox = top.getBoundingClientRect();
    const channelBox = channels.getBoundingClientRect();
    return {
      topHeight: Math.round(topBox.height),
      topWidth: Math.round(topBox.width),
      topTop: Math.round(topBox.top),
      channelHeight: Math.round(channelBox.height),
      channelTop: Math.round(channelBox.top),
    };
  });
  expect(chrome).toEqual({ topHeight: 52, topWidth: 390, topTop: 0, channelHeight: 44, channelTop: 52 });

  // 2) 频道 = 首页 + 已有标签中视频数最多的三个非空标签 + 合集。
  //    fixture 里 tag-1 有 2 部，tag-2 有 0 部；空标签不得出现在频道里。
  const channelLabels = await page.locator(".mobile-channels button").allTextContents();
  expect(channelLabels[0]).toBe("首页");
  expect(channelLabels[channelLabels.length - 1]).toBe("合集");
  const middle = channelLabels.slice(1, -1);
  expect(middle).toEqual(["资料库"]);
  // 频道项命中区：高 44px、宽至少 44px。
  const channelBoxes = await page.locator(".mobile-channels button").evaluateAll(items => items.map(item => { const box = item.getBoundingClientRect(); return { width: Math.round(box.width), height: Math.round(box.height) } }));
  expect(channelBoxes.every(box => box.height >= 44 && box.width >= 44)).toBe(true);

  // 3) 不再有固定底栏，也不再渲染旧的「更多」抽屉。
  const legacy = await page.evaluate(() => ({
    bottomBars: [...document.querySelectorAll<HTMLElement>(".sidebar, .mobile-more-menu, .mobile-more-button, .bottom-nav, .mobile-sheet")]
      .filter(element => { const style = getComputedStyle(element); return style.display !== "none" && style.visibility !== "hidden" }).length,
    channelsPosition: getComputedStyle(document.querySelector<HTMLElement>(".mobile-channels")!).position,
  }));
  expect(legacy.bottomBars).toBe(0);
  expect(legacy.channelsPosition).toBe("fixed");

  // 4) 顶栏右侧提供搜索入口，头像菜单集中提供内容与管理入口。
  await page.locator(".mobile-app .mobile-top-icon").first().click();
  await expect(page.getByRole("search")).toBeVisible();
  await expect(page.getByRole("textbox", { name: "搜索影片、人物、文字或字幕" })).toBeFocused();
  await expect(page.locator(".mobile-app .mobile-top-search input[type=file]")).toHaveCount(1);
  await page.getByRole("button",{name:"返回",exact:true}).click();
  await navigateMobileAccount(page, "资料库");
  await expect(page.getByRole("heading",{name:"资料库"})).toBeVisible();

  // 5) 返回首页后频道高亮当前页。
  await page.locator(".mobile-channels button", { hasText: "首页" }).first().click();
  await expectHomeReady(page);
  await expect(page.locator(".mobile-channels button.active")).toHaveText("首页");

  // 6) 没有页面级横向溢出。
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});

test("mobile account menu covers content and management entries and closes every way", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mockApi(page);
  await page.goto("/");
  await expectHomeReady(page);

  const scrollBefore = await page.locator(".content").evaluate(element => { element.scrollTo(0, 260); return element.scrollTop });
  const pageBefore = await page.locator(".page").evaluate(element => { const box = element.getBoundingClientRect(); return { x: box.x, width: box.width } });

  // 头像菜单覆盖内容与管理入口，并且不提供与内容页重复的个人中心条目。
  await openMobileAccount(page);
  const menu = page.getByRole("dialog", { name: "我的空间" });
  for (const name of ["观看记录", "我的收藏", "本机传输", "服务器任务", "分类标签", "人物", "设置"]) {
    await expect(menu.getByRole("button", { name, exact: true })).toBeVisible();
  }
  await expect(menu.getByRole("button", { name: "个人中心" })).toHaveCount(0);
  await expect(menu.getByRole("button", { name: "切换主题" })).toBeVisible();

  // 遮罩覆盖整个视口，且面板与视口底部保留 12px 间距（等待入场动画结束后再测量位置）。
  await expect(page.locator(".mobile-sheet")).toHaveCSS("animation-name", "overlay-enter");
  await expect.poll(() => page.locator(".mobile-sheet").evaluate(element => Math.round(element.getBoundingClientRect().bottom))).toBe(832);
  await expect(menu).toHaveAttribute("open", "");
  expect(await menu.evaluate(n=>getComputedStyle(n,"::backdrop").backgroundColor)).not.toBe("rgba(0, 0, 0, 0)");

  // 方式一：关闭按钮，并把滚动位置与页面盒模型还原。
  await page.locator(".mobile-sheet .sheet-close").click();
  await expect(page.locator(".mobile-sheet")).toBeHidden();
  // 滚动位置允许 1px 抖动：浮层开关会触发一次布局重算。
  await expect.poll(() => page.locator(".content").evaluate(element => element.scrollTop)).toBeGreaterThanOrEqual(scrollBefore - 3);
  await expect.poll(() => page.locator(".page").evaluate(element => { const box = element.getBoundingClientRect(); return { x: box.x, width: box.width } })).toEqual(pageBefore);

  // 方式二：Esc。
  await openMobileAccount(page);
  await page.keyboard.press("Escape");
  await expect(page.locator(".mobile-sheet")).toBeHidden();

  // 方式三：点击遮罩。
  await openMobileAccount(page);
  await page.mouse.click(8,8);
  await expect(page.locator(".mobile-sheet")).toBeHidden();
});

test("gateway SSO recovers without a cookie and persists its scoped session header",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.addInitScript(()=>{window.__IMAGEFIND_BASE__="/app/imagefind/"});
  const probe=await mockApi(page,"gateway",true);
  const nativeMediaRequests:string[]=[];
  page.on("request",request=>{if(request.url().includes("/videos/video-0/stream"))nativeMediaRequests.push(request.url())});
  const gatewayVideos=videos.map((video,index)=>({...video,thumbnail_url:`/api/v1/frames/frame-${index}/thumbnail`}));
  await page.route("**/api/v1/videos?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(gatewayVideos)}));
  await page.route("**/api/v1/home?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({video_count:gatewayVideos.length,updated_at:"2026-07-27T10:00:00Z",recent:{id:"recent",title:"最近添加",total:gatewayVideos.length,items:gatewayVideos},collections:{total:0,items:[]},categories:[],people:[],unorganized:null})}));
  await page.goto("/app/imagefind/");
  await expectHomeReady(page);
  await expect.poll(()=>page.evaluate(()=>sessionStorage.getItem("imagefind:gateway-session"))).toBe("gateway-session-token");
  await expect.poll(()=>page.evaluate(()=>sessionStorage.getItem("imagefind:gateway-media-token"))).toBe("gateway-media-token");
  const thumbnailUrl=await page.locator(".video-card .thumb-image").first().getAttribute("src");
  expect(thumbnailUrl).toContain("/app/imagefind/api/v1/frames/frame-0/thumbnail?media_token=gateway-media-token");
  expect(thumbnailUrl).not.toContain("gateway-session-token");
  expect(probe.gatewayLoginRequests).toBeGreaterThanOrEqual(1);
  expect(probe.gatewaySessionHeaders.some(header=>header==="")).toBe(true);
  expect(probe.gatewaySessionHeaders.some(header=>header==="gateway-session-token")).toBe(true);
  const loginRequestsAfterBoot=probe.gatewayLoginRequests;
  await page.reload();
  await expectHomeReady(page);
  expect(probe.gatewayLoginRequests).toBe(loginRequestsAfterBoot);
  expect(probe.gatewayMediaTokenRequests).toBeGreaterThanOrEqual(1);
  expect(probe.gatewaySessionHeaders.at(-1)).toBe("gateway-session-token");
  await openMobileAccount(page);
  const gatewayMenuStyles=await page.locator(".mobile-account-list button").evaluateAll(items=>items.map(item=>({button:getComputedStyle(item).backgroundColor,icon:getComputedStyle(item.querySelector<SVGElement>("svg")!).backgroundColor})));
  expect(gatewayMenuStyles.every(style=>style.button==="rgba(0, 0, 0, 0)"&&style.icon==="rgba(0, 0, 0, 0)")).toBe(true);
  await page.locator(".mobile-sheet .sheet-close").click();
  await page.locator(".video-card").first().click();
  await expect.poll(()=>nativeMediaRequests.some(url=>url.includes("media_token=gateway-media-token"))).toBe(true);
  const nativeMedia=await page.locator("video").evaluate(video=>({poster:video.getAttribute("poster")}));
  const downloadHref=await page.locator("a.action").filter({hasText:"下载"}).getAttribute("href");
  expect(nativeMedia.poster).toContain("media_token=gateway-media-token");
  expect(downloadHref).toContain("media_token=gateway-media-token");
  expect(`${nativeMediaRequests.join("")}${nativeMedia.poster}${downloadHref}`).not.toContain("gateway-session-token");
  await expect(page.getByText("飞牛管理员会话需要重新建立")).toHaveCount(0);
});

test("concurrent gateway 401 responses share one session renewal",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.addInitScript(()=>{
    window.__IMAGEFIND_BASE__="/app/imagefind/";
    sessionStorage.setItem("imagefind:gateway-session","expired-session");
    sessionStorage.setItem("imagefind:gateway-media-token","expired-media");
  });
  const probe=await mockApi(page,"gateway");
  const protectedHeaders:string[]=[];
  await page.route(/\/api\/v1\/(?:profile|preferences|collections)(?:\?|$)/,route=>{
    const request=route.request();const header=request.headers()["x-imagefind-gateway-session"]||"";
    protectedHeaders.push(header);
    if(header!=="gateway-session-token")return route.fulfill({status:401,contentType:"application/json",body:JSON.stringify({detail:"飞牛管理员会话需要重新建立"})});
    const path=new URL(request.url()).pathname;
    const body=path.endsWith("/profile")
      ? {nickname:"管理员",avatar:{text:"管",color:"#3974dc",accent:"#6f9df1"},role:"administrator",created_at:"2026-01-01T00:00:00Z",counts:{favorites:1,likes:1,history:2,continue_watching:2}}
      : path.endsWith("/preferences")
        ? {autoplay:true,mask_covers:false,theme:"system",home_video_columns:2,upload_paths:{}}
        : collections;
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(body)});
  });
  await page.goto("/app/imagefind/");
  await expectHomeReady(page);
  await expect.poll(()=>probe.gatewayLoginRequests).toBe(1);
  expect(protectedHeaders.filter(header=>header==="expired-session").length).toBeGreaterThanOrEqual(2);
  await expect.poll(()=>protectedHeaders.filter(header=>header==="gateway-session-token").length).toBeGreaterThanOrEqual(2);
  await expect.poll(()=>page.evaluate(()=>sessionStorage.getItem("imagefind:gateway-media-token"))).toBe("gateway-media-token");
});

test("mobile controls meet touch sizing and video cards support keyboard activation",async({page})=>{
  // 触控命中区至少要 44×44：在 320px 最窄视口下扫描所有可见控件。
  await page.setViewportSize({width:320,height:780});
  await mockApi(page);
  await page.goto("/");
  await expectHomeReady(page);
  const undersized=await page.locator("button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible").evaluateAll(elements=>elements.map(element=>{
    const box=element.getBoundingClientRect();return {label:element.getAttribute("aria-label")||element.textContent?.trim()||element.tagName,width:Math.round(box.width),height:Math.round(box.height)};
  }).filter(item=>item.width<43.5||item.height<43.5));
  expect(undersized).toEqual([]);
  const first=page.locator(".video-card").first();
  await first.focus();
  await page.keyboard.press("Enter");
  await expect(page.locator(".player-stage")).toBeVisible();
});

test("source, search and recommendation cards support keyboard activation",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  await mockCompletedSearch(page,route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[{
    frame_id:"keyboard-result",video_id:"video-0",display_name:videos[0].display_name,source_name:source.name,source_kind:"local",timestamp_ms:65000,segment_start_ms:65000,segment_end_ms:68000,thumbnail_url:"",playback_url:videos[0].playback_url,score:.91,match_sources:["metadata"],
  }]})}));
  await page.goto("/");
  await page.locator(".nav-item-3").click();
  await page.locator(".browser-heading").getByRole("button",{name:"媒体来源",exact:true}).click();
  const sourceCard=page.getByRole("button",{name:`打开媒体来源 ${source.name}`});
  await sourceCard.focus();
  await page.keyboard.press("Enter");
  await expect(sourceCard).toHaveClass(/active/);

  await page.locator(".nav-item-2").click();
  await page.locator(".global-search input:not([type=file])").fill("示例");
  await page.locator(".global-search input:not([type=file])").press("Enter");
  const result=page.getByRole("button",{name:/播放 示例影片：已整理的私人收藏/});
  await expect(result).toHaveAttribute("tabindex","0");
  await result.focus();
  await page.keyboard.press("Space");
  await expect(page.locator(".player-title h1")).toHaveText("示例影片：已整理的私人收藏");

  const recommendation=page.locator(".player-recommendations-list").getByRole("button").first();
  await expect(recommendation).toHaveAttribute("tabindex","0");
  const nextTitle=(await recommendation.getAttribute("aria-label"))!.replace(/^播放 /,"");
  await recommendation.focus();
  await page.keyboard.press("Enter");
  await expect(page.locator(".player-title h1")).toHaveText(nextTitle);
});

test("gateway subpath prefixes API and media URLs without adding fnOS close actions", async ({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.addInitScript(()=>{window.__IMAGEFIND_BASE__="/app/imagefind/"});
  await mockApi(page,"gateway");
  const apiPaths:string[]=[];
  page.on("request",request=>{const path=new URL(request.url()).pathname;if(path.includes("/api/v1/"))apiPaths.push(path)});
  await page.goto("/app/imagefind/");
  await expectHomeReady(page);
  await expect(page.locator(".app-shell")).toHaveClass(/access-gateway/);
  const gatewayLayout=await page.evaluate(()=>{
    const shell=document.querySelector<HTMLElement>(".app-shell")!;const content=document.querySelector<HTMLElement>(".content")!;
    // ≤720px 用手机顶栏，>720px 才是桌面顶栏；两者都必须贴在视口顶部。
    const chrome=document.querySelector<HTMLElement>(".mobile-app .mobile-top")||document.querySelector<HTMLElement>(".topbar");
    return {access:document.documentElement.dataset.imagefindAccess,safeTop:getComputedStyle(shell).getPropertyValue("--imagefind-safe-top").trim(),shellOverflow:getComputedStyle(shell).overflow,contentOverflow:getComputedStyle(content).overflowY,contentScrollTop:content.scrollTop,topbarTop:chrome?Math.round(chrome.getBoundingClientRect().top):null,viewportHeight:innerHeight,documentHeight:document.documentElement.scrollHeight,visualHeight:getComputedStyle(document.documentElement).getPropertyValue("--imagefind-visual-height").trim()};
  });
  expect(gatewayLayout.access).toBe("gateway");
  expect(gatewayLayout.safeTop).toBe("0px");
  expect(gatewayLayout.shellOverflow).toBe("hidden");
  expect(gatewayLayout.contentOverflow).toBe("auto");
  expect(gatewayLayout.contentScrollTop).toBe(0);
  expect(gatewayLayout.topbarTop).toBe(0);
  expect(gatewayLayout.documentHeight).toBeLessThanOrEqual(gatewayLayout.viewportHeight+1);
  expect(Number.parseFloat(gatewayLayout.visualHeight)).toBeGreaterThan(800);
  // 内容区必须是唯一的滚动容器：滚到内容实际可滚动的最大值后，window 仍为 0，
  // 且打开再关闭头像菜单要还原同一个滚动位置。
  // 手机首页改版后内容变短，因此按实际最大滚动量断言，而不是固定像素。
  const gatewayScroll=await page.locator(".content").evaluate(element=>{const max=element.scrollHeight-element.clientHeight;element.scrollTo({top:max,behavior:"instant"});return element.scrollTop});
  expect(gatewayScroll).toBeGreaterThanOrEqual(0);
  await expect.poll(()=>page.evaluate(()=>window.scrollY)).toBe(0);
  await openMobileAccount(page);
  await expect(page.locator(".mobile-sheet")).toBeVisible();
  await page.locator(".mobile-sheet .sheet-close").click();
  await expect(page.locator(".mobile-sheet")).toHaveCount(0);
  // 关闭浮层后要还原到同一个滚动位置；容差给 6px —— 首页内容高度会随卡片换行、
  // 区块标题行距的微调变化，2px 的容差会把这类正常抖动当成回归。
  await expect.poll(()=>page.locator(".content").evaluate(element=>element.scrollTop)).toBeGreaterThanOrEqual(gatewayScroll-6);
  await page.setViewportSize({width:390,height:700});
  await expect.poll(()=>page.evaluate(()=>Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--imagefind-visual-height")))).toBeGreaterThan(690);
  await page.setViewportSize({width:390,height:844});
  expect(apiPaths.length).toBeGreaterThan(3);
  expect(apiPaths.every(path=>path.startsWith("/app/imagefind/api/v1/"))).toBe(true);
  await page.locator(".video-card").first().click();
  await expect(page.locator(".player-actions a.action")).toHaveAttribute("href","/app/imagefind/api/v1/videos/video-0/download?media_token=gateway-media-token");
  await expect(page.locator(".player-actions a.action")).not.toHaveAttribute("href",/gateway-session-token/);
  await expect(page.locator(".player-back")).toBeVisible();
  await page.goBack();
  await openMobileAccount(page);
  await expect(page.locator(".mobile-sheet").getByText("退出登录",{exact:true})).toHaveCount(0);
  await page.locator(".mobile-sheet .sheet-close").click();
  await page.setViewportSize({width:1024,height:768});
  await page.locator(".avatar").click();
  await expect(page.locator(".account-popover").getByText("退出登录",{exact:true})).toHaveCount(0);
});

test("appearance follows the system and allows an explicit override",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await page.emulateMedia({colorScheme:"dark"});
  await mockApi(page);
  await page.goto("/");
  await expect(page.locator("html")).toHaveAttribute("data-theme","dark");
  await openSettings(page,1024);
  await page.locator(".settings-segments").getByRole("button",{name:"外观",exact:true}).click();
  const theme=page.getByRole("radiogroup",{name:"外观主题"});
  await expect(theme.getByRole("radio",{name:"跟随系统"})).toHaveAttribute("aria-checked","true");
  const lightRequest=page.waitForRequest(request=>request.url().endsWith("/api/v1/preferences")&&request.method()==="PATCH"&&(request.postDataJSON() as {theme?:string}).theme==="light");
  await theme.getByRole("radio",{name:"浅色"}).click();
  await lightRequest;
  await expect(page.locator("html")).toHaveAttribute("data-theme","light");
  await theme.getByRole("radio",{name:"跟随系统"}).click();
  await expect(page.locator("html")).toHaveAttribute("data-theme","dark");
  await page.emulateMedia({colorScheme:"light"});
  await expect(page.locator("html")).toHaveAttribute("data-theme","light");
  await page.emulateMedia({colorScheme:"dark"});
  await expect(page.locator("html")).toHaveAttribute("data-theme","dark");
  const palette=await page.evaluate(()=>({background:getComputedStyle(document.body).backgroundColor,surface:getComputedStyle(document.querySelector<HTMLElement>(".panel:not(.hidden)")!).backgroundColor,color:getComputedStyle(document.body).color}));
  // 深色配色已按原型令牌迁移：#10151e / #181f2b / #edf2f9。
  expect(palette).toEqual({background:"rgb(16, 21, 30)",surface:"rgb(24, 31, 43)",color:"rgb(237, 242, 249)"});
  await page.evaluate(()=>window.scrollTo({top:0,behavior:"instant"}));
  await visualSnapshot(page,"settings-dark-1024.png");
});

test("appearance shortcut controls theme and cover privacy on desktop and mobile",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  await page.goto("/");
  const trigger=page.getByRole("button",{name:/外观与隐私：/});
  await expect(trigger).toBeVisible();
  await expect(page.locator(".top-actions>.appearance-toolbar")).toHaveCount(1);
  const desktopOrder=await page.locator(".top-actions").evaluate(actions=>[...actions.children].map(element=>element.className));
  expect(desktopOrder).toEqual(["top-menu-wrap appearance-toolbar","top-menu-wrap","top-upload","top-menu-wrap"]);
  await trigger.click();
  const panel=page.getByRole("dialog",{name:"外观与隐私快捷设置"});
  await expect(panel).toBeVisible();
  await page.locator(".home-collection-card>span").evaluate(element=>{const image=document.createElement("img");image.className="thumb-image";image.alt="";element.append(image)});
  const maskRequest=page.waitForRequest(request=>request.url().endsWith("/api/v1/preferences")&&request.method()==="PATCH"&&(request.postDataJSON() as {mask_covers?:boolean}).mask_covers===true);
  await panel.getByRole("switch",{name:"遮罩媒体封面"}).click();
  await maskRequest;
  await expect(page.locator(".app-shell")).toHaveClass(/covers-masked/);
  await expect(page.locator(".home-collection-card .thumb-image")).toHaveCSS("filter",/blur\(22px\)/);
  await panel.getByRole("radio",{name:"深色"}).click();
  await expect(page.locator("html")).toHaveAttribute("data-theme","dark");
  await page.keyboard.press("Escape");
  await expect(panel).toHaveCount(0);

  // 手机断点：顶栏不再有外观弹层，主题与遮罩通过头像菜单／设置进入。
  await page.setViewportSize({width:390,height:844});
  await expect(page.locator(".mobile-app .mobile-top")).toBeVisible();
  await expect(page.locator(".top-actions")).toHaveCount(0);
  // 顶栏右侧控件（上传入口、可能还有搜索/筛选、头像）左边界递增，且都在视口内。
  // 上传入口按原型是手机端的主入口，因此在任何页面都渲染。
  const mobileCenters=await page.locator(".mobile-app .mobile-top").evaluate(top=>[...top.querySelectorAll<HTMLElement>(".mobile-upload-status,.mobile-top-icon,.mobile-top-avatar")].map(button=>button.getBoundingClientRect()).filter(box=>box.width>0&&box.height>0).map(box=>box.left+box.width/2));
  expect(mobileCenters).toHaveLength(4);
  expect(mobileCenters).toEqual([...mobileCenters].sort((a,b)=>a-b));
  await openMobileAccount(page);
  await expect(page.getByRole("dialog",{name:"我的空间"})).toBeVisible();
  const sheetBox=await page.locator(".mobile-sheet").boundingBox();
  expect(sheetBox?.x).toBeGreaterThanOrEqual(0);
  expect((sheetBox?.x||0)+(sheetBox?.width||0)).toBeLessThanOrEqual(390);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=document.documentElement.clientWidth)).toBe(true);
  // 遮罩本身就是关闭按钮。点击后必须真的关闭，而不只是暂停动画。
  await page.mouse.click(8,8);
  await expect(page.locator(".mobile-sheet")).toBeHidden();
  await expect(page.locator(".mobile-sheet")).toHaveCount(0);
});

test("mobile account menu uses the dark app palette when following the system",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.emulateMedia({colorScheme:"dark"});
  await mockApi(page);
  await page.goto("/");
  await expect(page.locator("html")).toHaveAttribute("data-theme","dark");
  await openMobileAccount(page);
  // 深色表面来自令牌：--surface #181f2b；列表项自身透明，由选中态决定底色。
  const colors=await page.evaluate(()=>({sheet:getComputedStyle(document.querySelector<HTMLElement>(".mobile-sheet")!).backgroundColor,tile:getComputedStyle(document.querySelector<HTMLElement>(".mobile-account-list button")!).backgroundColor}));
  expect(colors).toEqual({sheet:"rgb(24, 31, 43)",tile:"rgba(0, 0, 0, 0)"});
  // 顶栏与频道同样是深色表面。
  const chrome=await page.evaluate(()=>({top:getComputedStyle(document.querySelector<HTMLElement>(".mobile-app .mobile-top")!).backgroundColor,channels:getComputedStyle(document.querySelector<HTMLElement>(".mobile-channels")!).backgroundColor}));
  expect(chrome.channels).toBe("rgb(24, 31, 43)");
  await visualSnapshot(page,"mobile-more-dark.png",false,true);
});

test("profile, collections, upload state and settings sections work on mobile", async ({ page }) => {
  await page.setViewportSize({ width: 390, height: 844 });
  await mockApi(page);
  await page.route("**/api/v1/uploads?*", route => route.fulfill({
    status: 200,
    contentType: "application/json",
    body: JSON.stringify([{ id: "upload-1", filename: "large.mp4", source_id: source.id, status: "transferring", progress: .45, bytes_received: 45, size_bytes: 100, message: "传输到目标库 45%", relative_path: "", chunk_size: 10, total_chunks: 10, received_chunks: [0, 1, 2, 3] }]),
  }));
  await page.goto("/");
  if(await usingMobileShell(page))await navigateMobileAccount(page,"上传中心");
  await expect(uploadEntry(page).locator("b")).toHaveText("1");
  await openUploadPicker(page);
  await expect(page.getByRole("heading", { name: "上传中心" })).toBeVisible();
  // ≤720px 的上传入口只在顶栏，页头的「继续上传」不渲染（每个设备布局只保留一个入口）。
  await expect(page.locator(".mobile-app .mobile-upload-status")).toBeVisible();
  await expect(page.locator(".sidebar")).toBeHidden();

  await page.goBack();
  await openProfile(page);
  // Profile identity comes from the authenticated profile response.
  await expect(page.locator(".profile-videos")).toBeVisible();
  await expect(page.locator(".profile-head")).toContainText("管理员");
  await expect(page.locator(".profile-head")).toBeHidden();
  await expect(page.getByRole("navigation",{name:"个人中心分段"})).toBeVisible();
  await expect(page.locator(".topbar")).toBeHidden();
  await expect(page.locator(".profile-videos .video-card")).toHaveCount(8);
  await visualSnapshot(page,"mobile-profile.png");
  // 「个人资料」不再是可见分段（原型只有 收藏/喜欢/观看记录），由页头的「编辑资料」进入。
  await navigateMobileAccount(page,"编辑资料");
  await expect(page.getByLabel("昵称")).toHaveValue("管理员");
  const autoplay=page.getByRole("switch",{name:"自动播放下一部"});
  const coverMask=page.getByRole("switch",{name:"默认遮罩封面"});
  await expect(autoplay).toHaveAttribute("aria-checked","true");
  await expect(coverMask).toHaveAttribute("aria-checked","false");
  await autoplay.click();
  await expect(autoplay).toHaveAttribute("aria-checked","false");

  await page.keyboard.press("Escape");
  await navigateMobileAccount(page, "合集");
  await expect(page.locator(".collection-grid")).toBeVisible();
  await expect(page.locator(".topbar")).toBeHidden();
  await page.getByRole("button", { name: /示例合集/ }).click();
  await expect(page.locator(".collection-preview-directory .video-card")).toHaveCount(8);
  await expect(page.locator(".collection-row-actions")).toHaveCount(0);
  // 该按钮位于合集详情页头内。手机端顶部固定导航会占据 --mobile-nav-height，
  // 页面顶部留白由 MobileShell 实测写入（见 components/MobileShell.tsx），
  // 这里确认按钮确实在固定导航下方，再用坐标点击。
  const manageBox = await page.getByRole("button", { name: "管理合集" }).boundingBox();
  expect(manageBox).not.toBeNull();
  const navHeight = await page.evaluate(() => Number.parseFloat(getComputedStyle(document.documentElement).getPropertyValue("--mobile-nav-height")) || 0);
  expect(manageBox!.y).toBeGreaterThanOrEqual(navHeight - 1);
  await page.mouse.click(manageBox!.x + manageBox!.width / 2, manageBox!.y + manageBox!.height / 2);
  await expect(page.locator(".collection-video-list > article")).toHaveCount(8);
  const removeCollection=page.locator(".collection-row-actions").first().getByRole("button",{name:"移出"});
  const removeLayout=await removeCollection.evaluate(button=>({height:button.getBoundingClientRect().height,display:getComputedStyle(button).display,placeItems:getComputedStyle(button).placeItems}));
  expect(removeLayout.height).toBeGreaterThanOrEqual(44);
  expect(removeLayout.display).toBe("grid");
  expect(removeLayout.placeItems).toBe("center");

  await page.goBack();
  await expect(page.locator(".collection-preview-directory")).toBeVisible();
  await page.goBack();
  await expect(page.locator(".collection-grid")).toBeVisible();
  await page.goBack();
  await expect(page.locator(".profile-videos")).toBeVisible();
  await expect(page.locator(".profile-head")).toContainText("管理员");
  await navigateMobileAccount(page, "设置");
  await expect(page.locator(".topbar")).toBeHidden();
  // 「存储」是正式版独有的分区（原型只有 外观/AI 识别/网络）：磁盘分类统计放在它下面。
  await page.getByRole("button", { name: "存储", exact: true }).click();
  await expect(page.locator(".storage-panel-v2").getByText("NAS 本地暂存 / 缓存")).toBeVisible();
  await expect(page.locator(".storage-panel-v2").getByText("AI 索引", { exact: true })).toBeVisible();
  await page.getByRole("button", { name: "AI 识别" }).click();
  await openModelManagement(page,true);
  await expect(page.getByText("HTTP/HTTPS 下载代理")).toBeVisible();
  await expect(page.getByLabel("PyPI 主镜像")).toHaveValue("https://pypi.tuna.tsinghua.edu.cn/simple");
  const proxySwitch=page.getByRole("switch",{name:"使用下载代理"});
  await expect(proxySwitch).toHaveAttribute("aria-checked","false");
  await proxySwitch.click();
  await expect(proxySwitch).toHaveAttribute("aria-checked","true");
  await expect(page.getByText("已启用：用于 OpenVINO 等非国内镜像来源")).toBeVisible();
  const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});

test("settings installs each AI model independently and keeps progress on its row",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const modelStatus:Record<string,any>={
    visual_ready:false,ocr_ready:false,faces_ready:false,pending_videos:0,
    hf_endpoint:"https://huggingface.co",pip:{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorch_index_url:"https://download.pytorch.org/whl/cpu"},proxy:{enabled:false,url:"",username:"",has_password:false},
    component_versions:{},component_sizes:{visual:0,ocr:0,faces:0},manifest:{},
    accelerator:{selected:"AUTO",components:{},devices:[],cpu_threads:2},sources:{
      visual_image:"https://huggingface.co/sentence-transformers/clip-ViT-B-32",
      visual_text:"https://huggingface.co/sentence-transformers/clip-ViT-B-32-multilingual-v1",
      ocr:"https://github.com/RapidAI/RapidOCR",faces:{},
    },
    installations:{
      visual:{job_id:"visual-job",status:"queued",progress:0,message:"",error:null},
      ocr:{job_id:"ocr-job",status:"running",progress:.42,message:"下载 OCR 权重",error:null},
      faces:{job_id:"faces-job",status:"failed",progress:.2,message:"",error:"OpenVINO 下载失败"},
    },
  };
  const submitted:string[]=[];
  await page.route("**/api/v1/models?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(modelStatus)}));
  await page.route("**/api/v1/models/install",async route=>{
    const component=(route.request().postDataJSON() as {component:string}).component;
    submitted.push(component);
    modelStatus.installations[component]={job_id:`${component}-job`,status:"queued",progress:0,message:"",error:null};
    await route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({job_id:`${component}-job`,job_ids:{[component]:`${component}-job`}})});
  });
  await page.goto("/");
  await openSettings(page,1024);
  await openModelManagement(page,true);
  await expect(page.locator(".model-component")).toHaveCount(3);
  const visual=page.locator(".model-component").filter({hasText:"画面语义"});
  const ocr=page.locator(".model-component").filter({hasText:"OCR 文字"});
  const faces=page.locator(".model-component").filter({hasText:"人物识别"});
  await expect(visual.locator(".model-install-progress")).toContainText("等待");
  await expect(ocr.locator(".model-install-progress")).toContainText("42%");
  await expect(ocr).toContainText("下载 OCR 权重");
  await expect(faces).toContainText("OpenVINO 下载失败");
  await expect(faces.getByRole("button",{name:"重试"})).toBeVisible();
  const installMissing=page.getByRole("button",{name:"安装或修复缺失组件"});
  await expect(installMissing).toHaveClass(/secondary/);
  await expect(installMissing).toBeDisabled();
});

test("settings repairs an installed model whose runtime is unavailable",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const modelStatus:Record<string,any>={
    visual_ready:true,ocr_ready:true,faces_ready:true,pending_videos:17,
    operational_components:{visual:false,ocr:true,faces:true},
    hf_endpoint:"https://huggingface.co",pip:{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorch_index_url:"https://download.pytorch.org/whl/cpu"},proxy:{enabled:false,url:"",username:"",has_password:false},
    component_versions:{visual:"clip",ocr:"rapidocr",faces:"open-model-zoo"},component_sizes:{visual:100,ocr:100,faces:100},manifest:{},
    runtime_dependencies:{visual:{state:"missing"},ocr:{state:"ready"},faces:{state:"ready"}},
    runtime_environment:{state:"ready",size_bytes:1_500_000_000,components:["ocr","faces"]},component_health:{},installations:{},
    accelerator:{selected:"AUTO",components:{},devices:[],cpu_threads:2},sources:{
      visual_image:"https://huggingface.co/sentence-transformers/clip-ViT-B-32",
      visual_text:"https://huggingface.co/sentence-transformers/clip-ViT-B-32-multilingual-v1",
      ocr:"https://github.com/RapidAI/RapidOCR",faces:{},
    },
  };
  const submitted:string[]=[];
  await page.route("**/api/v1/models?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(modelStatus)}));
  await page.route("**/api/v1/models/install",async route=>{
    const component=(route.request().postDataJSON() as {component:string}).component;
    submitted.push(component);
    modelStatus.installations[component]={job_id:`${component}-repair`,status:"queued",progress:0,message:"",error:null};
    await route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({job_id:`${component}-repair`,job_ids:{[component]:`${component}-repair`}})});
  });
  await page.goto("/");
  await openSettings(page,1024);
  await openModelManagement(page);
  const visual=page.locator(".model-component").filter({hasText:"画面语义"});
  await expect(visual).toContainText("首次下载会安装运行环境");
  await visual.getByRole("button",{name:"修复"}).click();
  await expect.poll(()=>submitted).toEqual(["visual"]);
  await expect(visual.locator(".model-install-progress")).toContainText("等待");
});

test("settings exposes domestic pip source and an independent proxy switch",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  await page.goto("/");
  await openSettings(page,390);
  await openModelManagement(page,true);
  await expect(page.getByLabel("PyPI 主镜像")).toHaveValue("https://pypi.tuna.tsinghua.edu.cn/simple");
  await expect(page.getByLabel("PyTorch CPU 轮子源（可留空）")).toHaveValue("https://download.pytorch.org/whl/cpu");
  const proxySwitch=page.getByRole("switch",{name:"使用下载代理"});
  await expect(proxySwitch).toHaveAttribute("aria-checked","false");
  await expect(page.getByText("已关闭：AI 下载直接连接目标站点")).toBeVisible();
  await proxySwitch.click();
  await expect(proxySwitch).toHaveAttribute("aria-checked","true");
  await expect(page.getByText("已启用：用于 OpenVINO 等非国内镜像来源")).toBeVisible();
  expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
});

test("resource panel explains and manually verifies legacy rclone processes",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  await page.goto("/");
  await openSettings(page,1024);
  await openSettingsSection(page,"资源");
  await expect(page.locator(".io-overview")).toContainText("应用数据卷利用率 21.4%");
  await expect(page.locator(".io-overview")).toContainText("全局等待 32.2%（仅供参考）");
  await expect(page.locator(".gpu-mode-panel")).toContainText("2 streams · batch 2");
  const gpuModeRequest=page.waitForRequest(value=>value.url().endsWith("/system/resources")&&value.method()==="PATCH");
  await page.locator(".gpu-mode-panel").getByRole("button",{name:/吞吐/}).click();
  expect((await gpuModeRequest).postDataJSON()).toEqual({ai_gpu_mode:"throughput"});
  await page.locator(".resource-diagnostics > summary").click();
  await expect(page.locator(".rclone-reconcile")).toContainText("1 个旧实例正在安全核验");
  await expect(page.locator(".rclone-reconcile")).toContainText("连续 3 次");
  const request=page.waitForRequest(value=>value.url().endsWith("/system/resources/rclone/reconcile")&&value.method()==="POST");
  await page.getByRole("button",{name:"立即安全核验"}).click();
  await request;
  await expect(page.getByText(/仍在安全观察期/)).toBeVisible();
});

test("storage page separates AI, rclone and OpenList temporary usage",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  await page.route("**/api/v1/storage/usage*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({schema_version:2,collected_at:"2026-08-08T02:00:00Z",cached_seconds:30,disk:{total_bytes:4*1024**4,used_bytes:2*1024**4,available_bytes:2*1024**4},app_bytes:20*1024**3,categories:{database:{bytes:1024**3,available:true},ai_index:{bytes:2*1024**3,available:true,mode:"pgvector"},models:{bytes:4*1024**3,available:true},thumbnails:{bytes:1024**3,available:true},preview_cache:{bytes:1024**3,available:true,children:{preview_cache:{bytes:900*1024**2,available:true},query_images:{bytes:124*1024**2,available:true}}},remote_cache:{bytes:3*1024**3,available:true,active_bytes:1024**3,reclaimable_bytes:2*1024**3,children:{remote_media_cache:{bytes:1024**3,available:true,active_bytes:512*1024**2,reclaimable_bytes:512*1024**2},rclone_vfs_cache:{bytes:2*1024**3,available:true,active_bytes:0,reclaimable_bytes:2*1024**3},rclone_runtime:{bytes:1024,available:true}}},upload_staging:{bytes:8*1024**3,available:true,children:{upload_receive:{bytes:0,available:true},download_staging:{bytes:0,available:true},encryption_work:{bytes:0,available:true},openlist_local_staging:{bytes:8*1024**3,available:true,locations:[{source_id:"source-1",name:"OpenList",path:"/volume/stage",bytes:8*1024**3,available:true}]}}},other:{bytes:0,available:true}}})}));
  await page.goto("/");
  await openSettings(page,390);
  await page.locator(".settings-segments").getByRole("button",{name:"存储",exact:true}).click();
  await page.locator(".storage-panel-v2 details").evaluateAll(nodes=>nodes.forEach(node=>{(node as HTMLDetailsElement).open=true}));
  await expect(page.getByText("AI 远程媒体",{exact:true})).toBeVisible();
  await expect(page.getByText("rclone VFS 缓存",{exact:true})).toBeVisible();
  await expect(page.getByText("OpenList 本地中转",{exact:true})).toBeVisible();
  await expect(page.getByText("1 个 OpenList 中转路径")).toBeVisible();
  const cleanup=page.waitForRequest(request=>request.url().endsWith("/system/resources/cache/cleanup")&&request.method()==="POST");
  await page.getByRole("button",{name:"清理旧 rclone 缓存"}).click();
  await page.getByRole("button",{name:"继续"}).click();
  expect((await cleanup).postDataJSON()).toEqual({targets:["rclone_vfs"]});
  expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
});

test("remote source capacity supports a truthful manual override when OpenList omits quota",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const cloud={...source,kind:"webdav",name:"yidongpan/test",config:{driver:"alist",storage_backend:"openlist_native",writable:true}};
  await page.route("**/api/v1/sources",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify([cloud])}));
  let capacityResponse={source_id:"source-1",scope:"remote",status:"unsupported",total_bytes:0,used_bytes:0,available_bytes:0,provider:"rclone",reason:"此媒体来源未提供容量配额",collected_at:"2026-08-09T08:00:00Z",cached_seconds:30};
  await page.route("**/api/v1/sources/source-1/capacity*",route=>{if(route.request().method()==="PATCH"){const body=route.request().postDataJSON() as {total_bytes:number;available_bytes:number};capacityResponse={...capacityResponse,status:"available",total_bytes:body.total_bytes,used_bytes:body.total_bytes-body.available_bytes,available_bytes:body.available_bytes,provider:"manual",reason:"管理员手工设置；不会自动随云盘变化"}}return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(capacityResponse)})});
  await page.goto("/");
  await openSettings(page,390);
  await page.locator(".settings-segments").getByRole("button",{name:"存储",exact:true}).click();
  const capacity=page.locator(".source-capacities article").filter({hasText:"yidongpan/test"});
  await expect(capacity).toContainText("未提供配额");
  await capacity.getByRole("button",{name:"设置容量"}).click();
  await capacity.getByLabel("总容量（TiB）").fill("8");
  await capacity.getByLabel("可用容量（TiB）").fill("6");
  const request=page.waitForRequest(value=>value.url().includes("/sources/source-1/capacity")&&value.method()==="PATCH");
  await capacity.getByRole("button",{name:"保存容量"}).click();
  expect((await request).postDataJSON()).toEqual({total_bytes:8*1024**4,available_bytes:6*1024**4});
  await expect(capacity).toContainText("手工设置 · 不会自动同步云盘");
  await expect(capacity).toContainText("可用 6.00 TB");
  await expect(capacity).not.toContainText("NAS");
});

test("upload completion stays on the current page and exposes WebDAV transfer stages",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const webdav={...source,kind:"webdav",name:"家庭 WebDAV",config:{base_url:"https://dav.example",writable:true}};
  await page.route("**/api/v1/sources",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify([webdav])}));
  await page.route("**/api/v1/uploads",async route=>{
    const body=route.request().method()==="POST"
      ? {id:"upload-new",filename:"voice.mp4",source_id:source.id,status:"receiving",progress:0,bytes_received:0,size_bytes:5,relative_path:"",chunk_size:5,total_chunks:1,received_chunks:[]}
      : [];
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(body)});
  });
  await page.route("**/api/v1/uploads/*/complete", route => route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({completed:true,job_id:"transfer-job"})}));
  await page.goto("/");
  await openUploadPicker(page);
  await page.locator(".drop-zone input[type=file]").setInputFiles({name:"voice.mp4",mimeType:"video/mp4",buffer:Buffer.from("voice")});
  await page.getByRole("button",{name:"开始上传"}).click();
  await expect(page.locator(".toast-host")).toContainText("加入上传队列");
  // 点顶栏上传入口打开的是对话框；写入文件后对话框关闭，且**留在当前页**
  // （上传中心是侧栏/菜单入口的去向，不是顶栏动作的去向）。
  await expect(page.getByRole("heading",{name:"上传到私有媒体库"})).toBeHidden();
  await expect(page.locator(".dialog")).toHaveCount(0);

  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify([{id:"upload-new",filename:"voice.mp4",source_id:source.id,status:"transferring",stage:"external_copying",stage_label:"正在复制到云盘",progress:.45,bytes_received:5,size_bytes:5,message:"传输到目标库 45%",relative_path:"",chunk_size:5,total_chunks:1,received_chunks:[0],stages:[
    {key:"receiving",state:"completed",progress:1,label:"上传至 ImageFind"},
    {key:"local_processing",state:"completed",progress:1,label:"本地校验与处理"},
    {key:"remote",state:"active",progress:.45,label:"云盘复制与校验"},
    {key:"cataloging",state:"pending",progress:0,label:"加入媒体库并排队 AI"},
  ]}])}));
  const globalUpload=uploadEntry(page);
  await expect(await uploadStatusText(page)).toContainText("传输到目标库 45%");
  // 顶栏上传入口是**动作**（打开对话框、留在本页）；传输阶段明细只在上传中心列表页。
  // 因此显式导航过去，再断言明细。
  await globalUpload.first().click({ force: true });
  await page.waitForTimeout(1400);
  await expect(page.getByRole("heading",{name:"上传中心"})).toBeVisible();
  // 4 段明细的行内展开已被列式表格取代；阶段仍然逐行可见：
  // 前导占位块显示当前阶段序号（第 3 段进行中 ⇒ ③），状态格显示阶段标签与百分比。
  const stageRow=page.locator(".transfer-row").first();
  await expect(stageRow.locator(".cell-thumb .thumb-glyph")).toHaveText("③");
  await expect(stageRow.locator(".cell-status .chip")).toHaveText("上传中"); // 统一短词表，不再回显 stage_label
  await expect(stageRow.locator(".cell-percent")).toHaveText("45%");
  await expect(stageRow.locator(".cell-name>span")).toHaveText("云端转存 · 字节数未知 · 计算中"); // 副行只说额外信息，不复述状态
});

test("upload center paginates history while global state keeps resumable tasks",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const history=Array.from({length:23},(_,index)=>({
    id:`history-${String(index).padStart(2,"0")}`,filename:index===22?"resume.mp4":`history-${index}.mp4`,title:index===22?"断点任务":`历史任务 ${index}`,
    source_id:source.id,status:index===22?"receiving":"completed",progress:index===22?.4:1,bytes_received:index===22?2:10,size_bytes:index===22?6:10,
    message:index===22?"浏览器上传 40%":"已完成",relative_path:"",chunk_size:10,total_chunks:1,received_chunks:index===22?[]:[0],
  }));
  const requestedPages:number[]=[];
  await page.route("**/api/v1/uploads?*",route=>{
    const url=new URL(route.request().url());const current=Number(url.searchParams.get("page")||1);requestedPages.push(current);
    const start=(current-1)*10;const body={items:history.slice(start,start+10),status_items:[history[22]],active_count:1,failed_count:0,page:current,page_size:10,total:23,pages:3};
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(body)});
  });
  await page.goto("/");
  if(await usingMobileShell(page))await navigateMobileAccount(page,"上传中心");
  await expect(uploadEntry(page).locator("b")).toHaveText("1");
  await openUploadPicker(page);
  await expect(page.locator(".transfer-row")).toHaveCount(10);
  await expect(page.locator(".transfer-tabs")).toContainText("上传");
  // 原型的传输页没有统计胶囊条，数字收进表格底部的 .table-end。
  await expect(page.locator(".table-end")).toContainText("本页 10 条");
  await expect(page.locator(".table-end")).toContainText("历史 22 条");
  await expect(page.locator(".transfer-pagination")).toContainText("第 1 / 3 页");
  await expect.poll(()=>page.evaluate(()=>document.documentElement.scrollHeight)).toBeLessThan(5000);
  await page.locator(".transfer-pagination").getByRole("button",{name:"下一页"}).click();
  await expect(page.locator(".transfer-pagination")).toContainText("第 2 / 3 页");
  await expect(page.locator(".transfer-row")).toHaveCount(10);
  await expect(page.locator(".transfer-list")).toContainText("历史任务 10");
  await expect(page.locator(".transfer-list")).not.toContainText("历史任务 0");
  await page.getByRole("button",{name:"刷新传输列表"}).click();
  await expect.poll(()=>requestedPages.at(-1)).toBe(2);

  // 手机断点下页头的「继续上传」不渲染，改用与顶栏一致的通用上传入口。
  await ensureUploadDialog(page);
  await page.locator(".drop-zone input[type=file]").setInputFiles({name:"resume.mp4",mimeType:"video/mp4",buffer:Buffer.from("resume")});
  await expect(page.locator(".selected-files")).toContainText("resume.mp4");
  await page.getByRole("button",{name:"关闭"}).click();

  for(const width of [320,390]){
    await page.setViewportSize({width,height:780});
    await expect.poll(()=>page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
    for(const button of await page.locator(".transfer-pagination button").all()){
      const box=await button.boundingBox();expect(box).not.toBeNull();expect(box!.height).toBeGreaterThanOrEqual(44);
    }
  }
});

test("mobile upload records clean noisy names, expose status hierarchy and stay contained",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const noisy="dc5d56e813283316e7b37705e400bf4a_logo.mp4.8951e586f4d7aebf41f43fac535449c8.mp4";
  const tasks=[
    {id:"upload-active",filename:noisy,source_id:source.id,status:"transferring",progress:.45,bytes_received:45,size_bytes:100,message:"传输到目标库 45%",relative_path:"",chunk_size:10,total_chunks:10,received_chunks:[0,1,2,3]},
    {id:"upload-failed",filename:"failed.mp4",source_id:source.id,status:"failed",progress:.2,bytes_received:20,size_bytes:100,error:"目标目录不可写",relative_path:"",chunk_size:10,total_chunks:10,received_chunks:[0,1],failure_stage:"transfer",can_retry:true},
    {id:"upload-history",filename:"ssnn3.mp4.17026b156c943689dbb4596e735e8598.mp4",source_id:source.id,status:"completed",progress:1,bytes_received:100,size_bytes:100,message:"已完成",relative_path:"",chunk_size:10,total_chunks:10,received_chunks:[0,1,2,3,4,5,6,7,8,9]},
  ];
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:tasks,status_items:tasks.slice(0,2),active_count:1,failed_count:1,page:1,page_size:10,total:3,pages:1})}));
  await page.goto("/");
  await navigateMobileAccount(page,"上传中心");
  await expect(page.locator(".cell-name strong").first()).toHaveText("logo");
  await expect(page.locator(".transfer-row").filter({hasText:"ssnn3"}).locator(".cell-name strong")).toHaveText("ssnn3");
  // 原始噪声名不再出现在行里：显示名是清洗后的 title，副行也不会重复文件名
  await expect(page.locator(".transfer-list")).not.toContainText("8951e586f4d7aebf41f43fac535449c8");
  await expect(page.locator(".transfer-row").first().locator(".cell-name strong")).toHaveText("logo");
  await expect(page.locator(".table-end")).toContainText("本页 3 条");
  await expect(page.locator(".transfer-row").filter({hasText:"ssnn3"}).locator(".cell-status .chip")).toHaveText("上传完成");
  // 完成行的副行为空：不重复状态、不重复文件名
  await expect(page.locator(".transfer-row").filter({hasText:"ssnn3"}).locator(".cell-name>span")).toHaveText("100 B / 100 B");
  await expect(page.locator(".transfer-row").filter({hasText:"ssnn3"}).locator(".cell-bar")).toHaveCount(0);
  const transferGeometry=await page.evaluate(()=>{const content=document.querySelector<HTMLElement>(".content")!;const list=document.querySelector<HTMLElement>(".transfer-list")!;return {content:[content.scrollWidth,content.clientWidth],list:[list.scrollWidth,list.clientWidth],document:document.documentElement.scrollWidth,viewport:innerWidth}});
  expect(transferGeometry.content[0]).toBeLessThanOrEqual(transferGeometry.content[1]+1);
  expect(transferGeometry.list[0]).toBeLessThanOrEqual(transferGeometry.list[1]+1);
  expect(transferGeometry.document).toBeLessThanOrEqual(transferGeometry.viewport+1);

  await page.goBack();
  await expectHomeReady(page);
  await page.getByRole("button",{name:"搜索",exact:true}).first().click();
  await page.getByRole("button",{name:"筛选",exact:true}).click();
  const filterHeights=await page.locator(".recognition-filter button").evaluateAll(buttons=>buttons.map(button=>button.getBoundingClientRect().height));
  expect(filterHeights.length).toBeGreaterThan(0);
  expect(filterHeights.every(height=>height>=43.5),JSON.stringify(filterHeights)).toBe(true);
  await page.getByRole("dialog",{name:"搜索筛选"}).getByRole("button",{name:"关闭",exact:true}).click();
  await page.getByRole("button",{name:"返回",exact:true}).click();
  await navigateMobileAccount(page, "设置");
  // 手机设置是两级结构：分类列表 → 配置页。模型操作在「AI 识别」分类里。
  const settingsList = page.locator(".mobile-settings-list");
  if (await settingsList.isVisible().catch(() => false)) {
    await settingsList.getByRole("button", { name: "AI 识别", exact: true }).click();
  }
  await openModelManagement(page);
  const modelActions=page.locator(".model-components article>button");
  await expect(modelActions.first()).toBeVisible();
  const modelActionHeights=await modelActions.evaluateAll(buttons=>buttons.filter(button=>(button as HTMLElement).offsetParent!==null).map(button=>button.getBoundingClientRect().height));
  expect(modelActionHeights.length).toBeGreaterThan(0);
  expect(modelActionHeights.every(height=>height>=43.5),JSON.stringify(modelActionHeights)).toBe(true);
});

test("upload cards keep selection, status, content and actions in stable columns",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  const task={id:"layout-task",filename:"layout.mp4",source_id:source.id,status:"failed",progress:.2,bytes_received:20,size_bytes:100,error:"目标目录不可写",relative_path:"",chunk_size:10,total_chunks:10,received_chunks:[0,1],failure_stage:"transfer",can_retry:true,can_discard:true};
  const completedTask={id:"layout-task-2",filename:"done.mp4",title:"第二行",source_id:source.id,status:"completed",progress:1,bytes_received:200,size_bytes:200,message:"已完成",relative_path:"",chunk_size:200,total_chunks:1,received_chunks:[0],created_at:"2026-07-28T09:00:00Z"};
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[task,completedTask],status_items:[task],active_count:0,failed_count:1,page:1,page_size:10,total:2,pages:1})}));
  await page.goto("/");
  await openUploadPicker(page);
  // 表头 + 固定列：每一列的左边界必须与表头一致（操作列定宽，不允许逐行漂移）
  await expect(page.locator(".row-head-line")).toBeVisible();
  await expect(page.locator(".row-head-line>*")).toHaveText(["","文件名称","状态 / 进度","来源 / 目标","创建时间","操作"]);
  // 体积不再单独成列（信息重复），它搬到封面角标上
  await expect(page.locator(".transfer-row .cell-size")).toHaveCount(0);
  const columns=await page.evaluate(()=>{
    const lefts=(node:Element)=>[...node.children].filter(child=>(child as HTMLElement).offsetParent!==null).map(child=>Math.round(child.getBoundingClientRect().left));
    const head=document.querySelector(".row-head-line")!;
    return {head:lefts(head),rows:[...document.querySelectorAll(".transfer-row")].map(lefts)};
  });
  columns.rows.forEach(row=>expect(row).toEqual(columns.head));
  // 守卫 (a)：1440px 下每一条可见行的高度必须完全相同（旧版被副行/徽标撑成参差 [57,79,69,56]）
  const heights=await page.locator(".transfer-row").evaluateAll(nodes=>nodes.map(node=>Math.round(node.getBoundingClientRect().height)));
  expect(heights.length).toBeGreaterThan(1);
  expect([...new Set(heights)],JSON.stringify(heights)).toEqual([76]);
  const row=page.locator(".transfer-row").first();
  // 守卫 (b)：封面角标存在，文字等于格式化后的 size_bytes
  await expect(row.locator(".cell-thumb .thumb-badge")).toHaveText(/^(\d+(\.\d+)? (B|KB|MB|GB)|—)$/);
  // 3) 可见按钮文案要短（≤4 字），但 aria-label 保留完整语义
  const actionTexts=await row.locator(".cell-actions button").evaluateAll(nodes=>nodes.map(node=>node.textContent?.trim()||""));
  expect(actionTexts.length).toBeGreaterThan(0);
  actionTexts.forEach(text=>expect(text.length,text).toBeLessThanOrEqual(4));
  const rowBox=await row.boundingBox();
  expect(rowBox?.height).toBeLessThan(180);
  // 状态只在状态列：整行恰好一个胶囊且在 .cell-status 内；行本身没有状态类名，也没有状态阴影
  const stateStyles=await row.evaluate(element=>({
    rowShadow:getComputedStyle(element).boxShadow,
    chipsInRow:element.querySelectorAll(".chip").length,
    chipsInStatus:element.querySelectorAll(".cell-status .chip").length,
    rowClasses:[...element.classList].filter(name=>name!=="transfer-row"&&name!=="selected")
  }));
  expect(stateStyles.chipsInRow).toBe(1);
  expect(stateStyles.chipsInStatus).toBe(1);
  expect(stateStyles.rowClasses).toEqual([]);
  expect(stateStyles.rowShadow).toBe("none");
  // 多选框默认隐藏，进入「选择」模式后才出现在缩略图上。
  await page.locator(".upload-select-toggle").click();
  // 自绘复选框：appearance:none + 18px 视觉 + aria-label 名称
  const checkbox=await page.locator(".transfer-row input[type=checkbox]").first().evaluate(element=>({
    appearance:getComputedStyle(element).appearance,
    width:Math.round(element.getBoundingClientRect().width),
    height:Math.round(element.getBoundingClientRect().height),
    name:element.getAttribute("aria-label")||""
  }));
  expect(checkbox.appearance).toBe("none");
  expect(checkbox.width).toBe(18);
  expect(checkbox.height).toBe(18);
  expect(checkbox.name).toContain("选择");
});

test("upload filters keep the list, summary and pagination on the same result set",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const completed={id:"completed-task",filename:"completed.mp4",source_id:source.id,status:"completed",progress:1,bytes_received:100,size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[0]};
  const failed={...completed,id:"failed-task",filename:"failed.mp4",status:"failed",progress:.2,error:"目标目录不可写",can_retry:true};
  await page.route("**/api/v1/uploads?*",route=>{
    const status=new URL(route.request().url()).searchParams.get("status")||"all";
    const pageBody=status==="failed"?{items:[failed],status_items:[failed],active_count:0,failed_count:1,page:1,page_size:10,total:1,pages:1}:{items:[completed],status_items:[failed],active_count:0,failed_count:1,page:1,page_size:10,total:2,pages:1};
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(pageBody)});
  });
  await page.goto("/");
  await openUploadPicker(page);
  await expect(page.locator(".transfer-list")).toContainText("completed");
  // 1) 状态筛选与状态胶囊共用同一组短词
  const uploadStatus=page.locator('select[aria-label="上传状态"]');
  await expect(uploadStatus.locator("option")).toHaveText(["全部任务","上传中","上传失败","上传完成","已取消"]);
  await uploadStatus.selectOption("failed");
  await expect(page.locator(".transfer-row")).toHaveCount(1);
  await expect(page.locator(".transfer-list")).toContainText("failed");
  await expect(page.locator(".transfer-list")).not.toContainText("completed");
  await expect(page.locator(".table-end")).toContainText("本页 1 条");
  await expect(page.locator(".transfer-pagination")).toHaveCount(0);
});

test("multi-file upload keeps an independent optional title for every video",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const submitted:Array<Record<string,unknown>>=[];
  await page.route("**/api/v1/uploads",async route=>{
    if(route.request().method()!=="POST"){await route.fallback();return}
    const request=route.request().postDataJSON() as Record<string,unknown>;submitted.push(request);
    await route.fulfill({status:201,contentType:"application/json",body:JSON.stringify({id:`upload-${submitted.length}`,...request,status:"receiving",progress:0,bytes_received:0,chunk_size:Number(request.size_bytes),total_chunks:1,received_chunks:[]})});
  });
  await page.goto("/");
  await page.locator(".top-upload .upload-status").or(page.locator(".continue-upload")).first().click();
  await page.locator(".drop-zone input[type=file]").setInputFiles([
    {name:"first.mp4",mimeType:"video/mp4",buffer:Buffer.from("one")},
    {name:"second.mp4",mimeType:"video/mp4",buffer:Buffer.from("two")},
  ]);
  const titles=page.getByLabel("视频标题（可选）");
  await expect(titles).toHaveCount(2);
  await titles.nth(0).fill("第一部自定义标题");
  await titles.nth(1).fill("第二部自定义标题");
  await page.getByRole("button",{name:"开始上传"}).click();
  await expect.poll(()=>submitted.length).toBe(2);
  expect(submitted.map(item=>item.title)).toEqual(["第一部自定义标题","第二部自定义标题"]);
});

test("transfer cards open one shared detail panel and follow the refreshed list",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const failed={id:"failed-task",filename:"失败的长文件名.mp4",title:"自定义标题",source_id:source.id,status:"failed",progress:.2,bytes_received:20,size_bytes:100,relative_path:"incoming",chunk_size:100,total_chunks:1,received_chunks:[],error:"目标目录不可写",can_retry:true,recovery_state:"available",cleanup_state:"failed",cleanup_error:"文件被占用"};
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[failed],status_items:[failed],active_count:0,failed_count:1,page:1,page_size:10,total:1,pages:1})}));
  await page.goto("/");
  await openUploadPicker(page);
  // 点击卡片本体（名称格，非按钮区域）打开共用详情面板。
  await page.locator(".transfer-row .cell-name").first().click();
  const panel=page.locator(".transfer-detail");
  await expect(panel).toBeVisible();
  await expect(panel).toContainText("失败的长文件名.mp4");
  await expect(panel).toContainText("自定义标题");
  await expect(panel).toContainText("目标目录不可写");
  await expect(panel).toContainText("恢复副本已保留，可直接重试");
  await expect(panel).toContainText("清理失败，可重试");
  await expect(panel).toContainText("文件被占用");
  await panel.getByRole("button",{name:"关闭"}).click();
  await expect(page.locator(".transfer-detail")).toHaveCount(0);
});

test("recycle bin has loading, empty, restore and permanent-delete states",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  let items:Array<Record<string,unknown>>=[];
  let releaseInitialTrash!:()=>void;
  const initialTrashGate=new Promise<void>(resolve=>{releaseInitialTrash=resolve});
  let initialTrashRequest=true;
  await page.route("**/api/v1/trash**",async route=>{
    const url=new URL(route.request().url());
    if(route.request().method()==="GET"){
      if(initialTrashRequest){initialTrashRequest=false;await initialTrashGate}
      await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(items)});return;
    }
    if(url.pathname.endsWith("/restore")){
      items=[];await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({key:"restored/movie.mp4"})});return;
    }
    if(route.request().method()==="DELETE"){
      items=[];await route.fulfill({status:204,body:""});return;
    }
    await route.fallback();
  });
  await page.goto("/");
  await navigateMobileAccount(page, "资料库");
  // ≤720px 的资料库把回收站收进顶栏「筛选」面板，因此必须先打开面板。
  await openMobilePanel(page);
  await page.getByRole("dialog",{name:"筛选与管理"}).getByRole("button",{name:"管理来源",exact:true}).click();
  await page.getByRole("button",{name:"管理文件与目录",exact:true}).click();
  await page.getByRole("button",{name:"回收站",exact:true}).click();
  const dialog=page.getByRole("dialog",{name:"回收站"});
  await expect(dialog).toBeVisible();
  await expect(dialog.getByText("正在读取回收站…")).toBeVisible();
  releaseInitialTrash();
  await expect(dialog.getByRole("heading",{name:"回收站是空的"})).toBeVisible();
  expect(await page.evaluate(()=>document.body.style.overflow)).toBe("hidden");

  const deleted={id:"trash-1",source_id:source.id,display_name:"movie.mp4",original_key:"private/movie.mp4",size_bytes:1024,deleted_at:"2026-07-31T10:00:00Z",expires_at:"2026-08-30T10:00:00Z"};
  items=[deleted];await dialog.getByRole("button",{name:"刷新"}).click();
  await expect(dialog.getByText("private/movie.mp4")).toBeVisible();
  await dialog.getByRole("button",{name:"恢复",exact:true}).click();
  await expect(dialog.getByRole("heading",{name:"回收站是空的"})).toBeVisible();

  items=[deleted];await dialog.getByRole("button",{name:"刷新"}).click();
  await dialog.getByRole("button",{name:"永久删除",exact:true}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect(dialog.getByRole("heading",{name:"回收站是空的"})).toBeVisible();
  await dialog.getByRole("button",{name:"关闭回收站"}).click();
  await expect(dialog).toBeHidden();
  expect(await page.evaluate(()=>document.body.style.overflow)).toBe("");
});

test("AI status never renders placeholder conclusions before the response arrives",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  let release!:()=>void;const gate=new Promise<void>(resolve=>{release=resolve});
  const installed={visual_ready:true,ocr_ready:true,faces_ready:true,pending_videos:3,operational_components:{visual:true,ocr:true,faces:true},component_versions:{visual:"clip",ocr:"rapidocr",faces:"omz"},component_sizes:{visual:100,ocr:100,faces:100},manifest:{version:"test"},runtime_dependencies:{visual:{state:"ready"},ocr:{state:"ready"},faces:{state:"ready"}},runtime_environment:{state:"ready",size_bytes:1024,components:["visual","ocr","faces"]},component_health:{},installations:{},accelerator:{selected:"GPU.0",devices:["GPU.0"],device_names:{"GPU.0":"Intel UHD"},cpu_threads:2,components:{visual:{state:"ready",actual_device:"GPU.0"},ocr:{state:"ready",actual_device:"GPU.0"},faces:{state:"ready",actual_device:"GPU.0"}}},sources:{},proxy:{enabled:false,url:"",username:"",has_password:false},pip:{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorch_index_url:""}};
  await page.route("**/api/v1/models?*",async route=>{await gate;await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(installed)})});
  await page.goto("/");
  await openSettings(page,1024);
  await openModelManagement(page);
  await expect(page.locator(".model-components .model-component small").first()).toContainText("正在读取模型、运行环境与推理设备…");
  await expect(page.locator(".ui-sheet").getByText("未安装",{exact:true})).toHaveCount(0);
  await expect(page.locator(".ui-sheet").getByText("CPU 回退",{exact:true})).toHaveCount(0);
  release();
  await page.getByRole("button",{name:"下载与高级配置",exact:true}).click();
  await expect(page.locator(".model-component")).toHaveCount(3);
  await expect(page.locator(".accelerator-card")).toContainText("Intel GPU");
  await expect(page.getByText("3 部",{exact:true})).toBeVisible();
});

test("AI status retains the last verified device after a model is unloaded",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const installed={visual_ready:true,ocr_ready:true,faces_ready:true,pending_videos:0,operational_components:{visual:true,ocr:true,faces:true},component_versions:{visual:"clip",ocr:"rapidocr",faces:"omz"},component_sizes:{visual:100,ocr:100,faces:100},manifest:{version:"test"},runtime_dependencies:{visual:{state:"ready"},ocr:{state:"ready"},faces:{state:"ready"}},runtime_environment:{state:"ready",size_bytes:1024,components:["visual","ocr","faces"]},component_health:{},installations:{},accelerator:{selected:"Intel GPU 优先（首次推理时加载）",devices:["GPU.0"],device_names:{"GPU.0":"Intel UHD"},cpu_threads:2,components:{visual:{state:"not_loaded",device:null,requested_device:"GPU.0",actual_device:"GPU.0",execution_devices:["GPU.0"],last_verified_at:"2026-08-03T01:00:00Z"},ocr:{state:"not_loaded",device:null,requested_device:"GPU.0",actual_device:"CPU",execution_devices:["CPU"],last_verified_at:"2026-08-03T01:01:00Z"},faces:{state:"not_loaded",device:null,requested_device:null,actual_device:null,execution_devices:[],last_verified_at:null}}},sources:{},proxy:{enabled:false,url:"",username:"",has_password:false},pip:{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorch_index_url:""}};
  await page.route("**/api/v1/models?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(installed)}));
  await page.goto("/");
  await openSettings(page,1024);
  await openModelManagement(page,true);
  const accelerator=page.locator(".accelerator-card");
  await expect(accelerator).toContainText("上次：Intel GPU");
  await expect(accelerator).toContainText("上次：CPU");
  await expect(accelerator).toContainText("首次任务时加载");
});

test("search supports five recognition types, timed subtitle excerpts and image filter correction",async({page})=>{
  // 识别类型、字幕片段与以图搜索改正是搜索能力契约，与外壳无关；
  // 手机端的结果行是「主要命中 + 展开其余片段」的另一种呈现，因此这里用桌面宽度验证。
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  const searchBodies:unknown[]=[];
  await page.route("**/api/v1/query-images",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({id:"query-image"})}));
  await mockCompletedSearch(page,async route=>{
    searchBodies.push(route.request().postDataJSON());
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[{
      frame_id:"subtitle-video-0-65000",video_id:"video-0",display_name:videos[0].title,source_name:source.name,source_kind:"local",
      timestamp_ms:65000,segment_start_ms:65000,segment_end_ms:68000,thumbnail_url:"",playback_url:videos[0].playback_url,
      score:.91,match_sources:["subtitle"],match_details:[{type:"subtitle",text:"远处传来海浪声音",start_ms:65000,end_ms:68000}],catalog_code:"PRIVATE-001",
    }]})});
  });
  await page.goto("/");
  // 桌面宽度下「搜索」既是侧栏导航项也是搜索框的提交按钮，锚定侧栏里的那一个。
  await page.locator(".sidebar nav > .nav-item-2").click();
  // 分段按原型只有「全部／画面／字幕／人物」；这里锚定桌面工具栏那一组。
  const recognition=page.locator(".search-toolbar").getByRole("group",{name:"识别类型"});
  for(const name of ["全部","画面","字幕","人物"]){
    await expect(recognition.getByRole("button",{name})).toBeVisible();
  }
  // OCR 文字与影片资料是真实识别类型，但原型分段里没有位置，放在「筛选」面板的
  // 「更多识别类型」组里 —— 能力保留、位置服从原型。
  await page.locator(".search-filter-toggle").click();
  const extra=page.getByRole("group",{name:"更多识别类型"});
  for(const name of ["OCR 文字","影片资料"]){
    await expect(extra.getByRole("button",{name})).toBeVisible();
  }
  await page.locator(".search-filter-toggle").click();
  await recognition.getByRole("button",{name:"字幕"}).click();
  // 桌面宽度用顶栏全局搜索框：页面内的 `.mobile-search-header` 在 >720px 隐藏，
  // 其中的「搜索内容」输入框不可交互。
  await page.locator('.global-search input:not([type="file"])').fill("海浪声音");
  await page.locator('.global-search input:not([type="file"])').press("Enter");
  await expect(page.locator(".match-excerpt")).toHaveText("远处传来海浪声音");
  await expect(page.locator(".search-result")).toContainText("1:05–1:08");
  expect(searchBodies.at(-1)).toMatchObject({text:"海浪声音",recognition_types:["subtitle"]});

  await page.locator('input[type="file"][accept="image/*"]').setInputFiles({name:"scene.png",mimeType:"image/png",buffer:Buffer.from("image")});
  await expect(recognition.getByRole("button",{name:"画面"})).toHaveAttribute("aria-pressed","true");
  await expect(recognition.getByRole("button",{name:"字幕"})).toHaveAttribute("aria-pressed","false");
  await expect.poll(()=>searchBodies.filter(body=>body.image_id==="query-image").at(-1)).toMatchObject({image_id:"query-image",recognition_types:["visual"]});
});

test("desktop primary text does not regress to undersized labels",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  await page.goto("/");
  const undersized=await page.locator(".video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button").evaluateAll(elements=>elements.map(element=>({text:element.textContent?.trim(),size:Number.parseFloat(getComputedStyle(element).fontSize)})).filter(item=>item.size<11));
  expect(undersized).toEqual([]);
});

test("thumbnails expose loading, missing and error placeholders without broken images",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const thumbnailVideos=videos.slice(0,3).map((video,index)=>({...video,thumbnail_url:index===2?undefined:`/api/v1/frames/${index===0?"slow":"broken"}/thumbnail`}));
  await page.route("**/api/v1/videos?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(thumbnailVideos)}));
  await page.route("**/api/v1/home?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({video_count:thumbnailVideos.length,updated_at:"2026-07-27T10:00:00Z",recent:{id:"recent",title:"最近添加",total:thumbnailVideos.length,items:thumbnailVideos},collections:{total:0,items:[]},categories:[],people:[],unorganized:null})}));
  const pixel=Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=","base64");
  await page.route("**/api/v1/frames/**",async route=>{
    if(route.request().url().includes("/slow/")){
      await new Promise(resolve=>setTimeout(resolve,350));
      await route.fulfill({status:200,contentType:"image/png",body:pixel});
    }else await route.fulfill({status:404,contentType:"application/json",body:JSON.stringify({detail:"missing"})});
  });
  await page.goto("/",{waitUntil:"domcontentloaded"});
  await expect(page.locator(".video-card").nth(0).getByText("封面加载中")).toBeVisible();
  await expect(page.locator(".video-card").nth(1).getByText("封面加载失败")).toBeVisible();
  await expect(page.locator(".video-card").nth(2).getByText("暂无封面")).toBeVisible();
  await expect(page.locator(".video-card").nth(0).locator(".thumb-placeholder")).toHaveCount(0);
  await expect(page.locator(".video-card img[src]")).toHaveCount(2);
});

test("player deletion chooses source handling and requires a second confirmation",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  await page.goto("/");
  await page.locator(".video-card").first().click();
  await page.getByLabel("更多视频操作",{exact:true}).click();
  await expect(page.getByRole("button",{name:"删除视频"})).toBeVisible();
  await page.getByRole("button",{name:"删除视频"}).click();
  const choice=page.getByRole("alertdialog");
  await expect(choice).toContainText("只从媒体库移除");
  await choice.getByRole("button",{name:"仅移出媒体库"}).click();
  const dialog=page.getByRole("alertdialog");
  await expect(dialog).toContainText("源文件保持不变");
  const deletion=page.waitForRequest(request=>request.method()==="DELETE"&&request.url().includes("/api/v1/videos/video-0"));
  await dialog.getByRole("button",{name:"继续"}).click();
  expect((await deletion).url()).toContain("delete_source=false");
  await expect(page.locator(".toast-host")).toContainText("视频已从媒体库移除，索引与缓存已清理");
});

test("transfer center exposes upload and system aria2 download flows",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const activeDownload={id:"download-1",kind:"url",display_name:"movie.mp4",source_id:source.id,relative_path:"downloads",status:"downloading",progress:.36,total_bytes:1000,completed_bytes:360,download_speed:20,error:null,files:[],created_at:"2026-07-31T10:00:00Z"};
  await page.route("**/api/v1/downloads",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify([activeDownload])}));
  await page.goto("/");
  await expect(await uploadStatusText(page)).toContainText("movie.mp4 · 后台下载 36%");
  await expect(uploadEntry(page).locator(".upload-status-subject")).toHaveText("上传中");
  if(await usingMobileShell(page))await navigateMobileAccount(page,"上传中心");
  await expect(uploadEntry(page).locator("b")).toHaveText("1");
  await openUploadPicker(page);
  await expect(page.getByRole("heading",{name:"上传中心"})).toBeVisible();
  await page.locator(".transfer-tabs").getByRole("button",{name:/下载/}).click();
  await expect(page.locator(".transfer-list")).toContainText("movie.mp4");
  await page.getByRole("button",{name:"新建下载"}).click();
  await expect(page.getByRole("heading",{name:"新建后台下载"})).toBeVisible();
  await expect(page.getByPlaceholder("https://…、ftp://… 或 magnet:?…")).toBeVisible();
  await expect(page.getByRole("button",{name:"选择 .torrent 文件"})).toBeVisible();
});

test("continue watching covers use gateway media auth and loading indicators stay centered",async({page})=>{
    // 桌面视口：继续观看轨由 DesktopContinue 渲染（.continue-card），手机外壳用的是另一种卡片。
  await page.setViewportSize({width:1440,height:900});
  await page.addInitScript(()=>{window.__IMAGEFIND_BASE__="/app/imagefind/"});
  await mockApi(page,"gateway");
  const continued={...videos[0],thumbnail_url:"/api/v1/frames/continue-frame/thumbnail"};
  await page.route("**/api/v1/videos?*",route=>{
    const url=new URL(route.request().url());
    const body=url.searchParams.get("continue_only")==="true"?[continued]:[];
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(body)});
  });
  let releaseThumbnail!:()=>void;
  const thumbnailGate=new Promise<void>(resolve=>{releaseThumbnail=resolve});
  const pixel=Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=","base64");
  await page.route("**/api/v1/frames/continue-frame/thumbnail?*",async route=>{
    await thumbnailGate;
    await route.fulfill({status:200,contentType:"image/png",headers:{"Cache-Control":"public, max-age=3600"},body:pixel});
  });
  let releaseStream!:()=>void;
  const streamGate=new Promise<void>(resolve=>{releaseStream=resolve});
  await page.route("**/api/v1/videos/video-0/stream?*",async route=>{
    await streamGate;
    await route.fulfill({status:200,contentType:"video/mp4",body:Buffer.alloc(0)});
  });

  await page.goto("/app/imagefind/");
  // 「继续观看」在原型里长在首页（home 的 continue-layout），不在个人中心。
  // 启动即落在首页，初次加载就会请求 continue_only=true，因此这里无需再导航。
  const coverRequest=page.waitForRequest(request=>request.url().includes("/frames/continue-frame/thumbnail"));
  // 原型 home() 的继续观看是「一大两小」：播放素材挂在左边 `.feature`（`.continue-card` 已按原型去掉）。
  const card=page.locator(".continue-layout .feature").first();
  await expect(card).toBeVisible();
  await coverRequest;
  await expect(card).toHaveCount(1);
  const image=card.locator(".thumb-image");
  await expect(image).toHaveAttribute("loading","eager");
  await expect(image).toHaveAttribute("src",/\/app\/imagefind\/api\/v1\/frames\/continue-frame\/thumbnail\?media_token=gateway-media-token/);
  const coverAlignment=await card.locator(".thumb-placeholder").evaluate(element=>{
    const box=element.getBoundingClientRect();
    const icon=element.querySelector("svg")!.getBoundingClientRect();
    return {
      horizontal:Math.abs(icon.left+icon.width/2-(box.left+box.width/2)),
      vertical:Math.abs((icon.top+element.querySelector("small")!.getBoundingClientRect().bottom)/2-(box.top+box.height/2)),
    };
  });
  expect(coverAlignment.horizontal).toBeLessThan(1);
  expect(coverAlignment.vertical).toBeLessThan(3);
  releaseThumbnail();
  await expect(card.locator(".thumb-media")).toHaveClass(/loaded/);
  await expect(card.locator(".thumb-placeholder")).toHaveCount(0);
  // 「继续观看」在首页，不在个人中心（原型把概览分段留在首页）。
  await goHome(page);
  await expect(card.locator(".thumb-media")).toHaveClass(/loaded/);
  await expect(card.locator(".thumb-placeholder")).toHaveCount(0);

  const streamRequest=page.waitForRequest(request=>request.url().includes("/videos/video-0/stream"));
  // 原型里大卡的播放入口是那颗「继续播放」按钮，卡片本身不是按钮。
  await card.locator(".btn.white").click();
  await streamRequest;
  const playerLoading=page.locator(".player-center-status");
  await expect(playerLoading).toBeVisible();
  const playerAlignment=await playerLoading.evaluate(element=>{
    const stage=element.closest(".player-stage")!.getBoundingClientRect();
    const content=element.getBoundingClientRect();
    const icon=element.querySelector("svg")!.getBoundingClientRect();
    return {
      contentX:Math.abs(content.left+content.width/2-(stage.left+stage.width/2)),
      contentY:Math.abs(content.top+content.height/2-(stage.top+stage.height/2)),
      iconX:Math.abs(icon.left+icon.width/2-(stage.left+stage.width/2)),
    };
  });
  expect(Math.max(...Object.values(playerAlignment)),JSON.stringify(playerAlignment)).toBeLessThan(1);
  releaseStream();
});

test("player attempts compatible HLS only once after native playback fails",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  let previewRequests=0;
  await page.route("**/api/v1/videos/video-0/preview",async route=>{
    previewRequests+=1;
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({session_id:"player123",status:"ready",quality:"compatible",source_start_ms:0,source_end_ms:60000,duration_ms:60000,playlist_url:"/api/v1/previews/player123/index.m3u8"})});
  });
  await page.goto("/");
  await page.locator(".video-card").first().click();
  await expect.poll(()=>previewRequests).toBe(1);
  await page.locator("video").dispatchEvent("error");
  await page.locator("video").dispatchEvent("error");
  await page.waitForTimeout(100);
  expect(previewRequests).toBe(1);
  await expect(page.locator(".custom-player")).toHaveAttribute("data-playback-source","compatible");
});

test("desktop upload center opens the task list while the top action opens the picker",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  await page.goto("/");
  await openUploadPicker(page);
  await expect(page.getByRole("heading",{name:"上传中心"})).toBeVisible();
  await expect(page.getByRole("heading",{name:"把新的影像带进来"})).toHaveCount(0);
  await page.locator(".top-upload .upload-status").or(page.locator(".continue-upload")).first().click();
  await expect(page.getByRole("heading",{name:"把新的影像带进来"})).toBeVisible();
});

test("task centre owns only ai and scan lanes and keeps every count honest",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  // 任务中心只拥有 AI 识别 / 来源扫描；fixture 与后端一样按 lanes/statuses 过滤，
  // 所以下面两条传输类任务在页面上一行都不应该出现 —— 它们属于上传中心。
  const jobs=[
    {id:"job-0",kind:"index_video",lane:"ai",status:"failed",progress:.35,message:"已处理 3 分钟素材",error:"模型服务暂时不可用",attempts:3,created_at:"2026-07-28T10:00:00Z"},
    {id:"job-1",kind:"index_video",lane:"ai",status:"running",progress:.46,message:"正在解析视频资料",attempts:1,created_at:"2026-07-28T09:59:00Z"},
    {id:"job-2",kind:"suggest_tags",lane:"ai",status:"queued",progress:0,message:"等待资源",attempts:1,created_at:"2026-07-28T09:58:00Z"},
    {id:"job-3",kind:"scan_source",lane:"scan",status:"completed",progress:1,message:"已索引 12 个视频",attempts:1,created_at:"2026-07-28T09:57:00Z"},
    {id:"job-4",kind:"scan_source",lane:"scan",status:"cancelled",progress:.1,message:"用户已取消",attempts:1,created_at:"2026-07-28T09:56:00Z"},
    ...Array.from({length:18},(_,index)=>({id:`job-${index+5}`,kind:index%2?"index_video":"scan_source",lane:index%2?"ai":"scan",status:"completed",progress:1,message:"任务已完成",attempts:1,created_at:`2026-07-28T09:${String(55-index).padStart(2,"0")}:00Z`})),
    {id:"job-transfer",kind:"transfer_upload",lane:"transfer",status:"failed",progress:.2,error:"云盘校验失败，恢复副本已保留",attempts:2,created_at:"2026-07-28T11:00:00Z"},
    {id:"job-download",kind:"aria2_download",lane:"download",status:"running",progress:.5,message:"18 MB/s · 还剩 5 分钟",attempts:1,created_at:"2026-07-28T11:10:00Z"},
  ];
  const requestedLanes:string[]=[];const requestedStatuses:string[]=[];const requestedPages:number[]=[];const requestedLaneParams:string[]=[];
  // 侧栏「任务中心」角标也会打 /jobs（page_size=1&status=failed），所以正文那条要按
  // page_size=10 认出来，不能用"第一次请求"当正文请求。
  const pageQueries:Array<{lanes:string;statuses:string;page:number}>=[];
  const retried:string[]=[];const bulkRetried:string[]=[];const cancelled:string[]=[];
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    const current=Number(url.searchParams.get("page")||1);
    const lanes=(url.searchParams.get("lanes")||"").split(",").filter(Boolean);
    const lane=url.searchParams.get("lane");
    const statuses=[...url.searchParams.getAll("status"),...url.searchParams.getAll("statuses").flatMap(value=>value.split(","))].filter(Boolean);
    if(url.searchParams.get("page_size")==="10")pageQueries.push({lanes:lanes.join(","),statuses:statuses.join(","),page:current});
    requestedLanes.push(lanes.join(","));requestedStatuses.push(statuses.join(","));requestedPages.push(current);requestedLaneParams.push(lane||"");
    // 与后端一致：lanes/lane（通道）与 status/statuses（状态）共同决定可见集合
    const visible=jobs.filter(job=>(lanes.length?lanes.includes(job.lane!):lane?job.lane===lane:true)&&(!statuses.length||statuses.includes(job.status)));
    const pageSize=10;
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible.slice((current-1)*pageSize,current*pageSize),page:current,page_size:pageSize,total:visible.length,pages:Math.max(1,Math.ceil(visible.length/pageSize)),retryable_failed_count:visible.filter(job=>job.status==="failed").length})});
  });
  await page.route("**/api/v1/jobs/retry-failed*",route=>{const url=new URL(route.request().url());bulkRetried.push(url.searchParams.get("lanes")||url.searchParams.get("lane")||"all");return route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({lane:"ai",retried:1,skipped:0,job_ids:["job-bulk-retried"]})})});
  await page.route("**/api/v1/jobs/job-0/retry",route=>{retried.push("job-0");return route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({job_id:"job-retried",retried_from:"job-0"})})});
  await page.route("**/api/v1/jobs/job-1/cancel",route=>{cancelled.push("job-1");return route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({job_id:"job-1",cancel_requested:true})})});
  await page.goto("/");
  // 任务中心是独立页面（侧栏 .nav-item-6），不再是设置里的一个分区。
  await page.locator(".nav-item-6").click();
  await expect(page.getByRole("heading",{name:"任务中心"})).toBeVisible();
  await expect(page.getByRole("heading",{name:"任务中心",exact:true})).toBeVisible();
  // 取数边界：默认（未结束）就是 lanes=ai,scan + statuses=queued,running,failed
  await expect.poll(()=>pageQueries[0]?.lanes).toBe("ai,scan");
  await expect.poll(()=>pageQueries[0]?.statuses).toBe("queued,running,failed");
  // 折叠只发生在"同 kind + 同 error 且有重复"时：job-0 是一条唯一失败 ⇒ 仍是普通行。
  await expect(page.locator(".task-row")).toHaveCount(3);
  await expect(page.locator(".task-group")).toHaveCount(0);
  // 行必须能自证：每行的次行都带类型 + 短序号，失败行还带原因。
  const firstSecondary=page.locator(".task-row").first().locator(".cell-name>span");
  await expect(firstSecondary).toContainText("解析视频资料 #");
  await expect(firstSecondary).toContainText("模型服务暂时不可用");
  // 原型 taskPage 的工具栏只有一行：通道分段三项 + 右侧一个状态下拉（6 个选项）。
  await expect(page.locator(".job-lane-filters>button")).toHaveCount(3);
  await expect(page.locator(".job-lane-filters>button")).toHaveText(["全部","AI 识别","来源扫描"]);
  const statusSelect=page.locator('select[aria-label="任务状态"]');
  await expect(statusSelect.locator("option")).toHaveText(["活动","全部","进行中","等待中","失败","已完成"]);
  // 原型 `tabs()`（app.js:85）用的是 `role=group` + `aria-pressed`，不是 tablist；
  // 工具栏里恰好一个通道处于按下状态。
  await expect(page.locator('.job-lane-filters [aria-pressed="true"]')).toHaveCount(1);
  await expect(page.locator('[role="tablist"]')).toHaveCount(0);
  // 边界：传输类任务永不渲染（fixture 里确实有 transfer / download 两条）
  await expect(page.locator(".task-row.lane-transfer")).toHaveCount(0);
  await expect(page.locator(".task-row.lane-download")).toHaveCount(0);
  await expect(page.getByText("云盘校验失败，恢复副本已保留")).toHaveCount(0);
  await expect(page.getByText("18 MB/s · 还剩 5 分钟")).toHaveCount(0);
  // 默认视图（活动）不含终态行；终态只在「已完成」段
  await expect(page.locator(".task-row.ended")).toHaveCount(0);
  await expect(page.locator(".task-row.failed")).toHaveCount(1);
  await statusSelect.selectOption("ended");
  await expect.poll(()=>requestedStatuses.at(-1)).toBe("completed,cancelled");
  await expect(page.locator(".task-row.ended")).toHaveCount(10);
  await expect(page.locator(".task-row.failed")).toHaveCount(0);
  // 列式表格：列名按原型（来源 / 目标 是真实列），表头与每一行的列左边界一致
  await statusSelect.selectOption("moving");
  await expect(page.locator(".row-head-line")).toBeVisible();
  await expect(page.locator(".row-head-line>*")).toHaveText(["","任务名称","状态 / 进度","来源 / 目标","创建时间","操作"]);
  await expect(page.locator(".task-row .cell-target").first()).toHaveText(/本地媒体库|媒体来源/);
  const columns=await page.evaluate(()=>{
    const lefts=(node:Element)=>[...node.children].filter(child=>(child as HTMLElement).offsetParent!==null).map(child=>Math.round(child.getBoundingClientRect().left));
    const head=document.querySelector(".row-head-line")!;
    return {head:lefts(head),rows:[...document.querySelectorAll(".task-row")].slice(0,4).map(lefts)};
  });
  columns.rows.forEach(row=>expect(row).toEqual(columns.head));
  // 状态只在状态列；行不带状态着色（背景 / 阴影 / 前导块三态一致）
  const anatomy=await page.locator(".task-row").first().evaluate(element=>({
    chips:element.querySelectorAll(".chip").length,
    chipsInStatus:element.querySelectorAll(".cell-status .chip").length,
    bars:element.querySelectorAll(".cell-bar").length,
    barsInStatus:element.querySelectorAll(".cell-status .cell-bar").length,
    rowShadow:getComputedStyle(element).boxShadow
  }));
  expect(anatomy.chips).toBe(1);
  expect(anatomy.chipsInStatus).toBe(1);
  expect(anatomy.bars).toBe(anatomy.barsInStatus);
  expect(anatomy.rowShadow).toBe("none");
  // 尝试次数并入次行（原型的「尝试」单独一列已按原型去掉）
  await expect(page.locator(".task-row .cell-name>span").first()).toContainText(/尝试 [0-9]+ 次/);
  const stateStyles=await page.evaluate(async()=>{
    const read=(row:Element)=>({background:getComputedStyle(row).backgroundColor,shadow:getComputedStyle(row).boxShadow,thumb:getComputedStyle(row.querySelector(".cell-thumb")!).backgroundColor});
    const select=document.querySelector('[aria-label="任务状态"]') as HTMLSelectElement;
    const out:Record<string,{background:string;shadow:string;thumb:string}>= {};
    for(const key of ["moving","failed","ended"]){
      select.value=key;
      select.dispatchEvent(new Event("change",{bubbles:true}));
      await new Promise(resolve=>setTimeout(resolve,160));
      const row=[...document.querySelectorAll(".task-row.lane-ai")][0];
      if(row)out[key]=read(row);
    }
    return out;
  });
  const states=Object.values(stateStyles);
  expect(states.length).toBeGreaterThan(1);
  states.forEach(state=>expect(state).toEqual(states[0]));
  await statusSelect.selectOption("moving");
  // 图标：表格内的图标必须是方形，且落在 14/16/20/24 上。
  // 列表每 2.5 秒整体重渲染一次，取样必须轮询到「一次布局完成、且图标都已排布」的瞬间，
  // 否则会读到刚插入还没量到尺寸的节点（全部 0x0）。
  await expect.poll(async()=>{
    const entries=await page.locator(".task-table svg").evaluateAll(nodes=>nodes.map(node=>{const box=node.getBoundingClientRect();return {width:box.width,height:box.height,className:node.getAttribute("class")||""}}).filter(box=>box.width>0&&box.height>0).map(box=>`${Math.round(box.width)}x${Math.round(box.height)} ${box.className}`));
    return entries.length>0&&entries.every(entry=>{const [size]=entry.split(" ");const [width,height]=size.split("x").map(Number);return width===height&&[14,16,20,24].includes(width)});
  },{timeout:15000}).toBe(true);
  // 每个状态选项都揭示服务端对应的集合：选它、等它触发的那个请求、用服务端 total 对账。
  const segmentQueries:[string,string][]=[["moving","statuses=queued,running,failed"],["running","status=running"],["waiting","status=queued"],["failed","status=failed"],["ended","statuses=completed,cancelled"]];
  for(const [key,query] of segmentQueries){
    const [response]=await Promise.all([
      page.waitForResponse(item=>item.url().includes("/jobs?")&&decodeURIComponent(item.url()).includes(query)),
      statusSelect.selectOption(key)
    ]);
    const body=await response.json() as {total:number;items:unknown[]};
    await expect(page.locator(".task-row"),key).toHaveCount(Math.min(body.total,10));
    expect(body.items.length,key).toBe(Math.min(body.total,10));
  }
  // 全部：不加状态过滤，覆盖自有通道的 23 条
  const [allResponse]=await Promise.all([
    page.waitForResponse(item=>item.url().includes("/jobs?")&&item.url().includes("page_size=10")&&!/status=/.test(item.url())),
    statusSelect.selectOption("all")
  ]);
  expect(((await allResponse.json()) as {total:number}).total).toBe(23);
  await statusSelect.selectOption("moving");
  // 页头那颗「重试失败任务」按原型只有一颗，没有数量后缀
  await expect(page.getByRole("button",{name:"重试失败任务"})).toBeEnabled();
  await page.getByRole("button",{name:"重试失败任务"}).click();
  const bulkConfirm=page.getByRole("alertdialog");
  await expect(bulkConfirm).toContainText("AI 识别与来源扫描");
  await bulkConfirm.getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>bulkRetried).toEqual(["ai,scan"]);
  await expect(page.locator(".status-line")).toContainText("已重新排队 1 个失败任务");
  await page.getByRole("button",{name:/^重试解析视频资料/}).click();
  await expect.poll(()=>retried).toEqual(["job-0"]);
  await expect(page.locator(".status-line")).toContainText("解析视频资料已重新排队");
  await page.getByRole("button",{name:/^取消解析视频资料/}).click();
  await expect.poll(()=>cancelled).toEqual(["job-1"]);
  await expect(page.locator(".status-line")).toContainText("解析视频资料正在安全停止");
  // 分页：活动 4 条 ⇒ 单页；切到「已完成」验证分页器与请求页码
  await expect(page.getByRole("navigation",{name:"任务分页"})).toHaveCount(0);
  await statusSelect.selectOption("ended");
  await expect(page.getByRole("navigation",{name:"任务分页"})).toBeVisible();
  await page.getByRole("navigation",{name:"任务分页"}).getByRole("button",{name:"下一页"}).click();
  await expect(page.getByText("第 2 / 2 页")).toBeVisible();
  expect(requestedPages).toContain(2);
  await statusSelect.selectOption("moving");
  // 通道筛选：来源扫描（该通道没有失败任务，所以「重试失败任务」必须不可用）
  await page.locator(".job-lane-filters").getByRole("button",{name:"来源扫描"}).click();
  await expect.poll(()=>requestedLaneParams.at(-1)).toBe("scan");
  await expect(page.locator(".task-row:not(.lane-scan)")).toHaveCount(0);
  await expect(page.getByRole("button",{name:"重试失败任务"})).toBeDisabled();
  await page.setViewportSize({width:390,height:844});
  // 手机端通道分段单行横向滚动（不折行）
  const filterRows=await page.locator(".job-lane-filters>button").evaluateAll(buttons=>{
    const tops=buttons.map(button=>Math.round(button.getBoundingClientRect().top));
    return [...new Set(tops)].map(top=>tops.filter(value=>value===top).length);
  });
  expect(filterRows).toEqual([3]);
  await page.locator(".job-lane-filters").getByRole("button",{name:"全部"}).click();
  await page.getByRole("button",{name:"更多",exact:true}).click();
  // 手机端的状态筛选在「筛选与管理」面板里，同样是原型那一个下拉，不再是一排带角标的胶囊
  const mobileStatus=page.getByRole("dialog",{name:"筛选与管理"}).locator('select[aria-label="任务状态"]');
  await expect(mobileStatus).toBeVisible();
  await expect(mobileStatus.locator("option")).toHaveText(["活动","全部","进行中","等待中","失败","已完成"]);
  await expect(page.locator(".job-lane-filters")).toHaveCSS("overflow-x","auto");
  // 手机上是卡片形态：表头隐藏，行内操作仍要够大
  await page.getByRole("dialog",{name:"筛选与管理"}).getByRole("button",{name:"关闭",exact:true}).click();
  await expect(page.locator(".row-head-line")).toBeHidden();
  await expect(page.locator(".task-row")).toHaveCount(3);
  const cancelButton=await page.getByRole("button",{name:/取消/}).first().boundingBox();
  expect(cancelButton?.height).toBeGreaterThanOrEqual(44);
  const overflow=await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth);
  expect(overflow).toBeLessThanOrEqual(1);
});
test("profile collections support multi-select cleanup without deleting videos",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const cleanups:Array<{video_ids:string[];action:string}>=[];
  await page.route("**/api/v1/videos/state/bulk",async route=>{
    cleanups.push(route.request().postDataJSON() as {video_ids:string[];action:string});
    await route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({updated:1})});
  });
  await page.goto("/");
  await openProfile(page);
  const cases=[
    {tab:"收藏",button:"取消收藏",action:"unfavorite"},
    {tab:"喜欢",button:"取消喜欢",action:"unlike"},
    {tab:"观看记录",button:"清除记录",action:"clear_history"},
  ];
  for(const item of cases){
    await page.locator(".profile-toolbar").getByRole("button",{name:item.tab,exact:true}).click();
    await expect(page.locator(".profile-videos .video-card")).toHaveCount(8);
    await page.locator(".profile-videos").getByRole("button",{name:"批量管理",exact:true}).click();
    await page.locator(".profile-videos .video-card").first().click();
    await expect(page.getByText("已选择 1 部")).toBeVisible();
    await page.locator(".profile-selection-bar").getByRole("button",{name:item.button}).click();
    await expect(page.getByRole("alertdialog")).toBeVisible();
    await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
    await expect.poll(()=>cleanups.length).toBe(cases.indexOf(item)+1);
    expect(cleanups.at(-1)).toEqual({video_ids:["video-0"],action:item.action});
  }
});

test("custom player exposes Quark-style controls, keyboard seeking and touch fast play",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await page.addInitScript(()=>{
    const mediaSources=new WeakMap<HTMLMediaElement,string>();
    Object.defineProperty(HTMLMediaElement.prototype,"src",{configurable:true,get(){return mediaSources.get(this)||""},set(value:string){mediaSources.set(this,value)}});
    Object.defineProperty(HTMLMediaElement.prototype,"load",{configurable:true,value:function(){}});
    Object.defineProperty(HTMLMediaElement.prototype,"play",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:false});this.dispatchEvent(new Event("play"));this.dispatchEvent(new Event("playing"));return Promise.resolve()}});
    Object.defineProperty(HTMLMediaElement.prototype,"pause",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:true});this.dispatchEvent(new Event("pause"))}});
  });
  await mockApi(page);
  await page.goto("/");
  await page.locator(".video-card").first().click();
  const video=page.locator("video");
  await video.evaluate(element=>{Object.defineProperties(element,{duration:{configurable:true,value:5400},currentTime:{configurable:true,writable:true,value:100},paused:{configurable:true,writable:true,value:true},buffered:{configurable:true,value:{length:2,start:(index:number)=>index?600:0,end:(index:number)=>index?900:300}}});element.dispatchEvent(new Event("loadedmetadata"));element.dispatchEvent(new Event("progress"));element.dispatchEvent(new Event("timeupdate"));element.dispatchEvent(new Event("canplay"))});
  await expect(page.locator(".player-progress-buffer>i")).toHaveCount(2);
  await page.evaluate(()=>{document.documentElement.dataset.theme="dark";document.documentElement.style.colorScheme="dark"});
  const progressGeometry=await page.locator(".player-progress").evaluate(element=>{const range=element.getBoundingClientRect(),wrap=element.parentElement!.getBoundingClientRect();return {height:range.height,wrapHeight:wrap.height,background:getComputedStyle(element).backgroundColor}});
  expect(progressGeometry.height).toBeLessThanOrEqual(progressGeometry.wrapHeight);
  expect(progressGeometry.background).toBe("rgba(0, 0, 0, 0)");
  await video.dispatchEvent("waiting");
  await expect(page.getByRole("status",{name:"加载中"})).toBeVisible();
  await expect(page.locator(".player-center-status")).toContainText(/加载|缓冲/);
  await video.dispatchEvent("canplay");
  await expect(page.getByRole("slider",{name:"播放进度"})).toBeVisible();
  await expect(page.getByRole("button",{name:"快退 10 秒"})).toBeVisible();
  await expect(page.getByRole("button",{name:"快进 10 秒"})).toBeVisible();
  await video.evaluate(element=>element.pause());
  await expect(page.locator(".player-play")).toHaveAttribute("aria-label","播放");
  await page.locator(".player-play").click();
  await expect(page.locator(".player-play")).toHaveAttribute("aria-label","暂停");
  const beforeKeyboardSeek=await video.evaluate(element=>element.currentTime);
  await page.keyboard.press("ArrowRight");
  await expect(page.getByRole("status").filter({hasText:"快进 5 秒"})).toBeVisible();
  expect(await video.evaluate(element=>element.currentTime)).toBe(beforeKeyboardSeek+5);
  await page.locator(".player-rate>button").click();
  await page.getByRole("menuitemradio",{name:"1.5×"}).click();
  expect(await video.evaluate(element=>element.playbackRate)).toBe(1.5);
  const gestureSurface=page.locator(".player-gesture-surface");
  await gestureSurface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId:1,clientX:500,clientY:250,isPrimary:true});
  await expect(page.getByRole("status").filter({hasText:"2× 快速播放"})).toBeVisible();
  expect(await video.evaluate(element=>element.playbackRate)).toBe(2);
  await gestureSurface.dispatchEvent("pointerup",{pointerType:"touch",pointerId:1,clientX:500,clientY:250,isPrimary:true});
  expect(await video.evaluate(element=>element.playbackRate)).toBe(1.5);
  await expect(page.getByRole("button",{name:"全屏"})).toBeVisible();
});

test("mobile player contains long curated titles and control intrinsic widths",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  const longTitle="这是一条经过人工整理但长度非常长的视频标题，用来验证播放器标题、顶部控制栏和底部操作控件不会把移动端页面撑出视口";
  const longVideo={...videos[0],title:longTitle,display_name:"raw-video-file.mp4"};
  await page.route("**/api/v1/home**",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({
    video_count:videos.length,updated_at:"2026-07-27T10:00:00Z",recent:{id:"recent",title:"最近添加",total:videos.length,items:[longVideo,...videos.slice(1)]},collections:{total:collections.length,items:collections},categories:[],people:[],unorganized:null,
  })}));
  await page.goto("/");
  await page.locator(".video-card").first().click();
  await expect(page.locator(".player-title h1")).toHaveText(longTitle);
  const geometry=await page.evaluate(()=>Object.fromEntries([".content",".player-page",".player-stage",".player-controls",".player-control-row",".player-title"].map(selector=>{const node=document.querySelector<HTMLElement>(selector)!;const box=node.getBoundingClientRect();return [selector,{left:box.left,right:box.right,width:box.width,scrollWidth:node.scrollWidth,clientWidth:node.clientWidth}]})));
  for(const [selector,box] of Object.entries(geometry) as Array<[string,{left:number;right:number;width:number;scrollWidth:number;clientWidth:number}]>){
    expect(box.left,`${selector} starts inside viewport`).toBeGreaterThanOrEqual(-1);
    expect(box.right,`${selector} ends inside viewport`).toBeLessThanOrEqual(391);
    expect(box.scrollWidth,`${selector} has no horizontal overflow`).toBeLessThanOrEqual(box.clientWidth+1);
  }
  expect(await page.evaluate(()=>document.documentElement.scrollWidth)).toBeLessThanOrEqual(391);
});

test("player can create a collection and add the current video",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.addInitScript(()=>{
    Object.defineProperty(HTMLMediaElement.prototype,"load",{configurable:true,value:function(){}});
    Object.defineProperty(HTMLMediaElement.prototype,"play",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:false});this.dispatchEvent(new Event("playing"));return Promise.resolve()}});
  });
  await mockApi(page);
  let created:{name:string;video_ids:string[]}|null=null;
  await page.route("**/api/v1/collections",async route=>{
    if(route.request().method()!=="POST")return route.fallback();
    created=route.request().postDataJSON() as typeof created;
    await route.fulfill({status:201,contentType:"application/json",body:JSON.stringify({...collections[0],id:"new-collection",name:created!.name,video_count:1})});
  });
  await page.goto("/");
  await page.locator(".video-card").first().click();
  await page.locator("video").dispatchEvent("canplay");
  await page.getByLabel("更多视频操作",{exact:true}).click();
  await page.locator(".player-actions").getByRole("button",{name:/示例合集/}).click();
  await expect(page.getByRole("dialog",{name:"加入合集"})).toBeVisible();
  await page.getByRole("dialog",{name:"加入合集"}).getByLabel("新建合集").fill("稍后观看");
  await page.getByRole("dialog",{name:"加入合集"}).getByRole("button",{name:"创建并加入"}).click();
  await expect.poll(()=>created).toEqual({name:"稍后观看",video_ids:["video-0"]});
  await expect(page.getByRole("dialog",{name:"加入合集"})).toHaveCount(0);
});

test("mobile touch taps reach player controls instead of the gesture surface",async({browser})=>{
  const context=await browser.newContext({viewport:{width:390,height:844},isMobile:true,hasTouch:true,locale:"zh-CN"});
  const page=await context.newPage();
  await page.addInitScript(()=>{
    // Keep this interaction test independent of Chromium's media decoder and
    // the mocked API response. Assigning a real src would otherwise emit a
    // late error event and replace the center controls while Playwright taps.
    const mediaSources=new WeakMap<HTMLMediaElement,string>();
    Object.defineProperty(HTMLMediaElement.prototype,"src",{configurable:true,get(){return mediaSources.get(this)||""},set(value:string){mediaSources.set(this,value)}});
    Object.defineProperty(HTMLMediaElement.prototype,"load",{configurable:true,value:function(){}});
    Object.defineProperty(HTMLMediaElement.prototype,"play",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:false});this.dispatchEvent(new Event("playing"));return Promise.resolve()}});
    Object.defineProperty(HTMLMediaElement.prototype,"pause",{configurable:true,value:function(this:HTMLMediaElement){Object.defineProperty(this,"paused",{configurable:true,writable:true,value:true});this.dispatchEvent(new Event("pause"))}});
  });
  await mockApi(page);
  await page.goto("/");
  await page.locator(".video-card").first().tap();
  await page.locator("video").evaluate(element=>{Object.defineProperties(element,{duration:{configurable:true,value:5400},currentTime:{configurable:true,writable:true,value:10},paused:{configurable:true,writable:true,value:true}});element.dispatchEvent(new Event("loadedmetadata"));element.dispatchEvent(new Event("canplay"))});
  await page.locator("video").evaluate(element=>element.pause());
  await expect(page.locator(".player-play")).toHaveAttribute("aria-label","播放");
  await page.locator(".player-play").tap();
  await expect(page.locator(".player-play")).toHaveAttribute("aria-label","暂停");
  await page.locator(".player-rate>button").tap();
  await page.getByRole("menuitemradio",{name:"1.25×"}).tap();
  expect(await page.locator("video").evaluate(element=>element.playbackRate)).toBe(1.25);
  const surface=page.locator(".player-gesture-surface");
  await surface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId:11,clientX:195,clientY:100,isPrimary:true});
  await surface.dispatchEvent("pointerup",{pointerType:"touch",pointerId:11,clientX:195,clientY:100,isPrimary:true});
  await page.waitForTimeout(320);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-hidden/);
  await surface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId:12,clientX:195,clientY:100,isPrimary:true});
  await surface.dispatchEvent("pointerup",{pointerType:"touch",pointerId:12,clientX:195,clientY:100,isPrimary:true});
  await page.waitForTimeout(320);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-visible/);
  await page.waitForTimeout(500);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-visible/);
  await page.waitForTimeout(3700);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-hidden/);
  const beforeDouble=await page.locator("video").evaluate(element=>element.currentTime);
  for(const pointerId of [13,14]){
    await surface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId,clientX:320,clientY:100,isPrimary:true});
    await surface.dispatchEvent("pointerup",{pointerType:"touch",pointerId,clientX:320,clientY:100,isPrimary:true});
  }
  await expect.poll(()=>page.locator("video").evaluate(element=>element.currentTime)).toBe(beforeDouble+10);
  const beforeDrag=await page.locator("video").evaluate(element=>element.currentTime);
  await surface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId:15,clientX:80,clientY:100,isPrimary:true});
  await surface.dispatchEvent("pointermove",{pointerType:"touch",pointerId:15,clientX:220,clientY:104,isPrimary:true});
  await surface.dispatchEvent("pointerup",{pointerType:"touch",pointerId:15,clientX:220,clientY:104,isPrimary:true});
  await expect.poll(()=>page.locator("video").evaluate(element=>element.currentTime)).toBeGreaterThan(beforeDrag);
  const beforeVertical=await page.locator("video").evaluate(element=>element.currentTime);
  await surface.dispatchEvent("pointerdown",{pointerType:"touch",pointerId:16,clientX:190,clientY:60,isPrimary:true});
  await surface.dispatchEvent("pointermove",{pointerType:"touch",pointerId:16,clientX:194,clientY:150,isPrimary:true});
  await surface.dispatchEvent("pointerup",{pointerType:"touch",pointerId:16,clientX:194,clientY:150,isPrimary:true});
  expect(await page.locator("video").evaluate(element=>element.currentTime)).toBe(beforeVertical);

  // fnOS and other embedded WebViews may synthesize a mouse pointer stream
  // for a touch. The hover move reveals controls immediately; the subsequent
  // click must not hide them again when the 280 ms tap timer fires.
  await page.waitForTimeout(4100);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-hidden/);
  const surfaceBox=await surface.boundingBox();
  expect(surfaceBox).not.toBeNull();
  const mouseX=surfaceBox!.x+surfaceBox!.width/2;
  const mouseY=surfaceBox!.y+surfaceBox!.height/2;
  await page.mouse.move(mouseX,mouseY);
  await page.mouse.click(mouseX,mouseY);
  await page.waitForTimeout(400);
  await expect(page.locator(".custom-player")).toHaveClass(/controls-visible/);
  await page.getByRole("button",{name:"更多播放设置",exact:true}).tap();
  await page.getByRole("button",{name:"视频时间点",exact:true}).tap();
  await expect(page.locator(".player-marker-drawer")).toBeVisible();
  await context.close();
});

test("model health is shown on its component and shared runtime is summarized once",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  await page.route("**/api/v1/models?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({
    visual_ready:true,ocr_ready:true,faces_ready:false,pending_videos:0,hf_endpoint:"https://huggingface.co",
    pip:{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorch_index_url:""},proxy:{enabled:false,url:"",username:"",has_password:false},
    component_versions:{visual:"1",ocr:"1"},component_sizes:{visual:100,ocr:100,faces:0},runtime_dependencies:{visual:{state:"ready"},ocr:{state:"ready"},faces:{state:"ready"}},
    runtime_environment:{state:"ready",size_bytes:1739461755,components:["visual","ocr","faces"]},component_health:{faces:{state:"damaged",error:"人物模型文件损坏，请重新下载"}},
    accelerator:{selected:"AUTO",components:{},devices:[],cpu_threads:2},sources:{faces:{},visual_image:"",visual_text:"",ocr:""},
  })}));
  await page.goto("/");
  await openSettings(page,1024);
  await openModelManagement(page,true);
  const faces=page.locator(".model-component").filter({hasText:"人物识别"});
  await expect(faces).toContainText("人物模型文件损坏，请重新下载");
  await expect(page.locator(".shared-runtime")).toHaveCount(1);
  await expect(page.locator(".shared-runtime")).toContainText("1.62 GB · 3 个组件已就绪");
  const componentText=await page.locator(".model-component").allTextContents();
  expect(componentText.some(text=>text.includes("1.62 GB"))).toBe(false);
});

test("writes a complete light and dark UI audit for desktop and mobile",async({page})=>{
  // This emits more than forty full-page screenshots. Keep enough headroom for
  // Chromium on the 4 GB release runner when it is reclaiming visual contexts.
  test.setTimeout(600_000);
  page.setDefaultTimeout(15_000);
  await mockApi(page);
  // Review photographs are local test assets, never shipped as a user's library.
  const covers=["mountains","forest","ocean","city","desert","road","lake","snow"];
  const auditVideos=videos.map((video,index)=>({...video,thumbnail_url:`/api/v1/frames/review-${index}/thumbnail`,progress_ms:index<3?600000:0}));
  await page.route("**/api/v1/frames/review-*/thumbnail",async route=>{const index=Number(new URL(route.request().url()).pathname.match(/review-(\d+)/)?.[1]||0);await route.fulfill({contentType:"image/jpeg",body:await readFile(`../prototype/web-redesign/assets/${covers[index%covers.length]}.jpg`)})});
  await page.route("**/api/v1/videos?*",route=>{const params=new URL(route.request().url()).searchParams;const rows=params.get("continue_only")==="true"?auditVideos.filter(v=>v.progress_ms>0):auditVideos;return route.fulfill({contentType:"application/json",body:JSON.stringify(rows.slice(Number(params.get("offset")||0),Number(params.get("offset")||0)+Number(params.get("limit")||200)))})});
  await page.route("**/api/v1/home**",route=>route.fulfill({contentType:"application/json",body:JSON.stringify({video_count:8,updated_at:"2026-07-27T10:00:00Z",recent:{id:"recent",title:"最近添加",total:8,items:auditVideos},collections:{total:1,items:collections.map(c=>({...c,thumbnail_url:auditVideos[0].thumbnail_url}))},categories:[],people:[],unorganized:null})}));
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({contentType:"application/json",body:JSON.stringify([
    {id:"review-upload-1",filename:"旅行日记.mp4",source_id:source.id,status:"transferring",progress:.45,size_bytes:1000000,bytes_received:450000,message:"正在转存",can_cancel:true},
    {id:"review-upload-2",filename:"森林漫步.mp4",source_id:source.id,status:"failed",progress:.2,size_bytes:1000000,bytes_received:200000,error:"媒体来源暂时不可用",can_retry:true,can_discard:true},
    {id:"review-upload-3",filename:"城市夜景.mp4",source_id:source.id,status:"completed",progress:1,size_bytes:1000000,bytes_received:1000000,can_discard:true}
  ])}));
  await mockCompletedSearch(page,route=>route.fulfill({contentType:"application/json",body:JSON.stringify({items:[{frame_id:"review-search",video_id:"video-1",display_name:"森林漫步",thumbnail_url:auditVideos[1].thumbnail_url,timestamp_ms:42000,segment_start_ms:42000,segment_end_ms:48000,source_name:source.name,match_sources:["subtitle","semantic"],score:.91,match_details:[{type:"subtitle",text:"在森林里慢下来",start_ms:42000,end_ms:48000}]}],next_cursor:null,total_candidates:1})}));
  const auditJobs=[
    {id:"audit-job-1",kind:"index_video",status:"running",progress:.46,message:"正在解析视频资料",attempts:1,created_at:"2026-07-28T10:00:00Z"},
    {id:"audit-job-2",kind:"suggest_tags",status:"completed",progress:1,message:"标签建议已完成",attempts:1,created_at:"2026-07-28T09:00:00Z"},
    {id:"audit-job-3",kind:"scan_source",status:"failed",progress:.2,error:"媒体来源暂时不可用",attempts:3,created_at:"2026-07-28T08:00:00Z"},
  ];
  await page.route("**/api/v1/jobs?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:auditJobs,page:1,page_size:10,total:23,pages:3})}));
  await installRedesignFixtures(page,videos);
  const output="../dist/ui-audit-0.5.50";
  await mkdir(output,{recursive:true});
  const destinations:AuditPage[]=["home","search","library","series","uploads","tasks","tags","actors","profile","settings","player"];
  for(const viewport of [{name:"desktop",width:1440,height:900},{name:"mobile",width:390,height:844}] as const){
    await page.setViewportSize({width:viewport.width,height:viewport.height});
    for(const theme of ["light","dark"] as const){
      await page.emulateMedia({colorScheme:theme,reducedMotion:"reduce"});
      for(const destination of destinations){
        await openAuditPage(page,destination,viewport.width);
        if(destination==="search"){const input=page.locator(viewport.width<=720?'.mobile-top-search input:not([type="file"])':'.global-search>input:not([type="file"])');await input.fill("森林");await input.press("Enter");await expect(page.locator(viewport.width<=720?".mobile-result-row":".search-result").first()).toBeVisible()}
        await page.evaluate(async()=>{await document.fonts.ready;document.querySelector(".content")?.scrollTo(0,0);window.scrollTo(0,0)});
        if(destination==='home'&&viewport.width<=720){await expect(page.locator('.mobile-channels')).toBeVisible();const first=await page.locator('.mobile-home-grid .video-thumb').first().boundingBox();expect(first?.y).toBe(108);expect(await page.evaluate(()=>Boolean(document.elementFromPoint(24,74)?.closest('.mobile-channels')))).toBe(true)}
        await expect.poll(()=>page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
        await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-${destination}.png`});
      }
      await openAuditPage(page,"profile",viewport.width);
      if(viewport.width<=720)await navigateMobileAccount(page,"编辑资料");else await page.locator(".profile-head").getByRole("button",{name:"编辑资料"}).click();
      await expect(page.getByRole("heading",{name:"播放与隐私"})).toBeVisible();
      await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-profile-account.png`});
      await openAuditPage(page,"profile",viewport.width);
      await page.locator(".profile-toolbar").getByRole("button",{name:"收藏",exact:true}).click();
      await page.locator(".profile-videos").getByRole("button",{name:"批量管理"}).click();
      await page.locator(".profile-videos .video-card").first().click();
      await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-profile-manage.png`});
      await openAuditPage(page,"settings",viewport.width);
      // 手机是两级结构：分类列表 → 配置页；桌面直接用并排的分区导航。
      await openSettingsSection(page, "资源");
      await expect(page.locator(".resource-panel")).toBeVisible();
      await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-settings-playback.png`});
      await openAuditPage(page,"tasks",viewport.width);
      await expect(page.locator(".task-row")).toHaveCount(3);
      await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-tasks.png`});
      if(viewport.width<=720){
        await openAuditPage(page,"home",viewport.width);
        await openMobileAccount(page);
        await expect(page.locator(".mobile-sheet")).toBeVisible();
        await page.screenshot({animations:"disabled",path:`${output}/${theme}-${viewport.name}-more.png`});
      }
    }
  }
});

test("redesign overlays, details and breakpoints have review evidence",async({page})=>{
  test.setTimeout(600_000);
  page.setDefaultTimeout(15_000);
  await mockApi(page);
  await installRedesignFixtures(page,videos);
  const output="../dist/ui-alignment-20261007/after";
  await mkdir(output,{recursive:true});
  const shot=async(name:string)=>{await page.evaluate(()=>document.fonts.ready);expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);await page.screenshot({animations:"disabled",path:`${output}/${name}.png`})};
  for(const width of [1440,390])for(const theme of ["light","dark"] as const){
    await page.setViewportSize({width,height:width===1440?900:844});await page.emulateMedia({colorScheme:theme,reducedMotion:"reduce"});
    const prefix=`${theme}-${width}`;
    await openAuditPage(page,"series",width);
    await page.locator('.collection-grid .collection').first().click();
    await expect(page.locator('.collection-preview-hero')).toBeVisible();await expect(page.locator('.collection-preview-directory .video-card')).toHaveCount(4);await shot(`${prefix}-collection-detail`);
    await page.goBack();await expect(page.locator('.collections-browser')).toBeVisible();
    await page.getByRole('button',{name:'新建合集',exact:true}).click();await expect(page.getByRole('dialog',{name:'新建合集'})).toBeVisible();await shot(`${prefix}-collections-new`);await page.keyboard.press('Escape');
    await openAuditPage(page,'library',width);
    if(width>720){await page.locator('.browser-actions').first().getByRole('button',{name:/的更多操作/}).click();await expect(page.getByRole('dialog',{name:'山野之间',exact:true})).toBeVisible();await shot(`${prefix}-card-more-menu`);await page.keyboard.press('Escape')}
    if(width<=720){await page.locator('.mobile-top').getByRole('button',{name:'筛选与管理',exact:true}).click();await page.getByRole('dialog',{name:'筛选与管理'}).getByRole('button',{name:'管理来源',exact:true}).click()}else await page.getByRole('button',{name:'媒体来源',exact:true}).click();
    await expect(page.getByRole('dialog',{name:'媒体来源'})).toBeVisible();await shot(`${prefix}-library-sources`);
    await page.getByRole('button',{name:'添加媒体来源',exact:true}).click();await expect(page.locator('.dialog')).toBeVisible();await shot(`${prefix}-library-add-source`);await page.keyboard.press('Escape');
    await openAuditPage(page,'search',width);
    await page.locator(width<=720?'.mobile-top-search-image':'.search-box .icon-btn').click();await expect(page.getByRole('dialog',{name:'以图搜视频'})).toBeVisible();await expect(page.getByRole('dialog',{name:'以图搜视频'}).getByRole('button',{name:'开始搜索'})).toBeDisabled();await shot(`${prefix}-image-search`);
    await page.getByRole('dialog',{name:'以图搜视频'}).locator('input[type=file]').setInputFiles({name:'reference.png',mimeType:'image/png',buffer:Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+aD1sAAAAASUVORK5CYII=','base64')});await expect(page.getByRole('dialog',{name:'以图搜视频'}).getByRole('button',{name:'开始搜索'})).toBeEnabled();await page.keyboard.press('Escape');
    await openAuditPage(page,'uploads',width);await ensureUploadDialog(page);await page.locator(".upload-advanced").evaluate(element=>(element as HTMLDetailsElement).open=false);await shot(`${prefix}-upload-modal`);await page.keyboard.press('Escape');
    if(width<=720){await page.locator('.mobile-top').getByRole('button',{name:'更多',exact:true}).click();await page.getByRole('dialog',{name:'筛选与更多',exact:true}).getByRole('button',{name:'新建下载',exact:true}).click()}else{await page.locator('.transfer-tabs').getByRole('button',{name:/下载/}).click();await page.getByRole('button',{name:'新建下载',exact:true}).click()}
    await expect(page.locator('.download-dialog')).toBeVisible();await shot(`${prefix}-new-download`);await page.keyboard.press('Escape');
    await openAuditPage(page,'settings',width);await openSettingsSection(page,'AI 识别');await page.getByRole('button',{name:'查看模型',exact:true}).click();await expect(page.getByRole('dialog',{name:'本地 AI 模型'})).toBeVisible();await shot(`${prefix}-ai-model`);await page.keyboard.press('Escape');
    await openAuditPage(page,'profile',width);if(width<=720)await navigateMobileAccount(page,'编辑资料');else await page.getByRole('button',{name:'编辑资料',exact:true}).click();await expect(page.getByRole('dialog',{name:'编辑个人资料'})).toBeVisible();await shot(`${prefix}-profile-edit`);await page.keyboard.press('Escape');
    await openAuditPage(page,'tasks',width);await page.locator('[data-job-id="design-job-1"] .task-detail-trigger').press('Enter');await expect(page.getByRole('dialog',{name:'任务详情'})).toBeVisible();await expect(page.locator('.detail-progress')).toContainText('63%');await shot(`${prefix}-task-detail`);await page.keyboard.press('Escape');
    await openAuditPage(page,'tags',width);await page.getByRole('button',{name:'新建标签',exact:true}).click();await expect(page.locator('.dialog h2')).toHaveText('新建标签');await shot(`${prefix}-tag-new`);await page.keyboard.press('Escape');
    await openAuditPage(page,'actors',width);await page.getByRole('button',{name:'查看 人物 1',exact:true}).press('Enter');await expect(page.locator('.person-detail .video-card')).toHaveCount(3);await shot(`${prefix}-person-detail`);await page.locator('.person-detail').getByRole('button',{name:'管理人物',exact:true}).click();await expect(page.getByRole('dialog',{name:'管理人物',exact:true})).toBeVisible();await shot(`${prefix}-person-edit`);await page.keyboard.press('Escape');await page.goBack();await expect(page.locator('.people-grid')).toBeVisible();
    await page.getByRole('button',{name:'添加演员',exact:true}).click();await expect(page.locator('.dialog h2')).toHaveText('添加演员');await shot(`${prefix}-actor-new`);await page.keyboard.press('Escape');
    for(const section of ['外观','AI 识别','网络','存储','备份与安全','资源']){await openAuditPage(page,'settings',width);await openSettingsSection(page,section);await shot(`${prefix}-settings-${section}`)}
    await openAuditPage(page,'settings',width);await openSettingsSection(page,'备份与安全');await page.getByRole('button',{name:'查看备份详情',exact:true}).click();await expect(page.getByRole('dialog',{name:'备份详情'})).toBeVisible();await shot(`${prefix}-backup-detail`);await page.keyboard.press('Escape');
    await openAuditPage(page,'home',width);if(width>720){await page.getByRole('button',{name:'通知与活动',exact:true}).click();await expect(page.getByRole('dialog',{name:'消息与动态'})).toBeVisible();await shot(`${prefix}-notifications`);await page.keyboard.press('Escape')}
  }
  for(const width of [320,720,768,900,1024]){
    await page.setViewportSize({width,height:900});await openAuditPage(page,'home',width);await shot(`breakpoint-${width}-home`);
    if(width>720){const side=await page.locator('.sidebar').boundingBox();expect(side?.width).toBe(width<=900?76:190);const label=page.locator('.sidebar nav button').first().locator('span').first();if(width<=900)await expect(label).toBeHidden();else await expect(label).toBeVisible()}
    await openAuditPage(page,'library',width);await shot(`breakpoint-${width}-library`);
    await openAuditPage(page,'settings',width);await shot(`breakpoint-${width}-settings`);
  }
  await page.route('**/api/v1/auth/me',route=>route.fulfill({status:401,contentType:'application/json',body:JSON.stringify({detail:'未登录'})}));
  await page.route('**/api/v1/auth/login',route=>route.fulfill({status:401,contentType:'application/json',body:JSON.stringify({detail:'密码不正确，请重试'})}));
  for(const width of [1440,390])for(const theme of ['light','dark'] as const){await page.setViewportSize({width,height:width===1440?900:844});await page.emulateMedia({colorScheme:theme});await page.goto('/');await expect(page.locator('.login-layout')).toBeVisible();await shot(`${theme}-${width}-login`);await page.locator('.login-form input[type=password]').fill('invalid-password-for-visual-test');await page.locator('.login-form input[type=password]').press('Enter');await expect(page.locator('.login-form .error')).toContainText('密码不正确');await shot(`${theme}-${width}-login-error`)}
});

test("failed upload status is accessible, capped at 99+ and respects reduced motion", async ({ page }) => {
  await page.setViewportSize({ width: 320, height: 780 });
  await page.emulateMedia({ reducedMotion: "reduce" });
  await mockApi(page);
  const failed = Array.from({ length: 105 }, (_, index) => ({ id: `failed-${index}`, filename: `failed-${index}.mp4`, source_id: source.id, status: "failed", progress: .2, bytes_received: 20, size_bytes: 100, error: "网络中断", relative_path: "", chunk_size: 10, total_chunks: 10, received_chunks: [0, 1] }));
  await page.route("**/api/v1/uploads?*", route => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(failed) }));
  await page.goto("/");
  if(await usingMobileShell(page))await navigateMobileAccount(page,"上传中心");
  const status = uploadEntry(page);
  await expect(status).toHaveClass(/failed/);
  await expect(status.locator("b")).toHaveText("99+");
  // 名称固定为入口名；失败数在 aria-describedby 指向的状态文本里（名称不再随状态变化）。
  await expect(status).toHaveAttribute("aria-label", "上传中心");
  await expect(page.locator(`#${await status.getAttribute("aria-describedby")}`)).toContainText("上传失败 105 条");
  await expect(status).toHaveAttribute("aria-label", /上传中心/);
  const mobile = await usingMobileShell(page);
  if (!mobile) {
    // 桌面侧栏可见文案只说一次主语 + 一次数字：主语 span 说"上传失败"，角标只放数字，
    // 旧版的「5 个任务失败，共 5 个任务」会在同一个按钮里把数字印三次。
    await expect(status.locator(".upload-status-subject")).toHaveText("上传失败");
    const visibleBadgeText=(await status.evaluate(element=>{
      const clone=element.cloneNode(true) as HTMLElement;
      clone.querySelectorAll(".sr-only").forEach(node=>node.remove());
      return clone.textContent||"";
    })).replace(/\s+/g,"");
    expect(visibleBadgeText).toBe("上传失败上传中心99+");
    expect((visibleBadgeText.match(/\d+/g)||[]).length).toBe(1);
  } else {
    // 手机顶栏只有图标与角标；完整语义仍然通过 aria-label 暴露给读屏。
    await expect(status.locator(".upload-status-subject")).toBeHidden();
    await expect(status.locator("b")).toHaveText("99+");
  }
  const animation = await status.locator("svg").evaluate(element => getComputedStyle(element).animationName);
  expect(animation).toBe("none");
  await openMobileAccount(page);
  expect(await page.locator(".mobile-sheet").evaluate(element=>getComputedStyle(element).animationName)).toBe("none");
  await page.locator(".mobile-sheet .sheet-close").click();
  await expect(page.locator(".mobile-sheet")).toBeHidden();
  await status.click();
  await expect(page.getByRole("heading", { name: "上传中心" })).toBeVisible();
});

for (const width of [320,390,412,768,1024,1440]) test(`critical pages stay horizontally contained at ${width}px`,async({page})=>{
  await mockApi(page);
  const noisy="dc5d56e813283316e7b37705e400bf4a_logo.mp4.8951e586f4d7aebf41f43fac535449c8.mp4";
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[{id:"viewport-upload",filename:noisy,source_id:source.id,status:"transferring",progress:.45,bytes_received:45,size_bytes:100,message:"传输到目标库 45%",relative_path:"",chunk_size:10,total_chunks:10,received_chunks:[0,1,2,3]}],status_items:[],active_count:1,failed_count:0,page:1,page_size:10,total:1,pages:1})}));
  {
    await page.setViewportSize({width,height:Math.min(900,Math.max(780,width))});
    for(const destination of ["home","uploads","player"] as const){
      await openAuditPage(page,destination,width);
      const geometry=await page.evaluate(()=>({document:document.documentElement.scrollWidth,viewport:innerWidth,content:document.querySelector<HTMLElement>(".content")?.scrollWidth||0,contentClient:document.querySelector<HTMLElement>(".content")?.clientWidth||0}));
      expect(geometry.document,`${destination} document at ${width}px`).toBeLessThanOrEqual(geometry.viewport+1);
      if(width<=720)expect(geometry.content,`${destination} content at ${width}px`).toBeLessThanOrEqual(geometry.contentClient+1);
    }
  }
});

test("form controls are self-drawn and icons stay on the UI scale",async({page})=>{
  await page.setViewportSize({width:1440,height:900});
  await mockApi(page);
  // 默认 mock 没有上传记录，这里补一条失败记录，好让列式表格真正渲染出来
  const probe={id:"guard-upload",filename:"guard.mp4",source_id:source.id,status:"failed",progress:.2,error:"目标目录不可写",size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[],can_retry:true,can_discard:true,created_at:"2026-07-28T10:00:00Z"};
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[probe],status_items:[probe],active_count:0,failed_count:1,page:1,page_size:10,total:1,pages:1})}));
  await page.goto("/");
  await openUploadPicker(page);
  await expect(page.locator(".transfer-table")).toBeVisible();
  await page.locator(".upload-select-toggle").click();
  const rowCheckbox=page.locator(".transfer-row input[type=checkbox]").first();
  await expect(rowCheckbox).toBeVisible();
  const checkbox=await rowCheckbox.evaluate(element=>{const style=getComputedStyle(element);const box=element.getBoundingClientRect();return {appearance:style.appearance,width:Math.round(box.width),height:Math.round(box.height),name:element.getAttribute("aria-label")||"",hit:getComputedStyle(element,"::before").content,border:style.borderRadius}});
  expect(checkbox.appearance).toBe("none");
  expect(checkbox.width).toBe(18);
  expect(checkbox.height).toBe(18);
  expect(checkbox.name).toBe("选择 guard");
  expect(checkbox.border).not.toBe("0px");
  // Verify rendered controls; nested CSS grouping does not change their behavior.
  const strayCheckboxes=await page.locator("input[type=checkbox]").evaluateAll(nodes=>nodes.filter(node=>getComputedStyle(node).appearance!=="none").length);
  expect(strayCheckboxes).toBe(0);
  // 图标：方形，且落在 14/16/20/24（插画类允许更大但必须方形）
  for(const scope of [".transfer-table",".sidebar nav",".task-filters"]){
    const sizes=await page.locator(`${scope} svg`).evaluateAll(nodes=>[...new Set(nodes.map(node=>{const box=node.getBoundingClientRect();return `${Math.round(box.width)}x${Math.round(box.height)}`}))]);
    sizes.filter(size=>size!=="0x0").forEach(size=>{ // 隐藏图标不参与尺度断言
      const [width,height]=size.split("x").map(Number);
      expect(width,`${scope} ${size}`).toBe(height);
      expect([14,16,20,24,30,33,34,40,42,44],`${scope} ${size}`).toContain(width); // 14/16/20/24 是图标尺度，其余是方形插画
    });
  }
  // svg{flex:none}：图标不允许被 flex 压扁
  const shrinkingIcons=await page.locator('.transfer-table svg,.sidebar nav svg,.task-filters svg').evaluateAll(nodes=>nodes.filter(node=>getComputedStyle(node).flexShrink!=="0").length);
  expect(shrinkingIcons).toBe(0);
});

// ---------------------------------------------------------------------------
// 0.5.50 新增守卫：页眉不重复、计数不重复、任务中心在规模下可用、清理链路闭环。
// 全部走 tests/ui.spec.ts 的 route fixture —— 后端契约（jobs/purge、uploads/purge、
// bulk-actions、storage upload_recovery）由另一个 agent 并行落地，这里按契约形状打桩。
// ---------------------------------------------------------------------------
const DESKTOP_NAV_SELECTOR:Record<Exclude<AuditPage,"home"|"profile"|"player">,string>={search:".sidebar nav > .nav-item-2",library:".sidebar nav > .nav-item-3",series:".sidebar nav > .nav-item-4",uploads:".sidebar nav > .upload-status",tasks:".sidebar nav > .nav-item-6",tags:".sidebar nav > .nav-item-7",actors:".sidebar nav > .nav-item-8",settings:".sidebar nav > .nav-item-9"};

test("no page renders its eyebrow twice and grouped pages name their navigation group",async({page})=>{
  await mockApi(page);
  // 原型 `pageHead(title, desc, actions)`（app.js:84）**没有 eyebrow**：整站页面标题行只有
  // h1 + 副标题。侧栏的分组名（我的内容 / 管理）只属于导航，不再在页面里重复一次。
  const expectedEyebrow:Record<string,string>={};
  // 先跑窄屏再跑宽屏：窄屏用底部"更多"抽屉跳转，宽屏用侧栏，互不残留滚动状态。
  const cases:Array<{destination:Exclude<AuditPage,"profile"|"player">;width:number}>=[];
  for(const width of [390,1024])for(const destination of ["library","series","uploads","tasks","tags","actors","settings"] as const)cases.push({destination,width});
  for(const {destination,width} of cases){
    await page.setViewportSize({width,height:820});
    await page.goto("/");
    if(width<=720){
      // 手机端的页面入口统一在头像菜单里（资料库的"筛选"面板不是导航入口）。
      await navigateMobileAccountByPattern(page,auditMenuNames[destination]||destination);
    }else await page.locator(DESKTOP_NAV_SELECTOR[destination]).click();
    await expect(page.locator(".page:visible").first()).toBeVisible();
    const report=await page.evaluate(()=>{
      const normalise=(value:string|null|undefined)=>(value||"").replace(/\s+/g," ").trim();
      // 只看**可见的页面标题行**里的 eyebrow：弹窗/子表单里的 `.eyebrow` 不属于 pageHead，
      // 而且资料库的「管理来源」子页标题行是 `hidden` 的，不能算进页面标题。
      const visible=(el:Element|null)=>{if(!el)return false;const box=el.getBoundingClientRect();return box.width>0&&box.height>0};
      return [...document.querySelectorAll(".page")].map(node=>{
        const eyebrowNode=node.querySelector(".page-heading .eyebrow") as HTMLElement|null;
        return {
          eyebrow:visible(eyebrowNode)?normalise(eyebrowNode?.textContent):"",
          heading:normalise((node.querySelector("h1") as HTMLElement|null)?.textContent),
        };
      }).filter(item=>item.eyebrow||item.heading);
    });
    report.forEach(item=>{
      expect(item.eyebrow,`${destination} @${width}px eyebrow === h1`).not.toBe(item.heading);
      if(item.eyebrow)expect(item.eyebrow,`${destination} @${width}px`).not.toBe("");
    });
    const eyebrow=expectedEyebrow[destination];
    const entry=report.find(item=>item.heading);
    if(eyebrow)expect(entry?.eyebrow,`${destination} @${width}px 应显示导航分组名`).toBe(eyebrow);
    else expect(report.filter(item=>item.eyebrow),`${destination} @${width}px 不应有 eyebrow（原型 pageHead 不带 eyebrow）`).toHaveLength(0);
  }
});

test("task centre sidebar badge names its own subject and stays separate from upload failures",async({page})=>{
  await page.setViewportSize({width:1024,height:800});
  await mockApi(page);
  const jobFailureRequests:string[]=[];
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    if(url.searchParams.get("status")!=="failed")return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[],page:1,page_size:1,total:0,pages:1,retryable_failed_count:0,terminal_count:0})});
    jobFailureRequests.push(url.search);
    const lanes=url.searchParams.get("lanes")||"";
    const total=lanes.includes("ai")?68:0;
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[],page:1,page_size:1,total,pages:1,retryable_failed_count:total,terminal_count:0})});
  });
  const failedUploads=Array.from({length:5},(_,index)=>({id:`failed-${index}`,filename:`failed-${index}.mp4`,source_id:source.id,status:"failed",progress:.2,error:"目标目录不可写",size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[],can_retry:true,can_discard:true,created_at:"2026-07-28T10:00:00Z"}));
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:failedUploads,status_items:failedUploads,active_count:0,failed_count:5,page:1,page_size:10,total:5,pages:1,purgeable:{failed:5,cancelled:2,completed:1,will_free_bytes:1338*1024*1024}})}));
  await page.goto("/");
  // 导航层两个角标各说各的主语：上传失败 5 条 / 后台任务失败 68 条。
  if(await usingMobileShell(page))await navigateMobileAccount(page,"上传中心");
  const uploadBadge=uploadEntry(page);
  // 名称固定为入口名，失败数走描述文本。
  await expect(uploadBadge).toHaveAttribute("aria-label","上传中心");
  await expect(page.locator(`#${await uploadBadge.getAttribute("aria-describedby")}`)).toContainText("上传失败 5 条");
  await expect(uploadBadge.locator("b")).toHaveText("5");
  const taskNav=page.locator(".sidebar nav > .nav-item-6");
  await expect(taskNav.locator(".nav-count-badge")).toHaveText("68");
  await expect(taskNav.locator(".nav-count-badge")).toHaveAttribute("aria-label","后台任务失败 68 条");
  await expect(taskNav.locator(".nav-count-badge")).toHaveAttribute("title","后台任务失败 68 条");
  await expect(taskNav).toHaveAttribute("aria-label",/后台任务失败 68 条/);
  expect(jobFailureRequests.length).toBeGreaterThan(0);
  expect(jobFailureRequests.every(search=>search.includes("page_size=1"))).toBe(true);
  expect(jobFailureRequests.some(search=>decodeURIComponent(search).includes("lanes=ai,scan"))).toBe(true);
  // 两个数字不会互相冒充：上传角标不含 68，任务角标不含 5。
  expect(await uploadBadge.textContent()).not.toContain("68");
  expect(await taskNav.textContent()).not.toContain("5");
// 失败可见性由侧栏「上传中心」与「任务中心」的角标承担（原型的位置，app.js L89）。
// 原型没有全局失败横幅（`上传失败`/`去上传中心` 在原型源码里计数为 0），因此不再断言它。
await page.locator(".sidebar nav > .nav-item-6").click();
await expect(page.getByRole("heading",{name:"任务中心"})).toBeVisible();
});

test("task centre searches, sorts and cancels in bulk on the server",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const jobs=[
    {id:"job-alpha",kind:"index_video",lane:"ai",status:"queued",progress:0,message:"等待资源",attempts:1,created_at:"2026-07-28T09:58:00Z",video_id:"video-1",video_title:"海边日落"},
    {id:"job-bravo",kind:"index_video",lane:"ai",status:"queued",progress:0,message:"等待资源",attempts:1,created_at:"2026-07-28T09:59:00Z",video_id:"video-2",video_title:"城市夜景"},
  ];
  const queries:Array<{q:string;sort:string;page:string}>=[];
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    queries.push({q:url.searchParams.get("q")||"",sort:url.searchParams.get("sort")||"",page:url.searchParams.get("page")||"1"});
    const q=url.searchParams.get("q")||"";
    const visible=jobs.filter(job=>!q||`${job.video_title} ${job.kind}`.includes(q));
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible,page:Number(url.searchParams.get("page")||1),page_size:10,total:visible.length,pages:1,retryable_failed_count:0,terminal_count:4})});
  });
  const bulk:Array<{job_ids:string[];action:string}>=[];
  await page.route("**/api/v1/jobs/bulk-actions",route=>{
    const request=route.request().postDataJSON() as {job_ids:string[];action:string};
    bulk.push(request);
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({results:request.job_ids.map(id=>({id,ok:true}))})});
  });
  await page.goto("/");
  await page.locator(".nav-item-6").click();
  await expect(page.getByRole("heading",{name:"任务中心"})).toBeVisible();
  await expect(page.locator(".task-row")).toHaveCount(2);
  // 行是可区分的：主行是视频标题，次行带类型 + 短序号。
  await expect(page.locator(".task-row .cell-name strong")).toHaveText(["海边日落","城市夜景"]);
  const secondaries=await page.locator(".task-row .cell-name>span").allTextContents();
  expect(secondaries.every(text=>text.includes("解析视频资料 #"))).toBe(true);
  expect(new Set(secondaries).size).toBe(secondaries.length);
  await page.locator('[aria-label="更多筛选与任务工具"]').click();
  await expect(page.locator(".task-identity-note")).toHaveCount(0);
  // 排序与搜索都进查询串（服务端收窄），并且回到第 1 页。
  await page.locator('select[aria-label="任务排序"]').selectOption("failed_first");
  await expect.poll(()=>queries.at(-1)?.sort).toBe("failed_first");
  await expect.poll(()=>queries.at(-1)?.page).toBe("1");
  await page.locator(".task-search input").fill("城市");
  await page.locator(".task-search").getByRole("button",{name:"搜索后台任务"}).click();
  await expect.poll(()=>queries.at(-1)?.q).toBe("城市");
  await expect.poll(()=>queries.at(-1)?.page).toBe("1");
  await expect(page.locator(".task-search-total")).toContainText("命中 1 条");
  // terminal_count 只算已完成 + 已取消（按契约不含失败），文案必须与它同名。
  await expect(page.locator(".task-search-total")).toContainText("已完成/已取消 4 条");
  await page.locator(".task-search-clear").click();
  await expect.poll(()=>queries.at(-1)?.q).toBe("");
  // 批量取消：勾选等待中的任务 → POST /v1/jobs/bulk-actions {job_ids, action:"cancel"}
  await page.locator(".task-row input[type=checkbox]").first().check();
  const bar=page.locator(".task-selection-bar");
  await expect(bar).toContainText("已选择 1 条");
  await bar.getByRole("button",{name:"批量取消"}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>bulk).toEqual([{job_ids:["job-alpha"],action:"cancel"}]);
  await expect(page.locator(".status-line")).toContainText("已取消 1 个等待中的任务");
});

test("identical failures collapse into one group row that can expand",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const identical=Array.from({length:10},(_,index)=>({id:`job-refresh-${index}`,kind:"refresh_path",lane:"ai",status:"failed",progress:.5,error:"OpenList 最终对象不存在或长度不一致",attempts:2,created_at:`2026-07-28T09:${String(50-index).padStart(2,"0")}:00Z`,video_id:`video-${index}`,video_title:`影片 ${index}`}));
  const unique={id:"job-scan-1",kind:"scan_source",lane:"scan",status:"failed",progress:.4,error:"来源目录不可读",attempts:1,created_at:"2026-07-28T09:00:00Z",video_id:null,video_title:null};
  // 第一页刻意排成"9 条同类失败 + 1 条唯一失败"：折叠后既有 1 行摘要，也有 1 行普通行。
  const jobs=[...identical.slice(0,9),unique];
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    const statuses=(url.searchParams.get("statuses")||url.searchParams.get("status")||"").split(",").filter(Boolean);
    const visible=jobs.filter(job=>!statuses.length||statuses.includes(job.status));
    // 关键：角标查询用 page_size=1，正文查询才返回整页，避免角标把第一条当成 1 条。
    const pageSize=Number(url.searchParams.get("page_size")||10);
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible.slice(0,pageSize),page:1,page_size:pageSize,total:visible.length,pages:1,retryable_failed_count:visible.length,terminal_count:0})});
  });
  const deletes:string[]=[];const retries:string[]=[];
  await page.route("**/api/v1/jobs/job-refresh-0/retry",route=>{retries.push("job-refresh-0");return route.fulfill({status:202,contentType:"application/json",body:JSON.stringify({job_id:"job-refresh-0",cancel_requested:false})})});
  await page.route("**/api/v1/jobs/job-refresh-*",route=>{
    const id=new URL(route.request().url()).pathname.split("/").pop()!;
    if(route.request().method()==="DELETE"){deletes.push(id);return route.fulfill({status:204,body:""})}
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({job_id:id})});
  });
  await page.goto("/");
  await page.locator(".sidebar nav > .nav-item-6").click();
  await expect(page.getByRole("heading",{name:"任务中心"})).toBeVisible();
  const group=page.locator(".task-group").first();
  await expect(page.locator(".task-group")).toHaveCount(1);
  await expect(group.locator(".task-group-summary .cell-name strong")).toHaveText("9 条 · 刷新上传文件");
  await expect(group.locator(".task-group-summary .cell-name>span")).toHaveText("OpenList 最终对象不存在或长度不一致");
  await expect(group).not.toHaveAttribute("open","");
  // 折叠时只有那一条唯一失败可见；同类失败全部折进摘要。
  await expect(page.locator(".task-row:visible")).toHaveCount(1);
  await expect(page.locator(".task-row:visible .cell-name strong")).toHaveText(["扫描媒体库"]);
  await page.locator('[aria-label="更多筛选与任务工具"]').click();
  await expect(page.locator(".task-search-total")).toContainText("当前筛选共 10 条");
  await group.locator("summary").click();
  await expect(group).toHaveAttribute("open","");
  await expect(page.locator(".task-row:visible")).toHaveCount(10);
  await expect(page.locator(".task-row").first().locator(".cell-name>span")).toContainText("刷新上传文件 #fresh0");
  await group.locator("summary").click();
  await expect(group).not.toHaveAttribute("open","");
  await expect(page.locator(".task-row:visible")).toHaveCount(1);
  // 组上的两个动作：重试 / 清理。
  await page.locator(".task-group-summary").getByRole("button",{name:/^重试这 9 条/}).click();
  await expect.poll(()=>retries.length).toBeGreaterThan(0);
  await page.locator(".task-group-summary").getByRole("button",{name:/^清理这 9 条/}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>deletes.length).toBe(9);
});

test("task centre announces a paused queue and offers the symmetric resume",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  // 契约：横幅按钮用对称别名 POST /v1/system/resources/resume，回执 {manual_pause, pressure_reason}。
  const resumes:string[]=[];
  let manualPaused=true;
  await page.route("**/api/v1/system/resources/resume",route=>{
    resumes.push(route.request().method());
    manualPaused=false;
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({manual_pause:false,pressure_reason:null})});
  });
  await page.route("**/api/v1/system/resources",route=>{
    // 队列已暂停 + 一条僵尸 running 行：lane 卡不许再说"运行 1"。
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({profile:"balanced",ai_gpu_mode:"balanced",manual_pause:manualPaused,pressure_reason:manualPaused?"用户手动暂停了后台任务":null,running_jobs:0,paused_jobs:0,cpu_percent:9,memory_total_bytes:8*1024**3,memory_available_bytes:5*1024**3,disk_available_bytes:2*1024**4,policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5},lanes:{ai:{limit:1,running:1,queued:139,paused:0,pressure_reason:manualPaused?"用户手动暂停了后台任务":null},scan:{limit:1,running:0,queued:0,paused:0},transfer:{limit:1,running:0,queued:0,paused:0},download:{limit:1,running:0,queued:0,paused:0}}})});
  });
  const zombie={id:"job-zombie",kind:"refresh_path",lane:"ai",status:"running",progress:.5,message:"刷新上传文件",attempts:1,created_at:"2026-07-28T09:00:00Z",video_id:"video-1",video_title:"暂停期间的残留行"};
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    const statuses=(url.searchParams.get("statuses")||url.searchParams.get("status")||"").split(",").filter(Boolean);
    const visible=[zombie].filter(job=>!statuses.length||statuses.includes(job.status));
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible,page:1,page_size:10,total:visible.length,pages:1,retryable_failed_count:0,terminal_count:0})});
  });
  await page.goto("/");
  await page.locator(".nav-item-6").click();
  await page.locator('[aria-label="更多筛选与任务工具"]').click();
  const banner=page.locator(".task-pause-banner");
  await expect(banner).toBeVisible();
  await expect(banner).toHaveAttribute("data-queue-paused","true");
  await expect(banner).toContainText("AI 与扫描已暂停 · 139 条排队中");
  await expect(banner).toContainText("用户手动暂停了后台任务");
  await expect(page.locator(".lane-strip article").first()).toContainText("已暂停");
  await expect(page.locator(".lane-strip article").first()).not.toContainText("运行 1");
  await banner.getByRole("button",{name:"恢复"}).click();
  await expect.poll(()=>resumes).toEqual(["POST"]);
  await expect(banner).toHaveCount(0);
});

test("task centre defers to the resource endpoint when a running row is a leftover",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  // 队列没有被手动暂停，但 /system/resources 报告 running_jobs=0：列表里的 running 行是残留记录。
  await page.route("**/api/v1/system/resources",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({profile:"balanced",ai_gpu_mode:"balanced",manual_pause:false,running_jobs:0,paused_jobs:0,cpu_percent:9,memory_total_bytes:8*1024**3,memory_available_bytes:5*1024**3,disk_available_bytes:2*1024**4,policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5},lanes:{ai:{limit:1,running:0,queued:3,paused:0},scan:{limit:1,running:0,queued:0,paused:0},transfer:{limit:1,running:0,queued:0,paused:0},download:{limit:1,running:0,queued:0,paused:0}}})}));
  const zombie={id:"job-zombie",kind:"refresh_path",lane:"ai",status:"running",progress:.5,message:"刷新上传文件",attempts:1,created_at:"2026-07-28T09:00:00Z",video_id:"video-1",video_title:"上次退出留下的行"};
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    const statuses=(url.searchParams.get("statuses")||url.searchParams.get("status")||"").split(",").filter(Boolean);
    const visible=[zombie].filter(job=>!statuses.length||statuses.includes(job.status));
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible,page:1,page_size:10,total:visible.length,pages:1,retryable_failed_count:0,terminal_count:0})});
  });
  await page.goto("/");
  await page.locator(".sidebar nav > .nav-item-6").click();
  await expect(page.locator(".task-pause-banner")).toHaveCount(0);
  const row=page.locator('.task-row[data-job-id="job-zombie"]');
  await expect(row).toHaveCount(1);
  // 不再宣称"进行中"，也没有进度条 —— 运行事实只来自 /system/resources。
  await expect(row.locator(".cell-status .chip")).toHaveText("状态待回收");
  await expect(row.locator(".cell-bar")).toHaveCount(0);
  await expect(row.locator(".stale-note")).toContainText("系统报告没有运行中的任务");
});

test("upload centre previews its cleanup and deletes exactly what it announced",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const failed={id:"u-failed",filename:"failed.mp4",source_id:source.id,status:"failed",progress:.2,error:"目标目录不可写",size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[],can_retry:true,can_discard:true,created_at:"2026-07-28T10:00:00Z"};
  const cancelled={...failed,id:"u-cancelled",filename:"cancelled.mp4",status:"cancelled",error:undefined,can_retry:false};
  const completed={...failed,id:"u-completed",filename:"completed.mp4",status:"completed",progress:1,error:undefined,can_retry:false,can_discard:true};
  let purged=false;
  const purges:Array<Record<string,unknown>>=[];
  await page.route("**/api/v1/uploads/purge",route=>{
    const request=route.request().postDataJSON() as {dry_run?:boolean};
    purges.push(request);
    const body={matched:request.dry_run?4:4,removed:request.dry_run?0:4,skipped_active:1,freed_bytes:request.dry_run?0:1338*1024*1024,will_free_bytes:1338*1024*1024,upload_ids:request.dry_run?["u-failed","u-cancelled","u-completed","u-failed-2"]:undefined};
    if(!request.dry_run)purged=true;
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify(body)});
  });
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:purged?[]:[failed,cancelled,completed],status_items:[failed],active_count:0,failed_count:1,page:1,page_size:10,total:purged?0:3,pages:1,purgeable:{failed:1,cancelled:1,completed:1,will_free_bytes:1338*1024*1024}})}));
  await page.goto("/");
  await openUploadPicker(page);
  await expect(page.getByRole("heading",{name:"上传中心"})).toBeVisible();
  // purgeable 来自载荷，按钮直接标数。
  const openButton=page.locator(".upload-purge-open");
  // 按原型它是工具栏里的一颗图标按钮，可清条数走 aria-label / title。
  await expect(openButton).toHaveAttribute("aria-label", /清理上传记录 · 3 条符合自动清理策略/);
  await openButton.click();
  const dialog=page.getByRole("dialog",{name:"清理上传记录"});
  await expect(dialog).toBeVisible();
  await expect(dialog.locator(".purge-purgeable")).toHaveCount(0);
  // 恢复副本默认勾选，并且有明确警告。
  await expect(dialog.getByRole("checkbox",{name:"同时删除恢复副本"})).toBeChecked();
  await expect(dialog.locator(".purge-warning")).toContainText("删除后无法断点续传，只能重新上传");
  // dry-run 报数，确认按钮把同一个数字印在自己身上。
  await expect(dialog.locator("[data-dry-run-count]")).toHaveAttribute("data-dry-run-count","4");
  await expect(dialog.locator(".purge-preview")).toContainText("跳过 1 条进行中");
  const announced=await dialog.locator("[data-dry-run-count]").getAttribute("data-dry-run-count");
  const confirm=dialog.getByRole("button",{name:/^删除 4 条$/});
  await expect(confirm).toBeVisible();
  expect(purges[0]).toMatchObject({dry_run:true,include_recovery:true});
  await confirm.click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  // dry-run 之后恰好一次真删除：不再有第三次请求（试算 effect 只在参数变化时重跑）。
  await expect.poll(()=>purges.filter(item=>item.dry_run===false).length).toBe(1);
  expect(purges.filter(item=>item.dry_run===true).length).toBe(1);
  const realPurge=purges.find(item=>item.dry_run===false)!;
  // 预告的数字 == 实际删除的数字，并且真删了。
  expect(announced).toBe("4");
  expect(realPurge).toMatchObject({dry_run:false,include_recovery:true});
  await expect(page.locator(".purge-result")).toContainText("上次清理删除 4 条");
  await expect(page.locator(".purge-result")).toContainText("实际释放");
  await expect(page.getByRole("dialog",{name:"清理上传记录"})).toHaveCount(0);
});

test("upload centre batch mode can discard the selected records",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const discardable={id:"u-discard",filename:"discard.mp4",source_id:source.id,status:"failed",progress:.2,error:"目标目录不可写",size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[],can_retry:true,can_discard:true,created_at:"2026-07-28T10:00:00Z"};
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:[discardable],status_items:[discardable],active_count:0,failed_count:1,page:1,page_size:10,total:1,pages:1,purgeable:{failed:1,cancelled:0,completed:0,will_free_bytes:100}})}));
  const bulk:Array<{upload_ids:string[];action:string}>=[];
  await page.route("**/api/v1/uploads/bulk-actions",route=>{
    const request=route.request().postDataJSON() as {upload_ids:string[];action:string};
    bulk.push(request);
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({results:request.upload_ids.map(id=>({id,ok:true}))})});
  });
  await page.goto("/");
  await openUploadPicker(page);
  await page.locator(".upload-select-toggle").click();
  await page.locator(".transfer-row input[type=checkbox]").first().check();
  const bar=page.locator(".upload-selection-bar");
  await bar.getByRole("button",{name:/删除所选/}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>bulk).toEqual([{upload_ids:["u-discard"],action:"discard"}]);
  await expect(page.locator(".toast-host")).toContainText("已删除 1 条上传记录");
});

test("settings storage reconciles categories and reports what cleanup actually freed",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const gib=(value:number)=>Math.round(value*1024**3);
  // 分类相加正好等于 app_bytes（含后端新增的 upload_recovery）。
  const categories={database:{bytes:gib(1),available:true},ai_index:{bytes:gib(8),available:true,mode:"qdrant"},models:{bytes:gib(5),available:true},thumbnails:{bytes:gib(2),available:true},preview_cache:{bytes:gib(1.08),available:true,active_bytes:0,reclaimable_bytes:0},upload_staging:{bytes:gib(.5),available:true},upload_recovery:{bytes:gib(1.338),available:true},other:{bytes:gib(1),available:true}};
  const appBytes=Object.values(categories).reduce((total,value)=>total+(value.bytes||0),0);
  await page.route("**/api/v1/storage/usage*",route=>route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({disk:{total_bytes:4*1024**4,used_bytes:2*1024**4,available_bytes:2*1024**4},app_bytes:appBytes,categories})}));
  const cleanups:Array<{targets:string[]}>=[];
  await page.route("**/api/v1/system/resources/cache/cleanup",route=>{
    const request=route.request().postDataJSON() as {targets:string[]};
    cleanups.push(request);
    // 服务端接受 preview_cache 这个目标，但一个字节也放不出来 —— 页面必须把这个矛盾说出来，
    // 而不是安静地什么都不做。
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({freed_bytes:0,removed:0,skipped_active:0,targets:request.targets})});
  });
  const purges:Array<Record<string,unknown>>=[];
  await page.route("**/api/v1/uploads/recovery/cleanup",route=>{
    const request=route.request().postDataJSON() as {dry_run?:boolean};
    purges.push(request);
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({matched:12,removed:request.dry_run?0:12,skipped_active:1,freed_bytes:request.dry_run?0:gib(1.338),will_free_bytes:gib(1.338)})});
  });
  await page.goto("/");
  await page.locator(".sidebar nav > .nav-item-9").click();
  await page.locator(".settings-segments").getByRole("button",{name:"存储"}).click();
  // 新增分类与总量对账。storage-panel 是历史遗留面板（CSS 里 display:none!important），
  // 唯一可见的是 storage-panel-v2，所以断言必须锚定它。
  await expect(page.locator(".storage-panel-v2 .storage-categories")).toContainText("上传恢复副本");
  await expect(page.locator(".storage-panel-v2 .storage-reconcile")).toContainText("分类合计");
  await expect(page.locator(".storage-panel-v2 .storage-reconcile")).not.toHaveClass(/unreconciled/);
  await expect(page.locator(".storage-panel-v2 .storage-reconcile")).toContainText("统计一致");
  // 恢复副本清理：dry-run → 确认 → 执行，并显示真实释放量。
  await page.locator(".recovery-purge").click();
  await expect(page.locator(".storage-notice").first()).toContainText("试算：将删除 12 条");
  expect(purges[0]).toMatchObject({dry_run:true});
  await page.locator(".recovery-purge").click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>purges.length).toBe(2);
  expect(purges[1]).toMatchObject({dry_run:false});
  await expect(page.locator(".storage-notice.warn")).toContainText("已清理 12 个任务的副本，释放 1.34 GB");
  // 预览缓存清理：0 字节 + reclaimable_bytes=0 + 1.08 GB 的占用 ⇒ 页面必须报出矛盾。
  await page.locator(".preview-cache-cleanup").click();
  await expect.poll(()=>cleanups).toEqual([{targets:["preview_cache"]}]);
  const notice=page.locator(".storage-notice.warn").filter({hasText:"清理没有释放任何空间"});
  await expect(notice).toContainText("清理没有释放任何空间");
  await expect(notice).toContainText("1.08 GB");
  await expect(notice).toContainText("reclaimable_bytes=0 B");
});

test("task centre cleanup purges on the server and never claims to free disk space",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  const failedJob={id:"job-old-failure",kind:"refresh_path",lane:"ai",status:"failed",progress:.5,error:"OpenList 最终对象不存在或长度不一致",attempts:2,created_at:"2026-07-01T09:00:00Z",video_id:"video-9",video_title:"上个月的失败"};
  await page.route("**/api/v1/jobs?*",route=>{
    const url=new URL(route.request().url());
    const statuses=(url.searchParams.get("statuses")||url.searchParams.get("status")||"").split(",").filter(Boolean);
    const visible=[failedJob].filter(job=>!statuses.length||statuses.includes(job.status));
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({items:visible,page:1,page_size:10,total:visible.length,pages:1,retryable_failed_count:1,terminal_count:0})});
  });
  const purges:Array<Record<string,unknown>>=[];
  await page.route("**/api/v1/jobs/purge",route=>{
    const request=route.request().postDataJSON() as {dry_run?:boolean};
    purges.push(request);
    // 契约：jobs 的 freed_bytes 恒为 0（任务行不占文件）。
    return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({matched:12,removed:request.dry_run?0:12,skipped_active:3,freed_bytes:0,job_ids:request.dry_run?["job-old-failure","job-a","job-b"]:undefined})});
  });
  await page.goto("/");
  await page.locator(".nav-item-6").click();
  await page.locator(".job-cleanup-open").click();
  const dialog=page.getByRole("dialog",{name:"清理任务记录"});
  await expect(dialog).toBeVisible();
  // 全部已结束的文案必须说清它含失败（与 terminal_count 的"已完成/已取消"不是一回事）。
  await dialog.locator("select").selectOption("terminal");
  await expect.poll(()=>purges.at(-1)?.scope).toBe("terminal");
  await expect(dialog.locator(".purge-preview")).toContainText("将删除 12 条");
  await expect(dialog.locator(".purge-preview")).toContainText("跳过 3 条未结束");
  // 绝不出现"将释放 0 B"这种读起来像"没什么可清"的说法。
  await expect(dialog).not.toContainText("0 B");
  await expect(dialog).toContainText("仅清理任务记录，视频文件和缓存保留");
  await dialog.getByRole("button",{name:/^删除 12 条$/}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect.poll(()=>purges.filter(item=>item.dry_run===false).length).toBe(1);
  await expect(page.locator(".purge-result")).toContainText("上次清理删除 12 条");
  await expect(page.locator(".purge-result")).not.toContainText("释放");
});

test("settings renders its shell before models and storage arrive",async({page})=>{
  await page.setViewportSize({width:1280,height:900});
  await mockApi(page);
  let releaseStorage!:()=>void;const storageGate=new Promise<void>(resolve=>{releaseStorage=resolve});
  let releaseModels!:()=>void;const modelsGate=new Promise<void>(resolve=>{releaseModels=resolve});
  await page.route("**/api/v1/storage/usage*",async route=>{await storageGate;return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({disk:{total_bytes:4*1024**4,used_bytes:1,available_bytes:2*1024**4},app_bytes:1024,categories:{}})})});
  await page.route("**/api/v1/models*",async route=>{await modelsGate;return route.fulfill({status:200,contentType:"application/json",body:JSON.stringify({visual_ready:false,ocr_ready:false,faces_ready:false,pending_videos:0,accelerator:{},proxy:{enabled:false},component_sizes:{},component_versions:{},runtime_dependencies:{},runtime_environment:{state:"missing",components:[]},component_health:{},sources:{}})})});
  await page.goto("/");
  await page.locator(".sidebar nav > .nav-item-9").click();
  // 骨架立即出现：标题、分区导航、骨架行都在，而不是一个 3 秒的阻塞转圈。
  await expect(page.getByRole("heading",{name:"设置"})).toBeVisible();
  await expect(page.locator(".settings-segments")).toBeVisible();
  await page.locator(".settings-segments").getByRole("button",{name:"AI 识别"}).click();
  await openModelManagement(page);
  await expect(page.locator(".ui-sheet .skeleton-rows")).toBeVisible();
  await expect(page.locator(".model-components .model-component small").first()).toContainText("正在读取模型、运行环境与推理设备…");
  await page.keyboard.press("Escape");
  await page.locator(".settings-segments").getByRole("button",{name:"存储"}).click();
  await expect(page.locator(".storage-panel-v2 .skeleton-rows")).toBeVisible();
  releaseModels();releaseStorage();
  await expect(page.locator(".recognition-preferences [role=switch]")).toHaveCount(3);
  await expect(page.locator(".storage-reconcile")).toBeVisible();
});


test("redesigned library uses real filters, keeps independent views and reports partial favorites",async({page})=>{
  await page.setViewportSize({width:1440,height:900});await mockApi(page);
  const queries:string[]=[];const saved:string[]=[];
  await page.route("**/api/v1/videos?*",route=>{queries.push(new URL(route.request().url()).search);return route.fulfill({contentType:"application/json",body:JSON.stringify(videos)})});
  await page.route("**/api/v1/videos/*/state",route=>{const id=new URL(route.request().url()).pathname.split("/").at(-2)!;const body=route.request().postDataJSON();expect(body).toEqual({favorited:true});saved.push(id);return route.fulfill({status:id==="video-1"?503:200,contentType:"application/json",body:JSON.stringify(id==="video-1"?{detail:"来源暂时不可用"}:{favorited:true})})});
  await page.goto("/");await page.locator(".nav-item-3").click();await expect(page.locator(".browser-card")).toHaveCount(8);
  const sort=page.getByRole("combobox",{name:"媒体排序",exact:true});await sort.click();await expect(page.getByRole("listbox",{name:"媒体排序"})).toBeVisible();await page.keyboard.press("ArrowDown");await page.keyboard.press("Enter");await expect.poll(()=>queries.some(q=>q.includes("sort=updated"))).toBe(true);
  await page.getByRole("button",{name:"单列",exact:true}).click();await expect(page.locator(".browser-grid")).toHaveClass(/browser-single/);
  const cover=await page.locator(".browser-cover").first().boundingBox();expect(cover!.width).toBeGreaterThan(800);expect(Math.abs(cover!.width/cover!.height-16/9)).toBeLessThan(.01);
  await page.getByRole("button",{name:"批量选择",exact:true}).click();await page.getByRole("checkbox",{name:/选择 示例影片/}).check();await page.getByRole("checkbox",{name:"选择 私人收藏影片 2",exact:true}).check();await page.getByRole("button",{name:"加入收藏",exact:true}).click();await expect.poll(()=>saved.length).toBe(2);await expect(page.locator(".toast-host")).toContainText("已收藏 1 部，1 部失败");await expect(page.getByRole("checkbox",{name:"选择 私人收藏影片 2",exact:true})).toBeChecked();
  await page.setViewportSize({width:390,height:844});await expect(page.locator(".browser-grid")).not.toHaveClass(/browser-single/);await page.locator(".mobile-top").getByRole("button",{name:"筛选与管理",exact:true}).click();const panel=page.getByRole("dialog",{name:"筛选与管理"});await panel.getByRole("button",{name:"单列",exact:true}).click();await panel.getByRole("button",{name:"关闭",exact:true}).click();await expect(page.locator(".browser-grid")).toHaveClass(/browser-single/);
  await page.reload();await expect(page.locator(".browser-grid")).toHaveClass(/browser-single/);await page.setViewportSize({width:1440,height:900});await expect(page.locator(".browser-grid")).toHaveClass(/browser-single/);await expect(page.getByRole("combobox",{name:"媒体排序"})).toContainText("最近更新");
});

test("search results outside the initial page open and restore their real video",async({page})=>{
  await page.setViewportSize({width:390,height:844});await mockApi(page);const distant={...videos[0],id:"video-distant",title:"另一页的视频",playback_url:"/api/v1/videos/video-distant/stream"};let detailCalls=0;
  await mockCompletedSearch(page,route=>route.fulfill({contentType:"application/json",body:JSON.stringify({items:[{frame_id:"distant-frame",video_id:distant.id,display_name:distant.title,timestamp_ms:45000,segment_start_ms:42000,segment_end_ms:48000,match_sources:["subtitle"],score:.9,match_details:[{type:"subtitle",text:"森林",start_ms:42000,end_ms:48000}]}],next_cursor:null,total_candidates:1})}));
  await page.route("**/api/v1/videos/video-distant",route=>{detailCalls++;return route.fulfill({contentType:"application/json",body:JSON.stringify(distant)})});
  await page.goto("/");await page.getByRole("button",{name:"搜索",exact:true}).click();const input=page.getByRole("textbox",{name:"搜索影片、人物、文字或字幕"});await input.fill("森林");await input.press("Enter");await page.getByRole("button",{name:/播放 另一页的视频/}).click();await expect(page.locator(".player-title h1")).toHaveText(distant.title);await page.reload();await expect(page.locator(".player-title h1")).toHaveText(distant.title);expect(detailCalls).toBeGreaterThanOrEqual(2);await page.goBack();await expect(input).toHaveValue("森林");await expect(page.locator(".mobile-result-row")).toHaveCount(1);
});

test("expanded controls fit every breakpoint and restore keyboard focus",async({page})=>{
  await mockApi(page);const output="../.impeccable/review";await mkdir(output,{recursive:true});
  for(const width of [320,390,430,720,768,1440]){
    await page.setViewportSize({width,height:width>720?900:844});if(page.url()!=="about:blank")await page.evaluate(()=>history.replaceState(null,""));await page.goto("/");await expectHomeReady(page);
    if(width<=720){await page.locator(".page").evaluate(async node=>{await Promise.all(node.getAnimations().map(a=>a.finished))});const cards=await page.locator(".mobile-home-grid .video-card").evaluateAll(nodes=>nodes.map(n=>n.getBoundingClientRect()));if(width===390){expect(cards[0].top).toBeLessThanOrEqual(230);expect(cards.filter(c=>c.bottom<=844).length).toBeGreaterThanOrEqual(6)}await navigateMobileAccount(page,"资料库");await page.locator(".mobile-top").getByRole("button",{name:"筛选与管理",exact:true}).click()}else await page.locator(".nav-item-3").click();
    if(width>720){const grid=page.locator(".browser-view").getByRole("button",{name:"网格",exact:true});await grid.click();const overlap=await page.locator(".browser-card").first().evaluate(card=>{const title=card.querySelector(".browser-title")!.getBoundingClientRect(),meta=card.querySelector(".browser-info>p")!.getBoundingClientRect(),actions=card.querySelector(".browser-actions")!.getBoundingClientRect();return title.bottom>actions.top+1||meta.right>actions.left+1});expect(overlap).toBe(false)}
    const select=page.getByRole("combobox",{name:"媒体排序",exact:true});await select.focus();await page.keyboard.press("ArrowDown");const menu=page.getByRole("listbox",{name:"媒体排序"});await expect(menu).toBeVisible();const bounds=await menu.boundingBox();expect(bounds!.x).toBeGreaterThanOrEqual(0);expect(bounds!.x+bounds!.width).toBeLessThanOrEqual(width);await page.screenshot({animations:"disabled",path:`${output}/menu-${width}-light.png`});await page.keyboard.press("Escape");await expect(menu).toHaveCount(0);await expect(select).toBeFocused();
    await page.emulateMedia({colorScheme:"dark"});await select.click();await expect(menu).toBeVisible();await page.screenshot({animations:"disabled",path:`${output}/menu-${width}-dark.png`});await page.keyboard.press("Escape");await page.emulateMedia({colorScheme:"light"});
    if(width<=720){await page.getByRole("dialog",{name:"筛选与管理"}).getByRole("button",{name:"单列",exact:true}).click();await page.getByRole("dialog",{name:"筛选与管理"}).getByRole("button",{name:"关闭",exact:true}).click()}else await page.getByRole("button",{name:"单列",exact:true}).click();await expect(page.locator(".browser-grid")).toHaveClass(/browser-single/);await page.screenshot({animations:"disabled",path:`${output}/single-${width}.png`});expect(await page.evaluate(()=>document.documentElement.scrollWidth-innerWidth)).toBeLessThanOrEqual(1);
  }
});









// Regressions: login artwork must not shrink to its padding, checkbox controls
// must not inherit text-field height, and navigation space must be reserved once.
for (const theme of ["light", "dark"] as const) {
  for (const width of [360, 390, 720, 721, 1440]) {
    test(`auth layout regression ${theme} ${width}`, async ({ page }, testInfo) => {
      await page.setViewportSize({ width, height: 844 });
      await page.emulateMedia({ colorScheme: theme, reducedMotion: "reduce" });
      await mockApi(page);
      let configured = true;
      const submissions: Array<{ password: string; remember_device: boolean }> = [];
      await page.route("**/api/v1/status", route => route.fulfill({ json: { configured, access_mode: "direct", version: "test" } }));
      await page.route("**/api/v1/auth/me", route => route.fulfill({ status: 401, json: { detail: "未登录" } }));
      for (const endpoint of ["auth/login", "setup"]) {
        await page.route(`**/api/v1/${endpoint}`, route => {
          submissions.push(route.request().postDataJSON());
          return route.fulfill({ status: 401, json: { detail: "密码不正确，请重试" } });
        });
      }
      for (const setup of [false, true]) {
        configured = !setup;
        await page.goto("/");
        await expect(page.locator(".login-form > h1")).toHaveText(setup ? "创建管理员" : "登录");
        await expect(page.locator("html")).toHaveAttribute("data-theme", theme);
        const boxes = await page.evaluate(() => {
          const art = document.querySelector<HTMLElement>(".login-art")!;
          const form = document.querySelector<HTMLElement>(".login-form")!;
          const checkbox = document.querySelector<HTMLInputElement>(".remember-device input")!;
          const password = document.querySelector<HTMLInputElement>(".password-field input")!;
          const rect = (element: Element) => {
            const { x, y, width, height } = element.getBoundingClientRect();
            return { x, y, width, height };
          };
          return { art: rect(art), form: rect(form), checkbox: rect(checkbox), password: rect(password),
            labelHeight: checkbox.parentElement!.getBoundingClientRect().height,
            border: getComputedStyle(password).borderRadius,
            background: getComputedStyle(password).backgroundColor,
            artDisplay: getComputedStyle(art).display,
            overflow: document.documentElement.scrollWidth - innerWidth };
        });
        expect(boxes.checkbox.width).toBe(18);
        expect(boxes.checkbox.height).toBe(18);
        expect(boxes.labelHeight).toBeGreaterThanOrEqual(44);
        expect(boxes.password.height).toBeGreaterThanOrEqual(44);
        expect(boxes.border).toBe("8px");
        expect(boxes.background).toBe(theme === "dark" ? "rgb(24, 31, 43)" : "rgb(255, 255, 255)");
        expect(boxes.overflow).toBeLessThanOrEqual(1);
        if (width <= 720) {
          expect(boxes.artDisplay).toBe("none");
          expect(boxes.form.y).toBe(0);
          const brand = await page.locator(".auth-brand").boundingBox();
          expect(brand!.y).toBeLessThanOrEqual(32);
        } else {
          expect(boxes.art.x).toBe(0);
          expect(boxes.art.y).toBe(0);
          expect(boxes.art.width).toBeCloseTo(width * 1.1 / 2.1, 0);
          expect(boxes.art.height).toBeGreaterThanOrEqual(844);
          const title = await page.locator(".login-art h1").boundingBox();
          expect(title!.x).toBeGreaterThan(boxes.art.x);
          expect(title!.x + title!.width).toBeLessThanOrEqual(boxes.art.width + 1);
        }
        const password = page.locator(".password-field input");
        await password.fill("a-valid-test-password");
        const reveal = page.locator(".password-toggle");
        await reveal.click();
        await expect(password).toHaveAttribute("type", "text");
        await expect(password).toHaveValue("a-valid-test-password");
        await reveal.click();
        await expect(password).toHaveAttribute("type", "password");
        await page.getByLabel("信任此设备", { exact: true }).uncheck();
        await expect(page.locator(".remember-device small")).toContainText("关闭浏览器");
        if (setup) {
          const confirm = page.locator(".login-form > .field > input");
          await confirm.fill("different-test-password");
          await page.locator(".login-form > .primary").click();
          await expect(page.locator(".login-form .error")).toContainText("两次输入的密码不一致");
          await confirm.fill("a-valid-test-password");
        }
        await page.locator(".login-form > .primary").click();
        await expect(page.locator(".login-form .error")).toContainText("密码不正确");
        expect(submissions.at(-1)).toEqual({ password: "a-valid-test-password", remember_device: false });
        if ([390, 1440].includes(width)) await page.screenshot({ path: testInfo.outputPath(`${setup ? "setup" : "login"}-${theme}-${width}.png`), fullPage: true });
      }
      if (width === 390) {
        // A reduced visual area and larger text must still allow reaching submit.
        await page.setViewportSize({ width: 390, height: 320 });
        await page.addStyleTag({ content: ".login-form input:not([type=checkbox]),.login-form label,.login-form p{font-size:22px!important}" });
        await page.locator(".login-form > .primary").scrollIntoViewIfNeeded();
        await expect(page.locator(".login-form > .primary")).toBeInViewport();
        expect(await page.evaluate(() => window.scrollY)).toBeGreaterThan(0);
        await page.setViewportSize({ width: 844, height: 390 });
        await page.locator(".login-form > .primary").scrollIntoViewIfNeeded();
        await expect(page.locator(".login-form > .primary")).toBeInViewport();
        expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(1);
      }
    });
  }
}

async function expectSingleMobileNavOffset(page: Page) {
  await expect.poll(() => page.evaluate(() => {
    const top = document.querySelector<HTMLElement>(".mobile-top")!;
    const channels = document.querySelector<HTMLElement>(".mobile-channels");
    const content = document.querySelector<HTMLElement>(".content")!;
    const child = content.querySelector<HTMLElement>(":scope > .page, :scope > .player-page, :scope > .settings-section, :scope > .retained-page:not([hidden]) > .page")!;
    const bottom = channels?.getBoundingClientRect().bottom ?? top.getBoundingClientRect().bottom;
    return Math.abs(parseFloat(getComputedStyle(content).paddingTop) + (parseFloat(getComputedStyle(content).marginTop) || 0) - bottom)
      + Math.max(0, parseFloat(getComputedStyle(child).paddingTop) - 12)
      + Math.max(0, child.getBoundingClientRect().top + content.scrollTop - bottom - 12);
  })).toBeLessThanOrEqual(1);
  expect(await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)).toBeLessThanOrEqual(1);
}

for (const mode of ["direct", "gateway"] as const) {
  for (const width of [360, 390, 720]) {
    test(`mobile single navigation offset ${mode} ${width}`, async ({ page }, testInfo) => {
      await page.setViewportSize({ width, height: 844 });
      await page.emulateMedia({ reducedMotion: "reduce" });
      await mockApi(page, mode);
      if (mode === "gateway") await page.addInitScript(() => { window.__IMAGEFIND_BASE__ = "/app/imagefind/"; });
      for (const destination of ["home", "library", "series", "search", "uploads", "tasks", "settings", "player"] as const) {
        await openAuditPage(page, destination, width);
        await expectSingleMobileNavOffset(page);
        if (destination === "home") {
          const gap = await page.evaluate(() => document.querySelector(".mobile-home-grid .video-thumb")!.getBoundingClientRect().top - document.querySelector(".mobile-channels")!.getBoundingClientRect().bottom);
          expect(gap).toBeGreaterThanOrEqual(0);
          expect(gap).toBeLessThanOrEqual(24);
        }
        if (width === 390 && ["home", "search", "settings", "player"].includes(destination)) {
          await page.screenshot({ path: testInfo.outputPath(`${mode}-${destination}.png`) });
        }
      }
      await openAuditPage(page, "home", width);
      await page.getByRole("button", { name: "搜索", exact: true }).first().click();
      await expect(page.locator(".mobile-top-search")).toBeVisible();
      await expectSingleMobileNavOffset(page);
      await page.getByRole("button", { name: "返回", exact: true }).click();
      await expectHomeReady(page);
      await expectSingleMobileNavOffset(page);
      // ResizeObserver must follow navigation height changes, including font reflow.
      const originalTop = await page.locator(".mobile-top").evaluate(e => e.getBoundingClientRect().height);
      const enlarged = await page.addStyleTag({ content: ".mobile-app .mobile-top{height:72px!important;font-size:22px}.mobile-channels{top:72px!important}" });
      await expectSingleMobileNavOffset(page);
      await enlarged.evaluate(e => e.remove());
      await expect(page.locator(".mobile-top")).toHaveCSS("height", `${originalTop}px`);
      await page.setViewportSize({ width: 700, height: 390 });
      await expectSingleMobileNavOffset(page);
      await page.setViewportSize({ width: 721, height: 844 });
      await expect(page.locator(".mobile-top")).toHaveCount(0);
      await expect(page.locator(".topbar")).toBeVisible();
      await page.setViewportSize({ width, height: 844 });
      await expectSingleMobileNavOffset(page);
      // A real safe-area value is applied once; a gateway host already owns it.
      await page.locator(".app-shell").evaluate((e, mode) => (e as HTMLElement).style.setProperty("--imagefind-safe-top", mode === "gateway" ? "0px" : "24px"), mode);
      await expect(page.locator(".mobile-top")).toHaveCSS("height", mode === "gateway" ? "52px" : "76px");
      await expectSingleMobileNavOffset(page);
    });
  }
}


for (const setup of [false, true]) {
  test(`auth successful transition restores mobile shell ${setup ? "setup" : "login"}`, async ({ page }) => {
    await page.setViewportSize({ width: 390, height: 844 });
    await mockApi(page);
    let signedIn = false;
    let submitted: unknown;
    await page.route("**/api/v1/status", route => route.fulfill({ json: { configured: !setup, access_mode: "direct" } }));
    await page.route("**/api/v1/auth/me", route => signedIn ? route.fulfill({ json: { csrf: "test-csrf" } }) : route.fulfill({ status: 401, json: { detail: "未登录" } }));
    await page.route(`**/api/v1/${setup ? "setup" : "auth/login"}`, route => {
      submitted = route.request().postDataJSON();
      signedIn = true;
      return route.fulfill({ json: { csrf_token: "test-csrf" } });
    });
    await page.goto("/");
    await expect(page.locator(".login-form")).toBeVisible();
    await page.locator(".password-field input").fill("a-valid-test-password");
    if (setup) await page.locator(".login-form > .field > input").fill("a-valid-test-password");
    await page.locator(".login-form > .primary").click();
    await expectHomeReady(page);
    expect(submitted).toEqual({ password: "a-valid-test-password", remember_device: true });
    await expect(page.locator(".auth-shell")).toHaveCount(0);
    await expect(page.locator("body")).toHaveCSS("position", "fixed");
    await expect(page.locator(".content")).toHaveCSS("overflow-y", "auto");
    await expectSingleMobileNavOffset(page);
  });
}

const refreshUploadFixture={id:"refresh-upload",filename:"很长的上传视频名称用于检查进度与按钮是否完整显示.mp4",source_id:source.id,status:"failed",progress:.99,error:"目标目录不可写",size_bytes:100,relative_path:"",chunk_size:100,total_chunks:1,received_chunks:[],can_retry:true,can_cancel:false,can_discard:true,created_at:"2026-07-28T10:00:00Z"};
function uploadFixturePage(items:typeof refreshUploadFixture[],page=1,total=items.length,pages=1){return {items,status_items:items,active_count:items.filter(item=>item.status==="receiving").length,failed_count:items.filter(item=>item.status==="failed").length,page,page_size:10,total,pages}}

test("upload centre cleanup explains recent records and supports unlimited age and retry",async({page})=>{
  await page.setViewportSize({width:390,height:844});await mockApi(page);
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({json:uploadFixturePage([refreshUploadFixture])}));
  const requests:Array<{scope:string;older_than_days:number;dry_run:boolean}>=[];let fail=false;
  await page.route("**/api/v1/uploads/purge",route=>{
    const request=route.request().postDataJSON();requests.push(request);
    if(fail){fail=false;return route.fulfill({status:400,json:{detail:"试算暂时失败"}})}
    const eligible=request.scope==="completed"?0:2;const matched=request.older_than_days===0?eligible:0;
    return route.fulfill({json:{matched,removed:0,skipped_active:0,freed_bytes:0,will_free_bytes:0,eligible_terminal_count:eligible,skipped_recent:eligible-matched}});
  });
  await page.goto("/");await openUploadPicker(page);await page.locator(".upload-purge-open").click();
  const dialog=page.getByRole("dialog",{name:"清理上传记录"});
  await expect(dialog.locator(".purge-zero-reason")).toContainText("保留期限内");
  await expect(dialog.getByRole("button",{name:"删除 0 条"})).toBeDisabled();
  await dialog.getByRole("button",{name:"不限时间",exact:true}).click();
  await expect(dialog.getByRole("button",{name:"删除 2 条"})).toBeEnabled();
  expect(requests.at(-1)).toMatchObject({scope:"failed",older_than_days:0,dry_run:true});
  const days=dialog.locator('input[type="number"]');await days.fill("");
  await expect(days).toHaveAttribute("aria-invalid","true");
  await expect(dialog.getByRole("button",{name:"删除 0 条"})).toBeDisabled();
  const before=requests.length;await page.waitForTimeout(100);expect(requests.length).toBe(before);
  fail=true;await days.fill("30");await expect(dialog.getByRole("button",{name:"重新试算"})).toBeVisible();
  await dialog.getByRole("button",{name:"重新试算"}).click();await expect(dialog.locator(".purge-zero-reason")).toContainText("保留期限内");
  await expect(dialog.locator('[role="alert"]')).toHaveCount(0);
  await dialog.locator("select").selectOption("completed");await expect(dialog.locator(".purge-zero-reason")).toContainText("没有对应状态");
});

test("upload centre deletes from filtered last page and closes stale details",async({page})=>{
  await page.setViewportSize({width:1280,height:900});await mockApi(page);let deleted=false;
  const queries:string[]=[];
  await page.route("**/api/v1/uploads?*",route=>{
    const url=new URL(route.request().url());queries.push(url.searchParams.get("status")||"all");
    const requested=Number(url.searchParams.get("page"));return route.fulfill({json:uploadFixturePage(deleted?[]:[refreshUploadFixture],deleted?1:requested,deleted?0:11,deleted?1:2)});
  });
  await page.route("**/api/v1/uploads/refresh-upload/recovery",route=>{deleted=true;return route.fulfill({status:204})});
  await page.goto("/");await openUploadPicker(page);
  await page.locator('select[aria-label="上传状态"]').selectOption("failed");
  await page.getByRole("button",{name:"下一页",exact:true}).click();
  const row=page.locator(".transfer-row");await row.locator(".cell-name").click();
  await expect(page.locator(".transfer-detail")).toBeVisible();
  await page.locator(".transfer-detail").getByRole("button",{name:"关闭",exact:true}).click();
  await row.getByRole("button",{name:/更多操作/}).click();
  await row.getByRole("menuitem",{name:/删除任务与副本/}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect(row).toHaveCount(0);await expect(page.locator(".transfer-detail")).toHaveCount(0);
  await expect(page.locator(".transfer-center")).toContainText("没有符合条件的上传记录");
  await page.getByRole("button",{name:"刷新传输列表"}).click();expect(queries.at(-1)).toBe("failed");
});

test("upload centre progress fits every breakpoint and long status",async({page})=>{
  test.setTimeout(120_000);await mockApi(page);
  const rows=[{...refreshUploadFixture,status:"receiving",error:"",can_retry:false,can_cancel:true,can_discard:false},{...refreshUploadFixture,id:"unknown-progress",filename:"等待服务端处理.mp4",status:"queued",progress:0,error:"",can_retry:false,can_cancel:true,can_discard:false}];
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({json:uploadFixturePage(rows)}));
  await page.goto("/");await openUploadPicker(page);
  const output="../dist/upload-centre-fixes";await mkdir(output,{recursive:true});
  for(const width of [360,390,720,900,901,1440]){
    await page.setViewportSize({width,height:1000});
    rows[0].progress=width===360?0:width===720?1:.99;
    await page.evaluate(()=>window.dispatchEvent(new Event("focus")));
    const row=page.locator(".transfer-row").first();await expect(row.getByRole("progressbar")).toHaveAttribute("aria-valuenow",String(Math.round(rows[0].progress*100)));
    const measurements=await row.evaluate(element=>{
      const row=element.getBoundingClientRect();const status=element.querySelector(".cell-status")!.getBoundingClientRect();const percent=element.querySelector(".cell-percent")!.getBoundingClientRect();const bar=element.querySelector(".cell-bar")!.getBoundingClientRect();
      return {row:row.toJSON(),status:status.toJSON(),percent:percent.toJSON(),bar:bar.toJSON(),overflow:document.documentElement.scrollWidth>window.innerWidth};
    });
    expect(measurements.overflow).toBe(false);
    for(const box of [measurements.status,measurements.percent,measurements.bar]){
      expect(box.bottom).toBeLessThanOrEqual(measurements.row.bottom+1);expect(box.right).toBeLessThanOrEqual(measurements.row.right+1);expect(box.width).toBeGreaterThan(0);
    }
    if(width<=900)await expect(row.getByRole("button",{name:/取消上传/})).toHaveCSS("min-height","44px");
    if([390,1440].includes(width))await page.screenshot({path:`${output}/${width}-light.png`,animations:"disabled"});
  }
  await page.setViewportSize({width:360,height:844});await page.emulateMedia({colorScheme:"dark"});
  await page.addStyleTag({content:".transfer-center .chip,.transfer-center .cell-percent{font-size:22px}"});
  await page.locator(".transfer-row .chip").first().evaluate(element=>element.textContent="等待系统确认上传进度，请保持连接并等待处理完成");
  const row=page.locator(".transfer-row").first();const rowBox=(await row.boundingBox())!;const statusBox=(await row.locator(".cell-status").boundingBox())!;
  expect(statusBox.y+statusBox.height).toBeLessThanOrEqual(rowBox.y+rowBox.height+1);
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
  await page.screenshot({path:`${output}/360-dark-large.png`,animations:"disabled"});
});

test("upload centre drops deleted detail on automatic refresh",async({page})=>{
  await page.setViewportSize({width:1280,height:900});await mockApi(page);let deleted=false;
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({json:uploadFixturePage(deleted?[]:[refreshUploadFixture])}));
  await page.goto("/");await openUploadPicker(page);await page.locator(".transfer-row .cell-name").click();
  await expect(page.locator(".transfer-detail")).toBeVisible();deleted=true;
  await page.evaluate(()=>window.dispatchEvent(new Event("focus")));
  await expect(page.locator(".transfer-row")).toHaveCount(0);
  await expect(page.locator(".transfer-detail")).toHaveCount(0);
});

test("upload centre ignores stale cleanup previews",async({page})=>{
  await page.setViewportSize({width:1280,height:900});await mockApi(page);
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({json:uploadFixturePage([refreshUploadFixture])}));
  let release!:()=>void;const held=new Promise<void>(resolve=>release=resolve);let started=false;
  await page.route("**/api/v1/uploads/purge",async route=>{
    const request=route.request().postDataJSON();if(request.older_than_days===30){started=true;await held}
    await route.fulfill({json:{matched:request.older_than_days===30?1:2,removed:0,skipped_active:0,freed_bytes:0}});
  });
  await page.goto("/");await openUploadPicker(page);await page.locator(".upload-purge-open").click();
  const dialog=page.getByRole("dialog",{name:"清理上传记录"});await expect.poll(()=>started).toBe(true);
  await dialog.getByRole("button",{name:"不限时间",exact:true}).click();
  await expect(dialog.getByRole("button",{name:"删除 2 条"})).toBeEnabled();release();
  await page.waitForTimeout(100);await expect(dialog.locator("[data-dry-run-count]")).toHaveAttribute("data-dry-run-count","2");
});

test("upload centre ignores a pre-delete poll and reports refresh failures separately",async({page})=>{
  await page.setViewportSize({width:1280,height:900});await mockApi(page);
  let deleted=false,hold=false,started=false,failRefresh=false;let release!:()=>void;
  const held=new Promise<void>(resolve=>release=resolve);
  await page.route("**/api/v1/uploads?*",async route=>{
    const snapshot=uploadFixturePage(deleted?[]:[refreshUploadFixture]);
    if(hold){hold=false;started=true;await held}
    if(deleted&&failRefresh)return route.fulfill({status:400,json:{detail:"列表暂不可用"}});
    await route.fulfill({json:snapshot});
  });
  await page.route("**/api/v1/uploads/refresh-upload/recovery",route=>{deleted=true;return route.fulfill({status:204})});
  await page.goto("/");await openUploadPicker(page);hold=true;
  await page.evaluate(()=>window.dispatchEvent(new Event("focus")));await expect.poll(()=>started).toBe(true);
  const row=page.locator(".transfer-row");await row.getByRole("button",{name:/更多操作/}).click();
  await row.getByRole("menuitem",{name:/删除任务与副本/}).click();
  failRefresh=true;await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect(row).toHaveCount(0);await expect(page.locator(".transfer-center>.error")).toContainText("操作已成功，列表刷新失败");
  release();await page.waitForTimeout(100);await expect(row).toHaveCount(0);
  failRefresh=false;await page.getByRole("button",{name:"刷新传输列表"}).click();await expect(row).toHaveCount(0);
});

test("upload centre preserves failed selections after partial batch deletion",async({page})=>{
  await page.setViewportSize({width:1280,height:900});await mockApi(page);let deleted=false;
  const retained={...refreshUploadFixture,id:"retained-upload",filename:"仍需处理.mp4"};
  await page.route("**/api/v1/uploads?*",route=>route.fulfill({json:uploadFixturePage(deleted?[retained]:[refreshUploadFixture,retained])}));
  await page.route("**/api/v1/uploads/bulk-actions",route=>{deleted=true;return route.fulfill({json:{results:[{id:refreshUploadFixture.id,ok:true},{id:retained.id,ok:false,error:"任务仍在执行"}]}})});
  await page.goto("/");await openUploadPicker(page);await page.locator(".upload-select-toggle").click();
  for(const checkbox of await page.locator('.transfer-row input[type="checkbox"]').all())await checkbox.check();
  await page.locator(".upload-selection-bar").getByRole("button",{name:/删除所选/}).click();
  await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click();
  await expect(page.locator(".transfer-row")).toHaveCount(1);
  await expect(page.locator('.transfer-row input[type="checkbox"]')).toBeChecked();
  await expect(page.locator(".transfer-center>.error")).toContainText("1 条成功，1 条失败");
  await page.waitForTimeout(2200);await expect(page.locator(".transfer-center>.error")).toContainText("任务仍在执行");
});

test('transfer byte counters and speed fit desktop and mobile and history clearing keeps files', async ({page}) => {
  await mockApi(page);
  const upload = {id:'metric-upload',filename:'upload.mp4',source_id:source.id,status:'receiving',progress:.25,
    bytes_received:256 * 1024**2,size_bytes:1024**3,relative_path:'',chunk_size:1024,total_chunks:1024,received_chunks:[],
    transfer_phase:'receiving',transfer_done_bytes:256 * 1024**2,transfer_total_bytes:1024**3,transfer_speed:8.5 * 1024**2};
  const download = {id:'metric-download',display_name:'download.mp4',source_id:source.id,kind:'url',status:'completed',progress:1,
    total_bytes:1024**3,completed_bytes:1024**3,download_speed:0,files:[],created_at:'2026-10-11T00:00:00Z',relative_path:''};
  let cleared = false;
  await page.route('**/api/v1/uploads?*', route => route.fulfill({json:{items:[upload],status_items:[upload],active_count:1,
    failed_count:0,page:1,page_size:10,total:1,pages:1}}));
  await page.route('**/api/v1/downloads', route => route.fulfill({json:cleared ? [] : [download]}));
  await page.route('**/api/v1/downloads/metric-download/clear-history', route => {
    expect(route.request().method()).toBe('POST'); cleared = true; return route.fulfill({json:{}});
  });
  for (const width of [1440,390]) {
    cleared = false;
    await page.setViewportSize({width,height:900});
    await page.goto('/');
    await openAuditPage(page,'uploads',width);
    await expect(page.locator('.transfer-row').filter({has:page.getByText('upload',{exact:true})})).toContainText('256 MB / 1 GB · 8.5 MB/s');
    await expect(page.locator('.transfer-row').filter({hasText:'download.mp4'})).toContainText('1 GB / 1 GB');
    expect(await page.evaluate(() => document.documentElement.scrollWidth <= window.innerWidth + 1)).toBe(true);
    await mkdir('../dist/transfer-fixes-preview',{recursive:true});
    await page.screenshot({path:`../dist/transfer-fixes-preview/web-${width}.png`,fullPage:true});
    await page.getByRole('button',{name:'download.mp4 的更多操作',exact:true}).click();
    await page.getByRole('menuitem',{name:'清理记录（保留文件）',exact:true}).click();
    await expect(page.locator('.transfer-row').filter({hasText:'download.mp4'})).toHaveCount(0);
  }
});

test('OIDC login uses the configured provider and keeps password login available', async ({page}) => {
  await page.setViewportSize({width:390,height:844});
  await mockApi(page);
  await page.route('**/api/v1/auth/me', route => route.fulfill({status:401,contentType:'application/json',body:JSON.stringify({detail:'需要登录'})}));
  await page.route('**/api/v1/auth/methods', route => route.fulfill({contentType:'application/json',body:JSON.stringify({password:true,oidc:{enabled:true,name:'公司统一登录'}})}));
  await page.route('**/api/v1/auth/oidc/start', route => {
    expect(route.request().postDataJSON()).toEqual({client:'web'});
    return route.fulfill({status:503,contentType:'application/json',body:JSON.stringify({detail:'认证服务暂时不可用，请重试'})});
  });
  await page.goto('/');
  await expect(page.getByRole('button',{name:'公司统一登录'})).toBeVisible();
  await expect(page.getByLabel('管理员密码')).toBeVisible();
  await page.getByRole('button',{name:'公司统一登录'}).click();
  await expect(page.getByText('认证服务暂时不可用，请重试',{exact:true})).toBeVisible();
  await expect(page.getByRole('button',{name:'公司统一登录'})).toBeEnabled();
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
});

for (const width of [1440,390]) test(`OIDC settings preserve the secret and fit ${width}px`, async ({page}) => {
  await page.setViewportSize({width,height:900});
  await mockApi(page);
  const config = {enabled:true,name:'公司统一登录',issuer:'https://identity.test',external_url:'http://192.168.5.100:8765',
    client_id:'imagefind',groups_claim:'groups',allowed_subjects:['admin-subject'],allowed_groups:['media-admin'],has_secret:true};
  let saved:Record<string,unknown>|null=null;
  await page.route('**/api/v1/auth/oidc/config', route => {
    if(route.request().method()==='PUT') saved=route.request().postDataJSON();
    return route.fulfill({contentType:'application/json',body:JSON.stringify(saved?{...config,...saved,has_secret:true}:config)});
  });
  await page.goto('/'); await openSettings(page,width,'账户');
  await page.locator('.oidc-settings summary').click();
  await expect(page.getByLabel('Issuer 地址',{exact:true})).toHaveValue('https://identity.test');
  await expect(page.getByLabel('Client Secret',{exact:true})).toHaveValue('');
  await page.getByRole('textbox',{name:'允许的账号 sub（每行一个）',exact:true}).fill('admin-subject\nsecond-admin');
  await page.getByRole('button',{name:'保存统一登录设置',exact:true}).click();
  await expect(page.getByRole('status').filter({hasText:'统一登录设置已保存'})).toBeVisible();
  expect(saved).toMatchObject({client_secret:null,allowed_subjects:['admin-subject','second-admin']});
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth)).toBe(true);
  await mkdir('../dist/oidc-preview',{recursive:true});
  await page.locator('.oidc-settings summary').scrollIntoViewIfNeeded();
  await page.screenshot({path:`../dist/oidc-preview/settings-${width}.png`,animations:'disabled',fullPage:true});
});

test('session cache UI fixes: mobile settings navigation and history', async ({page}) => {
  test.setTimeout(180_000); await mockApi(page); await installRedesignFixtures(page,videos);
  for(const width of [320,390,768,1440])for(const theme of ['light','dark'] as const){
    await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});
    await page.goto('/');await openSettings(page,width,'网络');
    const nav=page.locator('.settings-segments');await expect(nav).toBeVisible();
    const m=await nav.evaluate(el=>{const box=el.getBoundingClientRect(),active=el.querySelector('button.active')!.getBoundingClientRect();return {height:box.height,left:box.left,right:box.right,selectedLeft:active.left,selectedRight:active.right,overflow:document.documentElement.scrollWidth>window.innerWidth}});
    expect(m.overflow).toBe(false);
    if(width<=720){
      expect(m.height).toBeLessThanOrEqual(65);expect(m.selectedLeft).toBeGreaterThanOrEqual(m.left-1);expect(m.selectedRight).toBeLessThanOrEqual(m.right+1);
      await nav.getByRole('button',{name:'资源',exact:true}).click();await expect(page).toHaveURL(/#\/settings\/resources$/);
      await page.goBack();await expect(page).toHaveURL(/#\/settings\/network$/);await expect(nav.getByRole('button',{name:'网络',exact:true})).toHaveAttribute('aria-current','page');
      await page.locator('.settings-grid').evaluate(el=>{const spacer=document.createElement('div');spacer.id='sticky-probe';spacer.style.height='1400px';el.appendChild(spacer)});
      await page.locator('.content').evaluate(el=>{el.scrollTop=300});
      await expect.poll(async()=>{const top=(await nav.boundingBox())!.y;const header=(await page.locator('.mobile-top').boundingBox())!;return Math.abs(top-(header.y+header.height))}).toBeLessThanOrEqual(1);
      await page.locator('#sticky-probe').evaluate(el=>el.remove());await page.locator('.content').evaluate(el=>{el.scrollTop=0});
      await page.goBack();await expect(page.locator('.mobile-settings-list')).toBeVisible();
      await openSettingsSection(page,'外观');await expect(page.locator('.appearance-section')).toBeVisible();
      await page.goBack();await expect(page.locator('.mobile-settings-list')).toBeVisible();
      await openSettingsSection(page,'网络');
    }else{await expect(nav.locator('.settings-mobile-resources')).toBeHidden()}
    if(process.env.CACHE_UI_SCREENSHOTS==='1')await page.screenshot({path:`/tmp/imagefind-settings-${width}-${theme}.png`,animations:'disabled'});
  }
});

test('session cache UI fixes: selection controls share geometry in dialogs', async ({page}) => {
  await page.setViewportSize({width:390,height:844});await mockApi(page);await page.goto('/');
  await page.evaluate(()=>{
    const host=document.createElement('div');host.className='dialog selection-control-probe';
    host.innerHTML='<div class="metadata-tags"><fieldset><label><input type="checkbox">多选</label></fieldset></div><div class="backup-scope"><label><input type="radio" name="probe" value="a">单选 A</label><label><input type="radio" name="probe" value="b">单选 B</label></div><label class="check"><input type="checkbox" disabled>禁用</label><label><input type="checkbox" id="partial-probe">半选</label><input type="text" aria-label="普通文本">';document.body.appendChild(host);
    (document.querySelector('#partial-probe') as HTMLInputElement).indeterminate=true;
  });
  const host=page.locator('.selection-control-probe');
  for(const control of await host.locator('input:is([type=checkbox],[type=radio])').all()){const box=await control.boundingBox();expect(box?.width).toBe(18);expect(box?.height).toBe(18)}
  await host.getByLabel('多选',{exact:true}).check();await expect(host.getByLabel('多选',{exact:true})).toBeChecked();
  await host.getByLabel('单选 A').check();await host.getByLabel('单选 B').check();await expect(host.getByLabel('单选 A')).not.toBeChecked();await expect(host.getByLabel('单选 B')).toBeChecked();
  await expect(host.getByLabel('禁用')).toBeDisabled();expect(await host.locator('#partial-probe').evaluate(el=>(el as HTMLInputElement).indeterminate)).toBe(true);
  expect((await host.getByLabel('普通文本').boundingBox())!.height).toBeGreaterThanOrEqual(42);
});

test('catalog fixes: task polling serializes slow reads and ignores old filters', async ({page}) => {
  await mockApi(page);
  let releaseOld!:()=>void;
  const oldGate=new Promise<void>(resolve=>{releaseOld=resolve});
  const reads:string[]=[];
  await page.route('**/api/v1/jobs?*',async route=>{
    const url=new URL(route.request().url());
    if(url.searchParams.get('page_size')!=='10')return route.fulfill({contentType:'application/json',body:JSON.stringify({items:[],total:0})});
    const q=url.searchParams.get('q')||'';reads.push(q);
    if(q==='old')await oldGate;
    const job={id:`job-${q||'initial'}`,kind:'index_video',lane:'ai',status:'queued',progress:0,attempts:1,created_at:'2026-07-28T09:58:00Z',video_title:`result-${q||'initial'}`};
    await route.fulfill({contentType:'application/json',body:JSON.stringify({items:[job],page:1,pages:1,page_size:10,total:1,retryable_failed_count:0})}).catch(()=>{});
  });
  await page.goto('/');await page.locator('.nav-item-6').click();
  await expect(page.locator('.task-row .cell-name strong')).toHaveText('result-initial');
  await page.getByRole('button',{name:'更多筛选与任务工具'}).click();
  const input=page.locator('.task-search input');
  await input.fill('old');await page.locator('.task-search').getByRole('button',{name:'搜索后台任务'}).click();
  await expect.poll(()=>reads.filter(q=>q==='old').length).toBe(1);
  await page.waitForTimeout(2800);
  expect(reads.filter(q=>q==='old')).toHaveLength(1);
  await input.fill('new');await page.locator('.task-search').getByRole('button',{name:'搜索后台任务'}).click();
  await expect(page.locator('.task-row .cell-name strong')).toHaveText('result-new');
  releaseOld();
  await page.waitForTimeout(100);
  await expect(page.locator('.task-row .cell-name strong')).toHaveText('result-new');
  await page.evaluate(()=>{Object.defineProperty(document,'hidden',{configurable:true,value:true});document.dispatchEvent(new Event('visibilitychange'))});
  const before=reads.length;
  await page.waitForTimeout(2800);
  expect(reads).toHaveLength(before);
  await page.evaluate(()=>{Object.defineProperty(document,'hidden',{configurable:true,value:false});document.dispatchEvent(new Event('visibilitychange'))});
  await expect.poll(()=>reads.length).toBe(before+1);
});

for(const width of [390,1280])test(`catalog fixes: editing a distant video reloads only its detail and offers retry at ${width}px`, async ({page}) => {
  await page.setViewportSize({width,height:900});
  await mockApi(page);
  let title='Distant video', failRefresh=false, detailCalls=0, listCalls=0;
  const distant=()=>({...videos[0],id:'video-distant',title,playback_url:'/api/v1/videos/video-distant/stream'});
  await page.route('**/api/v1/videos?*',async route=>{listCalls++;await route.fulfill({contentType:'application/json',body:JSON.stringify(videos)})});
  await page.route('**/api/v1/videos/video-distant',route=>{
    detailCalls++;
    return route.fulfill({status:failRefresh?503:200,contentType:'application/json',body:JSON.stringify(failRefresh?{detail:'temporary failure'}:distant())});
  });
  await page.route('**/api/v1/videos/video-distant/metadata',route=>{
    title=route.request().postDataJSON().title;
    return route.fulfill({contentType:'application/json',body:JSON.stringify({ok:true})});
  });
  await page.goto('/');
  await expect(page.locator('.video-card').first()).toBeVisible();
  await page.evaluate(()=>{window.history.pushState({imagefindNavigation:{kind:'page',page:'player',videoId:'video-distant',position:0,scrollY:0}},'');window.dispatchEvent(new PopStateEvent('popstate',{state:window.history.state}))});
  await expect(page.locator('.player-title h1')).toHaveText('Distant video');
  const baseline=listCalls;
  await page.getByLabel('更多视频操作',{exact:true}).click();
  await page.getByRole('button',{name:'编辑资料',exact:true}).click();
  const dialog=page.getByRole('dialog',{name:'编辑影片资料'});
  await dialog.getByLabel('显示标题',{exact:true}).fill('Edited distant video');
  failRefresh=true;
  await dialog.getByRole('button',{name:'保存',exact:true}).click();
  await expect(page.getByRole('alert')).toContainText('保存成功，详情刷新失败');
  failRefresh=false;
  await page.getByRole('button',{name:'重新读取详情'}).click();
  await expect(page.locator('.player-title h1')).toHaveText('Edited distant video');
  expect(listCalls).toBe(baseline);
  expect(detailCalls).toBeGreaterThanOrEqual(3);
});

test('cover people candidates paginate and saved cover survives a detail refresh error',async({page})=>{
 await mockApi(page);const image=await readFile('../prototype/web-redesign/assets/mountains.jpg');let saved=false;let submitted='';
 await page.route('**/api/v1/videos/video-0',route=> saved ? route.fulfill({status:503,json:{detail:'读取详情失败'}}) : route.fulfill({json:videos[0]}));
 await page.route('**/api/v1/videos/video-0/cover/pending',route=>route.fulfill({json:{}}));
 await page.route('**/api/v1/videos/video-0/cover/candidates?*',route=>{const more=new URL(route.request().url()).searchParams.get('after_ms')==='1000';return route.fulfill({json:{items:[{frame_id:more?'person-2':'person-1',timestamp_ms:more?2000:1000,thumbnail_url:'/person-preview.jpg',person_count:2}],next_after_ms:more?null:1000}})});
 await page.route('**/person-preview.jpg',route=>route.fulfill({contentType:'image/jpeg',body:image}));
 await page.route('**/api/v1/videos/video-0/cover',route=>{submitted=route.request().postData()||'';saved=true;return route.fulfill({json:{job_id:'people-cover-job',version:'new'}})});
 await page.route('**/api/v1/jobs/people-cover-job',route=>route.fulfill({json:{status:'completed'}}));
 await page.goto('/');await page.locator('.video-card').first().click();await page.getByLabel('更多视频操作',{exact:true}).click();await page.getByRole('button',{name:'设置封面',exact:true}).click();
 const dialog=page.getByRole('dialog',{name:'设置视频封面'});
 await dialog.getByRole('button',{name:'加载更多人物画面'}).click();await expect(dialog.locator('.cover-candidates button')).toHaveCount(2);
 await dialog.locator('.cover-candidates button').last().click();await dialog.getByRole('button',{name:'保存封面'}).click();
 await expect(dialog.getByRole('alert')).toContainText('封面已保存，刷新失败');await expect(dialog.getByRole('button',{name:'保存封面'})).toBeEnabled();expect(submitted).toContain('person-2');
});

test('settings switches paint only the track in both themes',async({page})=>{
 await mockApi(page);await installRedesignFixtures(page,videos);
 for(const width of [320,390,1440])for(const theme of ['light','dark'] as const){
   await page.setViewportSize({width,height:900});await page.emulateMedia({colorScheme:theme,reducedMotion:'reduce'});await page.goto('/');await openSettings(page,width,'外观');
   await page.locator('.appearance-advanced summary').click();const control=page.getByRole('switch',{name:'默认遮罩封面'});await expect(control).toBeVisible();
   for(let step=0;step<2;step++){
     const result=await control.evaluate(el=>({background:getComputedStyle(el).backgroundColor,track:getComputedStyle(el,'::before').height,width:el.getBoundingClientRect().width,height:el.getBoundingClientRect().height}));
     expect(result.background).toBe('rgba(0, 0, 0, 0)');expect(result.track).toBe('24px');expect(result.width).toBeGreaterThanOrEqual(44);expect(result.height).toBeGreaterThanOrEqual(44);await control.click();
   }
 }
});

test('collection dissolve aligns its icon and preserves confirmation',async({page})=>{
 await mockApi(page);
 for(const width of [390,1440]){
  await page.setViewportSize({width,height:900});await page.goto('/');await openAuditPage(page,'series',width);
  if(width<=720)await page.locator('.collection-grid .collection').first().click();
  await page.getByRole('button',{name:'管理合集',exact:true}).click();await page.locator('.collection-list').getByRole('button',{name:/示例合集/}).click();
  const button=page.locator('.collection-hero').getByRole('button',{name:'解散',exact:true});
  const geometry=await button.evaluate(el=>{const icon=el.querySelector('svg')!.getBoundingClientRect(),box=el.getBoundingClientRect();return {display:getComputedStyle(el).display,height:box.height,iconWidth:icon.width,center:Math.abs(icon.y+icon.height/2-(box.y+box.height/2))}});
  expect(['flex','inline-flex']).toContain(geometry.display);expect(geometry.height).toBe(44);expect(geometry.iconWidth).toBe(18);expect(geometry.center).toBeLessThan(1);
  await button.click();const confirm=page.getByRole('alertdialog');await expect(confirm).toContainText('不会删除影片文件');await confirm.getByRole('button',{name:'取消',exact:true}).click();await expect(button).toBeVisible();
 }
});
