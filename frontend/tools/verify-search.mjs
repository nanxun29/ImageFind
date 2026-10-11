/*
 * 搜索页验收核对。
 *
 * 计划要求：
 *   - 手机：搜索框直接位于顶栏（页面内不再重复一份）；
 *   - 每项先呈现主要命中，其余片段展开查看；
 *   - 所有定位使用接口返回的毫秒时间（不生成虚构片段）；
 *   - 真实文字、图片与命中类型筛选保持可用。
 *
 * 用法：node tools/verify-search.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const videos = Array.from({ length: 3 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 0, completed: false,
  playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));
// 两条命中：第一条有多来源与片段文字，第二条只有单一来源，用于验证展开区的存在条件。
const results = [
  {
    frame_id: "frame-a", video_id: "video-0", display_name: videos[0].display_name, source_name: source.name, source_kind: "local",
    timestamp_ms: 754_000, segment_start_ms: 754_000, segment_end_ms: 772_000, thumbnail_url: "", playback_url: videos[0].playback_url,
    score: 0.96, match_sources: ["semantic", "subtitle"], catalog_code: "PRIVATE-001",
    match_details: [{ type: "subtitle", text: "雪线以上没有树，只有风和石头。", start_ms: 754_000, end_ms: 772_000 }],
  },
  {
    frame_id: "frame-b", video_id: "video-1", display_name: videos[1].display_name, source_name: source.name, source_kind: "local",
    timestamp_ms: 963_000, segment_start_ms: 963_000, segment_end_ms: 984_000, thumbnail_url: "", playback_url: videos[1].playback_url,
    score: 0.81, match_sources: ["ocr"], catalog_code: "PRIVATE-002",
  },
];

async function mock(page, theme) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "t" };
    else if (path === "/sources") body = [source];
    else if (path === "/videos") body = videos;
    else if (path === "/search") body = { items: results, next_cursor: null, total_candidates: results.length };
    else if (path === "/home") body = { video_count: 3, recent: { id: "recent", title: "最近新增", total: 3, items: videos }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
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
const out = [];

// 手机：顶栏搜索 -> 主要命中 + 展开
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  // 顶栏的搜索框只在搜索页渲染，因此先点顶栏搜索图标进入搜索页。
  await page.locator(".mobile-app .mobile-top-icon").first().click();
  await page.locator(".mobile-app .mobile-top-search input").first().waitFor({ state: "visible", timeout: 15000 });
  const topSearchFocused = await page.evaluate(() => document.activeElement?.getAttribute("aria-label"));
  await page.locator(".mobile-app .mobile-top-search input").first().fill("雪山");
  await page.getByRole("button", { name: "开始搜索" }).click();
  await page.waitForTimeout(1200);
  const closed = await page.evaluate(() => {
    const header = document.querySelector(".mobile-search-header");
    const rows = [...document.querySelectorAll(".mobile-result-row")];
    const first = rows[0];
    return {
      pageSearchHeaderVisible: header ? getComputedStyle(header).display !== "none" : false,
      rowCount: rows.length,
      firstPrimary: first ? first.querySelector(".mobile-result-hit b")?.textContent : null,
      firstTimes: first ? first.querySelector(".mobile-result-hit em")?.textContent : null,
      firstHasDetails: first ? Boolean(first.querySelector("details")) : false,
      secondHasDetails: rows[1] ? Boolean(rows[1].querySelector("details")) : false,
      desktopRowsVisible: [...document.querySelectorAll(".search-result")].filter(element => getComputedStyle(element).display !== "none").length,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  await page.locator(".mobile-result-more > summary").first().click();
  await page.waitForTimeout(300);
  const opened = await page.evaluate(() => {
    const first = document.querySelector(".mobile-result-row");
    const more = first?.querySelector(".mobile-result-more");
    return {
      expanded: more ? more.hasAttribute("open") : false,
      snippet: more?.querySelector("blockquote")?.textContent ?? null,
      otherSources: [...(more?.querySelectorAll(".mobile-result-sources b") ?? [])].map(element => element.textContent),
      chipHeights: [...document.querySelectorAll(".recognition-filter button")].map(button => Math.round(button.getBoundingClientRect().height)),
    };
  });
  out.push({ viewport: "390x844", topSearchFocused, closed, opened });
  await page.screenshot({ path: "../docs/redesign/report/search-mobile-390.png" });
  await context.close();
}

// 桌面：页面内搜索框与原有结果行保持可用
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".sidebar nav > .nav-item-2").click();
  await page.waitForTimeout(500);
  // 桌面用顶栏全局搜索框（页面内的移动搜索表单在 >720px 不渲染）。
  await page.locator('.global-search input:not([type="file"])').fill("雪山");
  await page.locator(".global-search").getByRole("button", { name: "提交搜索" }).click();
  await page.waitForTimeout(1200);
  const desktop = await page.evaluate(() => ({
    desktopRows: document.querySelectorAll(".search-result").length,
    mobileRowsVisible: [...document.querySelectorAll(".mobile-result-row")].filter(element => getComputedStyle(element).display !== "none").length,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  out.push({ viewport: "1440x900", desktop });
  await page.screenshot({ path: "../docs/redesign/report/search-desktop-1440.png" });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(out, null, 2));
