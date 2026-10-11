/*
 * 在 1920×1080 桌面宽度下量外壳几何，与 docs/redesign 里记录的预期值对照。
 * 用法：node tools/measure-desktop-1920.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "s1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media", writable: true } };
const video = {
  id: "video-0", source_id: "s1", display_name: "57384", title: "57384",
  source_key: "k", source_name: "私有影片", source_kind: "local", source_driver: "local",
  size_bytes: 1e9, duration_ms: 90_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 0, completed: false,
  playback_url: "/api/v1/videos/video-0/stream", download_url: "/api/v1/videos/video-0/download",
};

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1920, height: 1080 }, colorScheme: "light", locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", error => console.log("PAGEERROR:", error.message));
page.on("console", message => { if (message.type() === "error") console.log("CONSOLE_ERROR:", message.text().slice(0, 240)); });

await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = body => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  if (path === "/status") return json({ configured: true, access_mode: "direct" });
  if (path === "/auth/me") return json({ csrf: "t" });
  if (path === "/sources") return json([source]);
  if (path === "/videos") return json([video]);
  if (path === "/home") return json({
    video_count: 414,
    recent: { id: "recent", title: "最近新增", total: 414, items: [video, { ...video, id: "v1", title: "57383" }, { ...video, id: "v2", title: "44752" }, { ...video, id: "v3", title: "44754" }] },
    collections: { total: 17, items: [{ id: "c1", name: "合集一", video_count: 3, duration_ms: 1000 }] },
    categories: [], people: [], unorganized: null,
  });
  if (path === "/jobs") return json({ items: [], page: 1, page_size: 1, total: 206, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
  if (path === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 5, page: 1, page_size: 10, total: 0, pages: 1 });
  if (path === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
  if (path === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 4, upload_paths: {} });
  if (path === "/activity") return json({ items: [], unread: 0 });
  if (path === "/downloads/runtime") return json({ available: true, running: false });
  return json([]);
});

await page.goto(base, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1800);

const report = await page.evaluate(() => {
  const rect = selector => {
    const node = document.querySelector(selector);
    if (!node) return null;
    const box = node.getBoundingClientRect();
    return { x: Math.round(box.x), y: Math.round(box.y), w: Math.round(box.width), h: Math.round(box.height) };
  };
  const input = document.querySelector(".global-search input");
  const form = document.querySelector(".global-search");
  return {
    viewport: { w: innerWidth, h: innerHeight },
    sidebar: rect(".sidebar"),
    topbar: rect(".topbar"),
    content: rect(".content"),
    page: rect(".content > .page"),
    searchForm: rect(".global-search"),
    searchInput: input ? (() => { const b = input.getBoundingClientRect(); return { x: Math.round(b.x), w: Math.round(b.width) } })() : null,
    searchInputMinWidth: input ? getComputedStyle(input).minWidth : null,
    navGroups: [...document.querySelectorAll(".nav-section-label")].map(n => n.textContent.trim()),
    navItems: [...document.querySelectorAll(".sidebar nav button")].map(b => (b.getAttribute("aria-label") || b.textContent || "").trim().slice(0, 12)),
    footerSettings: Boolean(document.querySelector(".side-footer-settings")),
    // 侧栏底部按原型：存储条 + 账户卡 + 品牌页脚
    sidebarBottom: {
      storage: Boolean(document.querySelector(".sidebar-bottom .storage")),
      storageText: document.querySelector(".sidebar-bottom .storage > span")?.textContent?.trim() ?? null,
      account: Boolean(document.querySelector(".sidebar-bottom .side-account")),
      accountName: document.querySelector(".sidebar-bottom .side-account strong")?.textContent?.trim() ?? null,
      accountHint: document.querySelector(".sidebar-bottom .side-account small")?.textContent?.trim() ?? null,
      footerBrand: document.querySelector(".side-footer-brand")?.textContent?.trim() ?? null,
    },
    // 首页页头按原型 pageHead
    homeHead: {
      title: document.querySelector(".home-page .page-head h1")?.textContent?.trim() ?? null,
      subtitle: document.querySelector(".home-page .page-head p")?.textContent?.trim() ?? null,
      dateChip: document.querySelector(".home-page .date-chip")?.textContent?.trim() ?? null,
    },
    sectionTitles: [...document.querySelectorAll(".home-page h2")].map(n => (n.textContent || "").replace(/\s+/g, " ").trim().slice(0, 40)),
    railCards: document.querySelectorAll(".home-rail-track .video-card").length,
    docWidth: document.documentElement.scrollWidth,
    overflowX: document.documentElement.scrollWidth > innerWidth + 1,
  };
});

console.log(JSON.stringify(report, null, 2));
await page.screenshot({ path: "../docs/redesign/report/desktop-1920-measure.png" });
await browser.close();
