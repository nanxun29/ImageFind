/*
 * 手机首页验收核对：封面起点与首屏卡片数。
 *
 * 验收条件（来自实施计划）：
 *   - 390×844 首页封面从约 108px 开始；
 *   - 有足够数据时，首屏至少完整展示六张视频卡片；
 *   - 320/390/430/720px 不出现页面级横向溢出。
 *
 * 用法：node tools/verify-mobile-home.mjs   （需要 dev server 在 VERIFY_BASE_URL）
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";
const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const tagGroups = [{ id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 3, video_count: 3, tags: [
  { id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "自然", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 6 },
  { id: "tag-2", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "旅行", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
  { id: "tag-3", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "城市", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
] }];
const videos = Array.from({ length: 12 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`,
  title: index === 1 ? "这是一条很长的标题用于核对手机端两行截断与卡片高度是否稳定" : `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local", source_driver: "local",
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
    else if (path === "/sources") body = [source];
    else if (path === "/home") body = { video_count: 12, recent: { id: "recent", title: "最近新增", total: 12, items: videos }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
    else if (path === "/videos") body = videos;
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/files", "/series", "/tag-suggestions"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/tag-groups") body = tagGroups;
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const results = [];
for (const [width, height, theme] of [[320, 568, "light"], [390, 844, "light"], [430, 932, "light"], [720, 1024, "light"], [390, 844, "dark"]]) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: theme, locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, theme);
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1800);
  const metrics = await page.evaluate(() => {
    const covers = [...document.querySelectorAll(".mobile-home-grid .video-thumb")];
    const cards = [...document.querySelectorAll(".mobile-home-grid .video-card")];
    const first = covers[0]?.getBoundingClientRect();
    const viewportHeight = window.innerHeight;
    const grid = document.querySelector(".mobile-home-grid");
    const style = grid ? getComputedStyle(grid) : null;
    return {
      firstCoverTop: first ? Math.round(first.top) : null,
      firstCoverHeight: first ? Math.round(first.height) : null,
      firstCoverRatio: first ? Number((first.width / first.height).toFixed(2)) : null,
      gridColumns: style ? style.gridTemplateColumns.split(" ").length : null,
      coverCount: covers.length,
      fullyVisible: cards.filter(card => { const box = card.getBoundingClientRect(); return box.top >= 0 && box.bottom <= viewportHeight }).length,
      visibleCovers: covers.filter(cover => { const box = cover.getBoundingClientRect(); return box.top >= 0 && box.bottom <= viewportHeight }).length,
      scrollWidth: document.documentElement.scrollWidth,
      innerWidth: window.innerWidth,
      pagePaddingLeft: (() => { const page_ = document.querySelector(".mobile-home-page"); return page_ ? getComputedStyle(page_).paddingLeft : null })(),
      legacyBottomBar: document.querySelectorAll(".sidebar, .mobile-more-menu, .bottom-nav").length,
      topbarHeight: (() => { const top = document.querySelector(".mobile-app .mobile-top"); return top ? Math.round(top.getBoundingClientRect().height) : null })(),
      channelHeight: (() => { const channels = document.querySelector(".mobile-channels"); return channels ? Math.round(channels.getBoundingClientRect().height) : null })(),
      bodyBackground: getComputedStyle(document.body).backgroundColor,
    };
  });
  results.push({ width, height, theme, ...metrics, overflow: metrics.scrollWidth > metrics.innerWidth + 1 });
  await page.screenshot({ path: `../docs/redesign/screenshots/mobile-home-${width}${theme === "dark" ? "-dark" : ""}.png` });
  await context.close();
}
await browser.close();
console.log(JSON.stringify(results, null, 2));
