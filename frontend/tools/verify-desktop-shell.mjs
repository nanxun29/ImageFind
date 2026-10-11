/*
 * 桌面外壳核对：侧栏宽、顶栏高、内容最大宽与内边距、导航项命中区。
 *
 * 验收依据 docs/redesign/prototype-tokens.md §4.1：
 *   >720px   侧栏 218px、顶栏 80px、内容 1660px / 32px 40px 28px
 *   ≥1600px  内容内边距 40px 56px
 *   ≤1180px  侧栏 190px、内容 28px 26px
 *   721-900  侧栏 76px 图标轨道
 *
 * 用法：node tools/verify-desktop-shell.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";
const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const videos = Array.from({ length: 12 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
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
    else if (path === "/home") body = { video_count: 12, recent: { id: "recent", title: "最近新增", total: 12, items: videos }, collections: { total: 1, items: [{ id: "c1", name: "示例合集", description: "按推荐顺序连续观看", video_count: 12, duration_ms: 64_800_000 }] }, categories: [], people: [], unorganized: null };
    else if (path === "/videos") body = videos;
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/files", "/series", "/tag-suggestions", "/tag-groups"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc", accent: "#6f9df1" }, role: "administrator", counts: { favorites: 1, likes: 1, history: 3, continue_watching: 3 } };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const results = [];
for (const [width, height, theme] of [[768, 900, "light"], [1024, 900, "light"], [1440, 900, "light"], [1600, 900, "light"], [1440, 900, "dark"]]) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: theme, locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, theme);
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1800);
  const metrics = await page.evaluate(() => {
    const box = selector => { const element = document.querySelector(selector); if (!element) return null; const rect = element.getBoundingClientRect(); return { x: Math.round(rect.x), y: Math.round(rect.y), width: Math.round(rect.width), height: Math.round(rect.height) }; };
    const page_ = document.querySelector(".content > .page");
    const style = page_ ? getComputedStyle(page_) : null;
    const navItems = [...document.querySelectorAll(".sidebar nav button")].filter(button => getComputedStyle(button).display !== "none");
    const smallest = navItems.reduce((min, button) => { const rect = button.getBoundingClientRect(); return Math.min(min, rect.height) }, Number.POSITIVE_INFINITY);
    const groupLabels = [...document.querySelectorAll(".nav-section-label")].map(label => ({ text: label.textContent, display: getComputedStyle(label).display }));
    return {
      sidebar: box(".sidebar"),
      topbar: box(".topbar"),
      page: box(".content > .page"),
      pagePadding: style ? `${style.paddingTop} ${style.paddingRight} ${style.paddingBottom} ${style.paddingLeft}` : null,
      navItemCount: navItems.length,
      smallestNavHeight: Number.isFinite(smallest) ? Math.round(smallest) : null,
      visibleGroupLabels: groupLabels.filter(label => label.display !== "none").map(label => label.text),
      mobileNavPresent: document.querySelectorAll(".mobile-app .mobile-top").length,
      scrollWidth: document.documentElement.scrollWidth,
      innerWidth: window.innerWidth,
      bodyBackground: getComputedStyle(document.body).backgroundColor,
    };
  });
  results.push({ width, theme, ...metrics, overflow: metrics.scrollWidth > metrics.innerWidth + 1 });
  await page.screenshot({ path: `../docs/redesign/screenshots/desktop-${width}${theme === "dark" ? "-dark" : ""}.png` });
  await context.close();
}
await browser.close();
console.log(JSON.stringify(results, null, 2));
