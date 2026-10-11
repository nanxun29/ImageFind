/*
 * 同时诊断 verify-flows.mjs 的两处失败：
 *   流程 3：点击 .mobile-upload-status / .mobile-upload-action 超时
 *   流程 5：点开设置「外观」后 .settings-section 全不可见
 *
 * 用法：node tools/probe-flow-blockers.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 180)));

const state = { uploads: [], autoplay: true };
await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
  if (p === "/status") return json({ configured: true, access_mode: "direct" });
  if (p === "/auth/me") return json({ csrf: "t" });
  if (p === "/sources") return json([{ id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/vol1", writable: true } }]);
  if (p === "/videos") return json([]);
  if (p === "/home") return json({ video_count: 0, recent: { id: "r", title: "x", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null });
  if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
  if (p === "/preferences") return json({ autoplay: state.autoplay, mask_covers: false, theme: "light", home_video_columns: 4, upload_paths: {} });
  if (p === "/uploads") return json({ items: state.uploads, status_items: state.uploads, active_count: 0, failed_count: 0, page: 1, page_size: 20, total: state.uploads.length, pages: 1 });
  if (p === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
  if (p === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
  if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
  if (p === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: {} });
  if (p === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
  if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
  return json([]);
});

// ---- 流程 3 的现场：在资料库（有来源）页点顶栏上传入口 ----
await page.goto(base, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1600);
await page.getByRole("button", { name: "打开我的菜单" }).click();
await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "资料库", exact: true }).click();
await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
await page.waitForTimeout(1600);

console.log("=== 流程 3：资料库页的顶栏上传入口 ===");
console.log(await page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const info = el => {
    if (!el) return null;
    const b = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    return { cls: String(el.className).slice(0, 46), text: norm(el.textContent).slice(0, 20), w: Math.round(b.width), h: Math.round(b.height), display: cs.display, visibility: cs.visibility, pointerEvents: cs.pointerEvents };
  };
  const top = document.querySelector(".mobile-app .mobile-top");
  return JSON.stringify({
    page: document.querySelector(".content > .page")?.className ?? null,
    uploadStatus: info(document.querySelector(".mobile-app .mobile-upload-status")),
    uploadAction: info(document.querySelector(".mobile-app .mobile-upload-action")),
    topHTML: top ? top.outerHTML.replace(/\s+/g, " ").slice(0, 420) : null,
  }, null, 1);
}));

// ---- 流程 5 的现场：设置 → 外观 ----
await page.goto(base, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1600);
await page.getByRole("button", { name: "打开我的菜单" }).click();
await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "设置", exact: true }).click();
await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
await page.waitForTimeout(1600);
await page.locator(".mobile-settings-list > button", { hasText: "外观" }).first().click();
await page.waitForTimeout(1600);

console.log("\n=== 流程 5：点开「外观」后 ===");
console.log(await page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const visible = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
  return JSON.stringify({
    hash: location.hash,
    sheetStillMounted: Boolean(document.querySelector(".mobile-sheet, .ui-sheet")),
    sectionsTotal: document.querySelectorAll(".settings-section").length,
    sectionsVisible: [...document.querySelectorAll(".settings-section")].filter(visible).map(s => norm(s.querySelector("h2")?.textContent)),
    sectionsHidden: [...document.querySelectorAll(".settings-section")].filter(s => !visible(s)).map(s => ({ h2: norm(s.querySelector("h2")?.textContent), display: getComputedStyle(s).display })),
    autoplaySwitchVisible: (() => { const s = [...document.querySelectorAll('[role="switch"]')].find(x => x.getAttribute("aria-label") === "自动播放下一部"); return s ? visible(s) : null })(),
    pageClass: document.querySelector(".content > .page")?.className ?? null,
    indexPageStillThere: Boolean(document.querySelector(".settings-index-page")),
    settingsListButtons: document.querySelectorAll(".mobile-settings-list > button").length,
    gridSections: document.querySelectorAll(".settings-grid > .settings-section").length,
    sectionParents: [...document.querySelectorAll(".settings-section")].slice(0,3).map(s => String(s.parentElement?.className).slice(0,40)),
  }, null, 1);
}));

await browser.close();
