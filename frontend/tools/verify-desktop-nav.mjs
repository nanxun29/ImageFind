/*
 * 桌面端导航与交互验收。
 *
 * 为什么必须按选择器定位：桌面 DOM 曾经有 0×0 的移动专用按钮（.mobile-profile-button /
 * .mobile-more-button），按 accessible name 定位会命中隐藏的那个，报出假的「点击超时」。
 * 因此这里用 CSS 选择器，并对每个入口断言三件事：
 *   1) isVisible()
 *   2) boundingBox() 宽高 > 0
 *   3) 中心点 elementFromPoint 命中自身或后代
 * 三条同时成立才算「真的可点」。
 *
 * 另有两项专项断言：
 *   - 可访问名唯一：同一视口下所有可交互元素的名称不得重复（抓同名冲突）
 *   - 无 0×0 可聚焦元素：getBoundingClientRect 为 0 且可聚焦的元素（抓隐藏死按钮）
 *
 * 用法：
 *   node tools/verify-desktop-nav.mjs                   # 本地 dev
 *   LIVE=1 IMAGEFIND_LIVE_PASSWORD=... node tools/verify-desktop-nav.mjs
 */
import { chromium } from "playwright";

const liveMode = process.env.LIVE === "1";
const base = liveMode ? (process.env.LIVE_BASE || "http://192.168.5.100:8765") : (process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173");

/** 入口清单：选择器 + 期望落地页 h1（null = 不断言落地） */
const SIDEBAR = [
  { name: "侧栏·首页", sel: ".sidebar nav > .nav-item-1", h1: "每一帧，都值得珍藏。" },
  { name: "侧栏·搜索", sel: ".sidebar nav > .nav-item-2", h1: "找到你记得的那一刻" },
  { name: "侧栏·资料库", sel: ".sidebar nav > .nav-item-3", h1: "资料库" },
  { name: "侧栏·合集", sel: ".sidebar nav > .nav-item-4", h1: "我的合集" },
  { name: "侧栏·分类标签", sel: ".sidebar nav > .nav-item-7", h1: "分类与标签" },
  { name: "侧栏·人物", sel: ".sidebar nav > .nav-item-8", h1: "影像中的人" },
  { name: "侧栏·上传中心", sel: ".sidebar nav > .upload-status", h1: "上传中心" },
  { name: "侧栏·任务中心", sel: ".sidebar nav > .nav-item-6", h1: "任务中心" },
  { name: "侧栏·设置", sel: ".sidebar nav > .nav-item-9", h1: "设置" },
  // 个人中心页头的 h1 是**昵称**（原型 profilePage 用 state.user），不是「个人中心」。
  { name: "侧栏·账户卡", sel: ".sidebar .account.side-account", h1: "管理员" },
];

const TOPBAR = [
  { name: "顶栏·上传", sel: ".top-actions .top-upload .upload-status", h1: null },
  { name: "顶栏·外观与隐私", sel: ".appearance-trigger", h1: null },
  { name: "顶栏·通知与活动", sel: ".notification-button", h1: null },
  { name: "顶栏·账户菜单", sel: ".top-actions .avatar", h1: null },
];

const mock = async page => {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
    if (p === "/status") return json({ configured: true, access_mode: "direct" });
    if (p === "/auth/me") return json({ csrf: "t" });
    if (p === "/home") return json({ video_count: 0, recent: { id: "r", title: "x", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null });
    if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
    if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 4, upload_paths: {} });
    if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
    if (p === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 206, pages: 1, retryable_failed_count: 0, terminal_count: 206 });
    if (p === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
    if (p === "/downloads/runtime") return json({ available: true, running: false });
    if (p === "/activity") return json({ items: [], unread: 0 });
    if (p === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
    if (p === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
    if (p === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: {} });
    if (p === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
    if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
    return json([]);
  });
};

const browser = await chromium.launch();
const problems = [];
const rows = [];

