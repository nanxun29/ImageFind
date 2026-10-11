/*
 * 手机端设置：点开「外观」分区后，打印可见分区、开关与分区导航，定位「自动播放下一部」为何找不到。
 * 用法：node tools/probe-mobile-settings.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 180)));

await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
  if (p === "/status") return json({ configured: true, access_mode: "direct" });
  if (p === "/auth/me") return json({ csrf: "t" });
  if (p === "/home") return json({ video_count: 0, recent: { id: "r", title: "x", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null });
  if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
  if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 4, upload_paths: {} });
  if (p === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
  if (p === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
  if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
  if (p === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: {} });
  if (p === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
  if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
  return json([]);
});

await page.goto(base, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1600);
await page.getByRole("button", { name: "打开我的菜单" }).click();
await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "设置", exact: true }).click();
await page.waitForTimeout(1600);

console.log("=== 分类列表 ===");
console.log(await page.evaluate(() => [...document.querySelectorAll(".mobile-settings-list > button")].map(b => (b.textContent || "").replace(/\s+/g, " ").trim()).join(" | ")));

await page.locator(".mobile-settings-list > button", { hasText: "外观" }).first().click();
await page.waitForTimeout(1600);

console.log("\n=== 点开「外观」后 ===");
console.log(await page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const visible = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
  return JSON.stringify({
    hash: location.hash,
    pageClass: document.querySelector(".content > .page")?.className ?? null,
    settingsSectionsTotal: document.querySelectorAll(".settings-section").length,
    settingsSectionsVisible: [...document.querySelectorAll(".settings-section")].filter(visible).map(s => norm(s.querySelector("h2")?.textContent)),
    switches: [...document.querySelectorAll('[role="switch"]')].map(s => ({ label: s.getAttribute("aria-label"), visible: visible(s) })),
    themeOptions: document.querySelectorAll(".theme-option").length,
    segmentNav: [...document.querySelectorAll(".settings-segments button")].map(b => ({ text: norm(b.textContent), visible: visible(b) })),
    contentText: norm(document.querySelector(".content")?.textContent).slice(0, 200),
  }, null, 1);
}));

await browser.close();
