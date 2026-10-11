import { chromium } from "playwright";
const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message));
const video = (id,title,progress) => ({ id, source_id:"s1", display_name:title+".mp4", title, source_key:"k"+id, source_name:"私有影片", source_kind:"local", source_driver:"local", size_bytes:2e9, duration_ms:2_532_000, width:3840, height:2160, status:"indexed", available:true, actors:[], tags:[], tag_items:[], liked:false, favorited:false, progress_ms:progress, completed:false, playback_url:"/x", download_url:"/y" });
await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status:200, contentType:"application/json", body: JSON.stringify(b) });
  if (path === "/status") return json({ configured:true, access_mode:"direct" });
  if (path === "/auth/me") return json({ csrf:"t" });
  if (path === "/videos") return json([video("v1","山野之间",754000), video("v2","在森林里，慢下来",486000), video("v3","海边的日落时分",362000)]);
  if (path === "/home") return json({ video_count:414, recent:{ id:"recent", title:"最近新增", total:414, items:[video("v1","57384",0),video("v2","57383",0),video("v3","44752",0),video("v4","44754",0)] }, collections:{ total:17, items:[{id:"c1",name:"示例合集",description:"按顺序观看",video_count:3,duration_ms:43200000,thumbnail_url:null}] }, categories:[], people:[], unorganized:null });
  if (path === "/storage/usage") return json({ disk:{ total_bytes:4e12, used_bytes:1.68e12, available_bytes:2.3e12 }, app_bytes:2e10, categories:{} });
  if (path === "/profile") return json({ nickname:"管理员", avatar:{ text:"管", color:"#3974dc" }, role:"administrator", counts:{} });
  if (path === "/preferences") return json({ autoplay:true, mask_covers:false, theme:"light", home_video_columns:4, upload_paths:{} });
  if (path === "/jobs") return json({ items:[], page:1, page_size:1, total:0, pages:1, retryable_failed_count:0 });
  if (path === "/uploads") return json({ items:[], status_items:[], active_count:0, failed_count:0, page:1, page_size:10, total:0, pages:1 });
  if (path === "/sources") return json([{ id:"s1", kind:"local", name:"私有影片", status:"idle", enabled:true, config:{ path:"/m", writable:true } }]);
  return json([]);
});
await page.goto("http://127.0.0.1:4173/", { waitUntil:"domcontentloaded" });
await page.waitForTimeout(2200);
console.log(JSON.stringify(await page.evaluate(() => ({
  continueSection: Boolean(document.querySelector(".desktop-continue")),
  continueCards: document.querySelectorAll(".desktop-continue .continue-card").length,
  continueHeading: document.querySelector(".desktop-continue h2")?.textContent?.replace(/\s+/g," ").trim(),
  storageText: document.querySelector(".sidebar-bottom .storage > span")?.textContent?.trim(),
  order: [...document.querySelectorAll(".home-page h2")].map(n => n.textContent.replace(/\s+/g," ").trim().slice(0,26)),
  overflowX: document.documentElement.scrollWidth > innerWidth + 1,
})), null, 2));
await page.screenshot({ path: "../docs/redesign/report/redesign-home-1440.png" });
await browser.close();