for (const viewport of [
  { name: "1440", width: 1440, height: 900 },
  { name: "1024", width: 1024, height: 800 },
  { name: "768", width: 768, height: 900 },
]) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  if (liveMode) {
    const password = process.env.IMAGEFIND_LIVE_PASSWORD;
    if (!password) throw new Error("LIVE=1 需要 IMAGEFIND_LIVE_PASSWORD");
    const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
    if (!login.ok()) throw new Error(`线上登录失败 HTTP ${login.status()}`);
  }
  const page = await context.newPage();
  if (!liveMode) await mock(page);
  const pageErrors = [];
  page.on("pageerror", e => pageErrors.push(e.message.slice(0, 160)));

  // ---- 专项 1：无 0×0 可聚焦元素 ----
  await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(liveMode ? 2600 : 1800);
  const zeroSized = await page.evaluate(() =>
    [...document.querySelectorAll("button, a[href], input, select, textarea")]
      .filter(el => {
        const b = el.getBoundingClientRect();
        if (b.width > 0 || b.height > 0) return false;
        const cs = getComputedStyle(el);
        // display:none 的元素本来就不参与布局、也不可聚焦，不是缺陷。
        // 真正的问题是「尺寸为 0 但仍在 tab 序里」或「渲染了却零尺寸」。
        if (cs.display === "none") return false;
        if (el.hasAttribute("hidden") || el.closest("[hidden]")) return false;
        return true;
      })
      .map(el => ({ tag: el.tagName, cls: String(el.className).slice(0, 44), aria: el.getAttribute("aria-label"), display: getComputedStyle(el).display })),
  );
  if (zeroSized.length) {
    problems.push(`${viewport.name}px 存在 ${zeroSized.length} 个 0×0 可聚焦/隐藏元素：${JSON.stringify(zeroSized.slice(0, 6))}`);
  }

  // ---- 专项 2：可访问名唯一 ----
  const dupNames = await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    const seen = new Map();
    for (const el of document.querySelectorAll("button, a[href]")) {
      const b = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      if (cs.display === "none" || cs.visibility === "hidden" || b.width === 0) continue;
      const name = norm(el.getAttribute("aria-label")) || norm(el.textContent);
      if (!name) continue;
      seen.set(name, (seen.get(name) || 0) + 1);
    }
    return [...seen.entries()].filter(([, n]) => n > 1);
  });
  if (dupNames.length) problems.push(`${viewport.name}px 可访问名重复：${JSON.stringify(dupNames)}`);

  // ---- 逐入口 ----
  for (const entry of [...SIDEBAR, ...TOPBAR]) {
    pageErrors.length = 0;
    await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(liveMode ? 2400 : 1600);
    const record = { viewport: viewport.name, name: entry.name, clickable: false, why: "", h1: null, errors: [] };
    const locator = page.locator(entry.sel).first();
    try {
      if (!await locator.isVisible({ timeout: 5000 })) { record.why = "不可见"; rows.push(record); continue }
      const box = await locator.boundingBox();
      if (!box || box.width <= 0 || box.height <= 0) { record.why = `尺寸为 0 (${JSON.stringify(box)})`; rows.push(record); continue }
      const selfHit = await locator.evaluate(el => {
        const b = el.getBoundingClientRect();
        const hit = document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2);
        return Boolean(hit && (el === hit || el.contains(hit)));
      });
      if (!selfHit) { record.why = "中心点被其他元素遮挡"; rows.push(record); continue }
      record.clickable = true;
      await locator.click({ timeout: 6000 });
      await page.waitForTimeout(liveMode ? 2000 : 1400);
      record.h1 = await page.evaluate(() => (document.querySelector(".content h1")?.textContent || "").replace(/\s+/g, " ").trim().slice(0, 26));
      record.errors = [...new Set(pageErrors)];
      if (entry.h1 && record.h1 !== entry.h1) record.why = `落地不符：期望「${entry.h1}」实得「${record.h1}」`;
      if (record.errors.length) record.why = record.errors[0];
    } catch (e) {
      record.why = String(e).split("\n")[0].slice(0, 90);
    }
    if (!record.clickable || record.why) problems.push(`${viewport.name}px ${entry.name}: ${record.why || "异常"}`);
    rows.push(record);
  }
  await context.close();
}

await browser.close();

console.log("视口   入口                    可点  落地 h1                   说明");
console.log("-".repeat(94));
for (const r of rows) {
  console.log(`${r.viewport.padEnd(6)} ${r.name.padEnd(22)} ${(r.clickable ? "是" : "否").padEnd(5)} ${String(r.h1 ?? "-").padEnd(25)} ${r.why || "正常"}`);
}
console.log(`\n问题 ${problems.length} 项`);
for (const p of problems) console.log("  !! " + p);
process.exit(problems.length ? 1 : 0);
