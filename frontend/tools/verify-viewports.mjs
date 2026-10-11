/*
 * 六视口与浅深主题统一核对。
 *
 * 对应实施计划的验收条件：
 *   - 320 / 390 / 430 / 720 / 768 / 1440 六个视口，浅色与深色各一遍；
 *   - 不得出现页面级横向溢出；
 *   - 左 720px 使用顶部导航（无固定底栏），右 720px 使用分组侧栏。
 *
 * 用法：node tools/verify-viewports.mjs   （需要 dev server 在 VERIFY_BASE_URL）
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";
const outDir = new URL("../../docs/redesign/report/", import.meta.url);

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const tagGroups = [{ id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 3, video_count: 3, tags: [
  { id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "自然", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 6 },
  { id: "tag-2", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "旅行", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
  { id: "tag-3", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "城市", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
] }];
const videos = Array.from({ length: 12 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 0, completed: false,
  playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));
const collections = [{ id: "collection-1", name: "示例合集", description: "按推荐顺序连续观看", cover_video_id: "video-0", video_count: 12, duration_ms: 64_800_000, thumbnail_url: null }];

async function mock(page, theme) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "t" };
    else if (path === "/sources") body = [source];
    else if (path === "/home") body = { video_count: 12, recent: { id: "recent", title: "最近新增", total: 12, items: videos }, collections: { total: 1, items: collections }, categories: [], people: [], unorganized: null };
    else if (path === "/videos") body = videos;
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/files", "/series", "/tag-suggestions"].includes(path)) body = [];
    else if (path === "/tag-groups") body = tagGroups;
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc", accent: "#6f9df1" }, role: "administrator", counts: { favorites: 1, likes: 1, history: 3, continue_watching: 3 } };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const rows = [];
for (const theme of ["light", "dark"]) {
  for (const [width, height] of [[320, 568], [390, 844], [430, 932], [720, 1024], [768, 900], [1440, 900]]) {
    const context = await browser.newContext({ viewport: { width, height }, colorScheme: theme, locale: "zh-CN" });
    const page = await context.newPage();
    await mock(page, theme);
    await page.goto(baseURL, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1600);
    const metrics = await page.evaluate(() => {
      const box = selector => { const element = document.querySelector(selector); if (!element) return null; const rect = element.getBoundingClientRect(); return { y: Math.round(rect.y), height: Math.round(rect.height), width: Math.round(rect.width) }; };
      const doc = { width: document.documentElement.scrollWidth, height: document.documentElement.scrollHeight };
      const style = selector => { const element = document.querySelector(selector); return element ? getComputedStyle(element) : null };
      return {
        documentWidth: doc.width,
        viewportWidth: window.innerWidth,
        bodyBackground: getComputedStyle(document.body).backgroundColor,
        mobileTop: box(".mobile-app .mobile-top"),
        channels: box(".mobile-channels"),
        channelsVisible: style(".mobile-channels")?.display !== "none",
        sidebar: box(".sidebar"),
        sidebarVisible: style(".sidebar")?.display !== "none",
        topbar: box(".topbar"),
        topbarVisible: style(".topbar")?.display !== "none",
        firstCoverTop: (() => { const cover = document.querySelector(".mobile-home-grid .video-thumb, .home-rail-track .video-thumb, .video-thumb"); return cover ? Math.round(cover.getBoundingClientRect().y) : null })(),
        cards: document.querySelectorAll(".mobile-home-grid .video-card, .home-rail-track .video-card").length,
        undersizedControls: [...document.querySelectorAll("button,[role=button],a.action,a.icon-button")].filter(element => { const rect = element.getBoundingClientRect(); const style = getComputedStyle(element); return rect.width > 0 && rect.height > 0 && style.display !== "none" && style.visibility !== "hidden" }).map(element => { const rect = element.getBoundingClientRect(); return { label: element.getAttribute("aria-label") || element.textContent?.trim().slice(0, 24) || element.tagName, width: Math.round(rect.width), height: Math.round(rect.height) } }).filter(item => item.width < 43.5 || item.height < 43.5).slice(0, 5),
      };
    });
    const mobile = width <= 720;
    rows.push({
      theme, width,
      overflow: metrics.documentWidth > metrics.viewportWidth + 1,
      shell: mobile ? (metrics.mobileTop ? "mobile-top" : "MISSING") : (metrics.sidebarVisible ? "sidebar" : "MISSING"),
      mobileNavHeight: metrics.mobileTop?.height ?? null,
      channelHeight: metrics.channels?.height ?? null,
      sidebarWidth: metrics.sidebarVisible ? metrics.sidebar?.width ?? null : null,
      topbarHeight: metrics.topbarVisible ? metrics.topbar?.height ?? null : null,
      firstCoverTop: metrics.firstCoverTop,
      cards: metrics.cards,
      bodyBackground: metrics.bodyBackground,
      undersizedControls: metrics.undersizedControls,
    });
    await page.screenshot({ path: new URL(`home-${theme}-${width}.png`, outDir).pathname.replace(/^\//, ""), fullPage: false });
    await context.close();
  }
}
await browser.close();
console.log(JSON.stringify(rows, null, 2));
const failures = rows.filter(row => row.overflow || row.shell === "MISSING" || row.undersizedControls.length);
console.log("\n横向溢出 / 外壳缺失 / 过小控件 的问题行数：", failures.length);
for (const row of failures) console.log(JSON.stringify(row));
