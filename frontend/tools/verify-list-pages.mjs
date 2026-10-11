/*
 * 列表页验收核对：分类与标签、演员与人物、合集。
 *
 * 计划要求：这些页面使用统一封面与列表结构，保留编辑／分组／排序／命名／标签规则能力；
 * 手机端页头紧凑，不把管理入口铺满首屏。
 *
 * 用法：node tools/verify-list-pages.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const tagGroups = [
  { id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 2, video_count: 6, tags: [
    { id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "自然", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 6 },
    { id: "tag-2", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "旅行", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
  ] },
  { id: "group-2", name: "内容类型", selection_mode: "single", sort_order: 1, tag_count: 1, video_count: 3, tags: [
    { id: "tag-3", group_id: "group-2", group_name: "内容类型", selection_mode: "single", name: "纪录片", ai_enabled: false, ai_method: "text", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 3 },
  ] },
];
const videos = Array.from({ length: 6 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: ["示例演员"], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 0, completed: false,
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
    else if (path === "/tag-groups") body = tagGroups;
    else if (path === "/tag-suggestions") body = [];
    else if (path === "/actors") body = [{ id: "actor-1", name: "示例演员", video_count: 6, aliases: ["别名演员"] }];
    else if (path === "/people") body = [{ id: "person-1", name: "人物一", face_count: 3, is_named: true }];
    else if (path === "/collections") body = [{ id: "collection-1", name: "示例合集", description: "按推荐顺序连续观看", cover_video_id: "video-0", video_count: 6, duration_ms: 32_400_000, thumbnail_url: null }];
    else if (path === "/videos") body = videos;
    else if (path === "/home") body = { video_count: 6, recent: { id: "recent", title: "最近新增", total: 6, items: videos }, collections: { total: 1, items: [] }, categories: [], people: [], unorganized: null };
    else if (["/uploads", "/downloads", "/series"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 1, likes: 1, history: 1, continue_watching: 1 } };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const PAGES = [
  { name: "分类与标签", menu: "分类与标签", root: ".tags-page" },
  { name: "演员与人物", menu: "演员与人物", root: ".actors-page" },
  { name: "合集", menu: "合集", root: ".collections-page" },
];

const browser = await chromium.launch();
const out = [];
for (const [width, height] of [[390, 844], [320, 568]]) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  for (const target of PAGES) {
    await page.getByRole("button", { name: "打开我的菜单" }).click();
    await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: target.menu, exact: true }).click();
    await page.waitForTimeout(900);
    const metrics = await page.evaluate(root => {
      const pageRoot = document.querySelector(root);
      const heading = pageRoot?.querySelector(":scope > .page-heading");
      const actions = heading?.querySelector(":scope > .page-heading-actions");
      const eyebrow = heading?.querySelector(".eyebrow");
      const description = heading?.querySelector("div > p");
      const h1 = heading?.querySelector("h1");
      const gridSelector = root === ".tags-page" ? ".tag-groups" : root === ".actors-page" ? ".actor-grid" : ".collection-browser-grid";
      const grid = pageRoot?.querySelector(gridSelector);
      return {
        rootPresent: Boolean(pageRoot),
        actionsVisible: actions ? getComputedStyle(actions).display !== "none" : null,
        actionsScrollable: actions ? getComputedStyle(actions).flexWrap === "nowrap" : null,
        smallestAction: actions ? Math.min(...[...actions.children].map(child => Math.round(child.getBoundingClientRect().height))) : null,
        eyebrowVisible: eyebrow ? getComputedStyle(eyebrow).display !== "none" : false,
        descriptionVisible: description ? getComputedStyle(description).display !== "none" : false,
        h1: h1?.textContent ?? null,
        gridColumns: grid ? getComputedStyle(grid).gridTemplateColumns.split(" ").length : null,
        overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
      };
    }, target.root);
    out.push({ viewport: `${width}x${height}`, page: target.name, ...metrics });
    await page.screenshot({ path: `../docs/redesign/report/list-${target.root.replace(/[^a-z]/g, "")}-${width}.png` });
    // 回到首页，保证下一页从同一入口进入
    await page.locator(".mobile-app .mobile-top-title .mobile-back, .mobile-channels button").first().click().catch(() => {});
    await page.waitForTimeout(400);
  }
  await context.close();
}
await browser.close();
console.log(JSON.stringify(out, null, 2));
