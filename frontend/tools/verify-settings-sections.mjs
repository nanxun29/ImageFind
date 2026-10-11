import { chromium } from "playwright";
const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message));
await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status:200, contentType:"application/json", body: JSON.stringify(b) });
  if (path === "/status") return json({ configured:true, access_mode:"direct" });
  if (path === "/auth/me") return json({ csrf:"t" });
  if (path === "/home") return json({ video_count:0, recent:{id:"r",title:"x",total:0,items:[]}, collections:{total:0,items:[]}, categories:[], people:[], unorganized:null });
  if (path === "/profile") return json({ nickname:"管理员", avatar:{text:"管",color:"#3974dc"}, role:"administrator", counts:{} });
  if (path === "/preferences") return json({ autoplay:true, mask_covers:false, theme:"light", home_video_columns:2, upload_paths:{} });
  if (path === "/storage/usage") return json({ disk:{ total_bytes:4e12, used_bytes:1.68e12, available_bytes:2.3e12 }, app_bytes:2e10, categories:{ media:{available:true,bytes:1e10} } });
  if (path === "/models") return json({ component_health:{}, component_sizes:{}, component_versions:{}, runtime_dependencies:{}, runtime_environment:{state:"ready",size_bytes:1,components:[]}, sources:{}, installations:{}, pip:{}, proxy:{} });
  if (path === "/backups/status") return json({ empty:true, can_restore:true, blockers:{}, business_counts:{}, supported_format_versions:[1], max_upload_bytes:1, max_extract_bytes:1 });
  if (path === "/backups" || path === "/tokens") return json([]);
  if (path === "/jobs") return json({ items:[], page:1, page_size:1, total:0, pages:1, retryable_failed_count:0 });
  if (path === "/uploads") return json({ items:[], status_items:[], active_count:0, failed_count:0, page:1, page_size:10, total:0, pages:1 });
  if (path === "/sources") return json([]);
  if (path === "/system/resources") return json({ profile:"balanced", manual_pause:false, running_jobs:0, paused_jobs:0, cpu_percent:5, memory_total_bytes:8e9, memory_available_bytes:5e9, disk_available_bytes:2e12, policy:{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5} });
  if (path === "/webdav/config") return json({ enabled:false, source_id:null, relative_path:"", url:"", username:"imagefind", direct_access:true, direct_port:8765, gateway_supported:false });
  return json([]);
});
await page.goto("http://127.0.0.1:4173/", { waitUntil:"domcontentloaded" });
await page.waitForTimeout(1600);
await page.locator(".sidebar nav button").filter({ hasText: "设置" }).first().click({ force:true });
await page.waitForTimeout(2000);
const probe = async label => await page.evaluate(() => {
  const norm = v => (v||"").replace(/\s+/g," ").trim();
  return {
    segments: [...document.querySelectorAll(".settings-segments button")].map(b=>norm(b.textContent)),
    visibleSections: [...document.querySelectorAll(".settings-section")].filter(s=>getComputedStyle(s).display!=="none"&&s.getBoundingClientRect().height>0).map(s=>norm(s.querySelector("h2")?.textContent)),
    head: { title: norm(document.querySelector(".content .page-heading h1")?.textContent), subtitle: norm([...document.querySelectorAll(".content .page-heading p")].filter(p=>!p.classList.contains("eyebrow"))[0]?.textContent) },
  };
});
console.log("默认分区:", JSON.stringify(await probe(), null, 1));
for (const label of ["AI 识别","网络"]) {
  await page.locator(".settings-segments button").filter({ hasText: label }).first().click({ force:true });
  await page.waitForTimeout(1400);
  console.log(`${label} 分区:`, JSON.stringify(await probe(), null, 1));
}
await browser.close();
