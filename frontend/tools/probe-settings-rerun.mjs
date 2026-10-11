import { chromium } from "playwright";
const base = "http://127.0.0.1:4173";
const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport:{width:390,height:844}, locale:"zh-CN" });
const page = await ctx.newPage();
await page.route("**/api/v1/**", async r => {
  const u = new URL(r.request().url());
  const p = u.pathname.slice(u.pathname.indexOf("/api/v1") + "/api/v1".length);
  const j = b => r.fulfill({ status:200, contentType:"application/json", body: JSON.stringify(b) });
  if (p === "/status") return j({ configured:true, access_mode:"direct" });
  if (p === "/auth/me") return j({ csrf:"t" });
  if (p === "/home") return j({ video_count:0, recent:{id:"r",title:"x",total:0,items:[]}, collections:{total:0,items:[]}, categories:[], people:[], unorganized:null });
  if (p === "/profile") return j({ nickname:"管理员", avatar:{text:"管",color:"#3974dc"}, role:"administrator", counts:{} });
  if (p === "/preferences") return j({ autoplay:true, mask_covers:false, theme:"light", home_video_columns:4, upload_paths:{} });
  if (p === "/models") return j({ component_health:{}, component_sizes:{}, component_versions:{}, runtime_dependencies:{}, runtime_environment:{state:"ready",size_bytes:1,components:[]}, sources:{}, installations:{}, pip:{}, proxy:{} });
  if (p === "/backups/status") return j({ empty:true, can_restore:true, blockers:{}, business_counts:{}, supported_format_versions:[1], max_upload_bytes:1, max_extract_bytes:1 });
  if (p === "/storage/usage") return j({ disk:{total_bytes:4e12,used_bytes:1.68e12,available_bytes:2.3e12}, app_bytes:0, categories:{} });
  if (p === "/system/resources") return j({ profile:"balanced", manual_pause:false, running_jobs:0, paused_jobs:0, cpu_percent:5, memory_total_bytes:8e9, memory_available_bytes:5e9, disk_available_bytes:2e12, policy:{} });
  if (p === "/webdav/config") return j({ enabled:false, source_id:null, relative_path:"", url:"", username:"imagefind", direct_access:true, direct_port:8765, gateway_supported:false });
  if (p === "/events") return r.fulfill({ status:200, contentType:"text/event-stream", body:"" });
  return j([]);
});
const report = async label => {
  await page.getByRole("button", { name:"打开我的菜单" }).click();
  await page.getByRole("dialog", { name:"我的空间" }).getByRole("button", { name:"设置", exact:true }).click();
  await page.locator(".mobile-sheet").waitFor({ state:"detached", timeout:8000 }).catch(()=>{});
  await page.waitForTimeout(1400);
  const listCount = await page.locator(".mobile-settings-list > button").count();
  await page.locator(".mobile-settings-list > button", { hasText:"外观" }).first().click();
  await page.waitForTimeout(1400);
  const s = await page.evaluate(() => {
    const vis = el => { const b=el.getBoundingClientRect(); const cs=getComputedStyle(el); return b.width>0&&b.height>0&&cs.display!=="none" };
    return { hash: location.hash, listButtons: document.querySelectorAll(".mobile-settings-list > button").length,
      visibleSections: [...document.querySelectorAll(".settings-section")].filter(vis).map(x => (x.querySelector("h2")?.textContent||"").trim()),
      switchCount: document.querySelectorAll('[role="switch"]').length };
  });
  console.log(label, "分类列表按钮:", listCount, "|", JSON.stringify(s));
};
// 第一次：干净
await page.goto(base, { waitUntil:"domcontentloaded" }); await page.waitForTimeout(1600);
await report("干净首访   ");
// 第二次：同 URL goto（哈希已变为 #/settings/appearance）
await page.goto(base, { waitUntil:"domcontentloaded" }); await page.waitForTimeout(1200);
console.log("第二次 goto 后 hash:", await page.evaluate(() => location.hash));
await report("二次 goto  ");
await browser.close();
