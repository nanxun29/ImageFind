import { chromium } from "playwright";
const browser = await chromium.launch();
const video = i => ({ id:`v${i}`, source_id:"s1", display_name:`示例-${i}.mp4`, title:`示例影片 ${i}`, source_key:`k${i}`, source_name:"私有影片", source_kind:"local", source_driver:"local", size_bytes:2e9, duration_ms:2_532_000, width:3840, height:2160, status:"indexed", available:true, actors:[], tags:[], tag_items:[], liked:false, favorited:false, progress_ms:600000, completed:false, playback_url:"/x", download_url:"/y", thumbnail_url:null });
const mock = async page => page.route("**/api/v1/**", async route => {
  const u = new URL(route.request().url());
  const p = u.pathname.slice(u.pathname.indexOf("/api/v1") + "/api/v1".length);
  const j = b => route.fulfill({ status:200, contentType:"application/json", body: JSON.stringify(b) });
  if (p === "/status") return j({ configured:true, access_mode:"direct" });
  if (p === "/auth/me") return j({ csrf:"t" });
  if (p === "/sources") return j([{ id:"s1", kind:"local", name:"私有影片", status:"idle", enabled:true, config:{ path:"/m", writable:true } }]);
  if (p === "/videos") return j([video(1),video(2),video(3)]);
  if (p === "/home") return j({ video_count:3, recent:{id:"recent",title:"最近新增",total:3,items:[video(1),video(2),video(3)]}, collections:{total:1,items:[{id:"c1",name:"示例合集",description:"按顺序观看",video_count:3,duration_ms:4e7,thumbnail_url:null}]}, categories:[], people:[], unorganized:null });
  if (p === "/collections") return j([{ id:"c1", name:"示例合集", description:"按顺序观看", video_count:3, duration_ms:4e7, thumbnail_url:null }]);
  if (p === "/tag-groups" || p === "/actors" || p === "/people" || p === "/tag-suggestions" || p === "/downloads") return j([]);
  if (p === "/storage/usage") return j({ disk:{ total_bytes:4e12, used_bytes:1.68e12, available_bytes:2.3e12 }, app_bytes:2e10, categories:{} });
  if (p === "/profile") return j({ nickname:"管理员", avatar:{text:"管",color:"#3974dc"}, role:"administrator", counts:{} });
  if (p === "/preferences") return j({ autoplay:true, mask_covers:false, theme:"light", home_video_columns:2, upload_paths:{} });
  if (p === "/models") return j({ component_health:{}, component_sizes:{}, component_versions:{}, runtime_dependencies:{}, runtime_environment:{state:"ready",size_bytes:1,components:[]}, sources:{}, installations:{}, pip:{}, proxy:{} });
  if (p === "/backups/status") return j({ empty:true, can_restore:true, blockers:{}, business_counts:{}, supported_format_versions:[1], max_upload_bytes:1, max_extract_bytes:1 });
  if (p === "/backups" || p === "/tokens") return j([]);
  if (p === "/jobs") return j({ items:[], page:1, page_size:20, total:0, pages:1, retryable_failed_count:0, terminal_count:0 });
  if (p === "/uploads") return j({ items:[], status_items:[], active_count:0, failed_count:0, page:1, page_size:20, total:0, pages:1 });
  if (p === "/downloads/runtime") return j({ available:true, running:false });
  if (p === "/activity") return j({ items:[], unread:0 });
  if (p === "/system/resources") return j({ profile:"balanced", manual_pause:false, running_jobs:0, paused_jobs:0, cpu_percent:5, memory_total_bytes:8e9, memory_available_bytes:5e9, disk_available_bytes:2e12, policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5} });
  if (p === "/webdav/config") return j({ enabled:false, source_id:null, relative_path:"", url:"", username:"imagefind", direct_access:true, direct_port:8765, gateway_supported:false });
  if (p === "/events") return route.fulfill({ status:200, contentType:"text/event-stream", body:"" });
  return j([]);
});
const out = "../docs/redesign/report";
// 桌面：首页 + 设置
for (const [name, nav] of [["home", null], ["settings", "设置"]]) {
  const ctx = await browser.newContext({ viewport:{ width:1440, height:900 }, locale:"zh-CN" });
  const page = await ctx.newPage(); await mock(page);
  await page.goto("http://127.0.0.1:4173/", { waitUntil:"domcontentloaded" }); await page.waitForTimeout(1800);
  if (nav) { await page.locator(".sidebar nav button").filter({ hasText: nav }).first().click({ force:true }); await page.waitForTimeout(1800); }
  await page.screenshot({ path: `${out}/redesign-${name}-1440.png` });
  await ctx.close();
}
// 手机：首页 + 设置分类列表 + 合集
for (const [name, entry] of [["home", null], ["settings", "设置"], ["collections", "合集"]]) {
  const ctx = await browser.newContext({ viewport:{ width:390, height:844 }, locale:"zh-CN" });
  const page = await ctx.newPage(); await mock(page);
  await page.goto("http://127.0.0.1:4173/", { waitUntil:"domcontentloaded" }); await page.waitForTimeout(1600);
  if (entry) {
    await page.getByRole("button", { name:"打开我的菜单" }).click();
    await page.getByRole("dialog", { name:"我的空间" }).getByRole("button", { name: new RegExp(entry) }).first().click();
    await page.waitForTimeout(1800);
  }
  await page.screenshot({ path: `${out}/redesign-${name}-390.png` });
  await ctx.close();
}
await browser.close();
console.log("截图完成");
