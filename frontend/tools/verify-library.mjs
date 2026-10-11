/*
 * 资料库页验收核对。
 *
 * 计划要求：
 *   - 手机 (≤720px)：管理控件收进底部面板；单列使用上图下文大卡片（≤720px 占满可用宽度）；
 *   - 桌面：保留排序、筛选、分页、来源管理及批量操作，内容最大宽度约 960px（单列）。
 *
 * 用法：node tools/verify-library.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const sources = [
  { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } },
  { id: "source-2", kind: "webdav", name: "家庭 WebDAV", status: "idle", enabled: true, config: { base_url: "https://dav.example/video", writable: true } },
];
const videos = Array.from({ length: 12 }, (_, index) => ({
  id: `video-${index}`, source_id: "source-1", display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: "私有影片", source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 0, completed: false,
  playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));

async function mock(page, theme) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "t" };
    else if (path === "/sources") body = sources;
    else if (path === "/videos") body = videos;
    else if (path === "/files") body = [
      { key: "collection", name: "collection", is_dir: true, size_bytes: 0 },
      { key: "collection/PRIVATE-1.mp4", name: "PRIVATE-1.mp4", is_dir: false, size_bytes: 2_000_000_000, modified_at: "2026-07-27T10:00:00Z" },
    ];
    else if (path === "/home") body = { video_count: 12, recent: { id: "recent", title: "最近新增", total: 12, items: videos }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/series", "/tag-suggestions", "/tag-groups"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const results = [];

async function openLibrary(page) {
  await page.getByRole("button", { name: "打开我的菜单" }).click();
  await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "资料库", exact: true }).click();
  await page.waitForTimeout(600);
}

// 手机：管理控件收进面板
for (const [width, height] of [[390, 844], [320, 568]]) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await openLibrary(page);
  const closed = await page.evaluate(() => ({
    heading: Boolean(document.querySelector(".library-page h1")),
    headingActionsVisible: (() => { const element = document.querySelector(".library-page > .page-heading > .page-heading-actions"); if (!element) return null; const style = getComputedStyle(element); return style.display !== "none" })(),
    sourceGridVisible: (() => { const element = document.querySelector(".library-page > .source-grid"); if (!element) return null; const style = getComputedStyle(element); return style.display !== "none" })(),
    panelCount: document.querySelectorAll(".library-sheet").length,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  await page.getByRole("button", { name: "筛选" }).click();
  await page.waitForTimeout(500);
  const opened = await page.evaluate(() => {
    const sheet = document.querySelector(".library-sheet");
    const backdrop = document.querySelector(".mobile-sheet-backdrop");
    const labels = [...document.querySelectorAll(".library-sheet button")].map(button => (button.getAttribute("aria-label") || button.textContent || "").trim());
    return {
      sheetVisible: sheet ? getComputedStyle(sheet).display !== "none" : false,
      backdropCovers: backdrop ? Math.round(backdrop.getBoundingClientRect().width) === window.innerWidth : false,
      sourceEntries: document.querySelectorAll(".mobyle-sheet-sources").length + document.querySelectorAll(".mobile-sheet-sources button").length,
      hasTrash: labels.some(label => label.includes("回收站")),
      hasAdd: labels.some(label => label.includes("添加资料库")),
      hasScanning: labels.some(label => label.includes("私有影片")),
      minControl: Math.min(...[...document.querySelectorAll(".library-sheet button")].map(button => Math.round(button.getBoundingClientRect().height)).filter(height => height > 1)),
    };
  });
  // 选择来源后闭合面板，内容区出现文件表
  await page.locator(".mobile-sheet-sources button").first().click();
  await page.waitForTimeout(700);
  const afterSource = await page.evaluate(() => ({
    panelCount: document.querySelectorAll(".library-sheet").length,
    fileRows: document.querySelectorAll(".file-row").length,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  results.push({ viewport: `${width}x${height}`, closed, opened, afterSource });
  await page.screenshot({ path: `../docs/redesign/report/library-mobile-${width}.png` });
  await context.close();
}

// 桌面：管理控件仍在内容区
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".sidebar nav > .nav-item-3").click();
  await page.waitForTimeout(600);
  const desktop = await page.evaluate(() => ({
    headingActionsVisible: (() => { const element = document.querySelector(".library-page > .page-heading > .page-heading-actions"); return element ? getComputedStyle(element).display !== "none" : null })(),
    sourceCards: document.querySelectorAll(".source-card").length,
    panelCount: document.querySelectorAll(".library-sheet").length,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  results.push({ viewport: "1440x900", desktop });
  await page.screenshot({ path: "../docs/redesign/report/library-desktop-1440.png" });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(results, null, 2));
