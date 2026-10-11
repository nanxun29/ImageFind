/*
 * 正式前端设计核对脚本（可选开发工具，不参与构建与 CI）。
 *
 * 用途：按实施计划要求的六个视口，在浅色与深色下核对移动端顶部导航结构、
 * 页面级横向溢出、首页封面起点与首屏卡片数量，并把截图与度量写入
 * `docs/redesign/screenshots/`。
 *
 * 运行：node tools/ui-verify.mjs   （在 frontend/ 目录下，需要 playwright 已安装）
 *
 * 数据全部为请求拦截返回的隔离测试数据，不接触真实后端与真实媒体。
 */
import { mkdir, writeFile } from "node:fs/promises";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";
import { chromium } from "playwright";

const here = dirname(fileURLToPath(import.meta.url));
const outDir = resolve(here, "../../docs/redesign/screenshots");
const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const tagGroups = [{
  id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 3, video_count: 3,
  tags: [
    { id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "自然", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 6 },
    { id: "tag-2", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "旅行", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
    { id: "tag-3", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "城市", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 4 },
    { id: "tag-4", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "空标签", ai_enabled: false, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 0 },
  ],
}];
const videos = Array.from({ length: 12 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`,
  title: index === 0 ? "这是一条用于核对移动端长标题换行与截断行为的很长的视频标题" : `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local",
  source_driver: "local", size_bytes: 2_000_000_000 + index * 1000, duration_ms: 5_400_000,
  width: index % 2 ? 1920 : 3840, height: index % 2 ? 1080 : 2160, status: "indexed", available: true,
  catalog_code: `PRIVATE-${String(index + 1).padStart(3, "0")}`, studio: "本地收藏", series: "示例系列",
  collection_id: "collection-1", collection_name: "示例合集", collection_position: index,
  description: "这是用于验证布局的本地示例资料。", actors: ["示例演员"], tags: index < 6 ? ["自然"] : [],
  tag_items: index < 6 ? [{ id: "tag-1", name: "自然", group_id: "group-1", group_name: "场景", selection_mode: "multi" }] : [],
  liked: index === 0, favorited: index === 1, progress_ms: index < 3 ? 900_000 + index * 300_000 : 0,
  completed: false, last_played_at: index < 3 ? "2026-07-27T12:00:00Z" : null,
  created_at: "2026-07-27T10:00:00Z", updated_at: "2026-07-27T10:00:00Z",
  thumbnail_url: null, playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));
const collections = [{ id: "collection-1", name: "示例合集", description: "按推荐顺序连续观看", cover_video_id: "video-0", video_count: 12, duration_ms: 64_800_000, thumbnail_url: null, created_at: "2026-07-27T10:00:00Z", updated_at: "2026-07-27T10:00:00Z" }];

async function mockApi(page, theme) {
  let preferences = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, version: "0.5.50", access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "test-csrf" };
    else if (path === "/sources") body = [source];
    else if (path === "/home") body = {
      video_count: videos.length, updated_at: "2026-07-27T10:00:00Z",
      recent: { id: "recent", title: "最近新增", total: videos.length, items: videos },
      collections: { total: collections.length, items: collections },
      categories: [{ id: "tag:tag-1", tag_id: "tag-1", title: "自然", group_name: "场景", total: 6, items: videos.slice(0, 6) }],
      people: [{ id: "actor-1", name: "示例演员", video_count: 12, thumbnail_url: null }],
      unorganized: null,
    };
    else if (path === "/files") body = [];
    else if (path === "/videos") body = videos;
    else if (path === "/uploads") body = [];
    else if (path === "/downloads") body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/people") body = [];
    else if (path === "/actors") body = [{ id: "actor-1", name: "示例演员", video_count: 12, aliases: [] }];
    else if (path === "/tag-groups") body = tagGroups;
    else if (path === "/preferences") {
      if (route.request().method() === "PATCH") preferences = { ...preferences, ...route.request().postDataJSON() };
      body = preferences;
    }
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc", accent: "#6f9df1" }, role: "administrator", created_at: "2026-01-01T00:00:00Z", counts: { favorites: 1, likes: 1, history: 3, continue_watching: 3 } };
    else if (path === "/collections") body = collections;
    else if (path === "/collections/collection-1") body = { ...collections[0], videos };
    else if (path.startsWith("/collections/")) body = { updated: 1 };
    else if (path === "/series") body = [{ name: "示例系列", video_count: 12, duration_ms: 64_800_000 }];
    else if (path === "/activity") body = { items: [], unread: 0 };
    else if (path === "/tag-suggestions") body = [];
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

async function measure(page) {
  return page.evaluate(() => {
    const rect = element => { if (!element) return null; const box = element.getBoundingClientRect(); return { x: Math.round(box.x), y: Math.round(box.y), width: Math.round(box.width), height: Math.round(box.height) } };
    const document_ = { width: document.documentElement.scrollWidth, height: document.documentElement.scrollHeight };
    const covers = [...document.querySelectorAll(".mobile-video .cover, .video-thumb, .media-card .cover, .continue-thumb")];
    const cards = [...document.querySelectorAll(".mobile-video, .video-card, .media-card")];
    const viewportHeight = window.innerHeight;
    return {
      viewport: { width: window.innerWidth, height: viewportHeight },
      document: document_,
      horizontalOverflow: document_.width > window.innerWidth + 1,
      mobileTop: rect(document.querySelector(".mobile-top")),
      mobileChannels: rect(document.querySelector(".mobile-channels")),
      firstCover: rect(covers[0]),
      coverCount: covers.length,
      cardCount: cards.length,
      fullyVisibleCards: cards.filter(card => { const box = card.getBoundingClientRect(); return box.top >= 0 && box.bottom <= viewportHeight }).length,
      visibleSidebar: (() => { const sidebar = document.querySelector(".sidebar"); if (!sidebar) return false; const style = getComputedStyle(sidebar); return style.display !== "none" && style.visibility !== "hidden" })(),
      visibleMobileNav: (() => { const nav = document.querySelector(".mobile-app .mobile-top"); if (!nav) return false; return getComputedStyle(nav).display !== "none" })(),
      channelLabels: [...document.querySelectorAll(".mobile-channels button")].map(button => button.textContent),
    };
  });
}

async function main() {
  await mkdir(outDir, { recursive: true });
  const browser = await chromium.launch();
  const report = { generatedAt: new Date().toISOString(), baseURL, viewports: [], findings: [] };

  // 1) 六个视口的浅色结构与溢出核对。
  for (const width of [320, 390, 430, 720, 768, 1440]) {
    const height = width <= 720 ? 844 : 900;
    const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
    const page = await context.newPage();
    await mockApi(page, "light");
    await page.goto(`${baseURL}/`, { waitUntil: "networkidle" });
    await page.waitForSelector(".app-shell", { timeout: 15000 }).catch(() => {});
    await page.waitForTimeout(500);
    const metrics = await measure(page);
    report.viewports.push({ width, height, theme: "light", ...metrics });
    await page.screenshot({ path: resolve(outDir, `light-${width}.png`), fullPage: false });
    await context.close();
  }

  // 2) 深色主题核对（手机与桌面各一个）。
  for (const width of [390, 1440]) {
    const height = width <= 720 ? 844 : 900;
    const context = await browser.newContext({ viewport: { width, height }, colorScheme: "dark", locale: "zh-CN" });
    const page = await context.newPage();
    await mockApi(page, "dark");
    await page.goto(`${baseURL}/`, { waitUntil: "networkidle" });
    await page.waitForSelector(".app-shell", { timeout: 15000 }).catch(() => {});
    await page.waitForTimeout(500);
    const metrics = await measure(page);
    report.viewports.push({ width, height, theme: "dark", ...metrics });
    await page.screenshot({ path: resolve(outDir, `dark-${width}.png`), fullPage: false });
    await context.close();
  }

  // 3) 手机各主要页面：走应用自身的导航（顶部头像菜单 / 顶栏按钮），不用 hash，
  //    因为正式前端使用 history.state 路由而不是 hash 路由。
  const mobileTargets = [
    ["search", "搜索"],
    ["library", "资料库"],
    ["collections", "合集"],
    ["uploads", "上传中心"],
    ["tasks", "任务中心"],
    ["tags", "标签"],
    ["people", "人物"],
    ["profile", "观看记录"],
    ["settings", "设置"],
  ];
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mockApi(page, "light");
  await page.goto(`${baseURL}/`, { waitUntil: "networkidle" });
  await page.waitForSelector(".app-shell", { timeout: 15000 }).catch(() => {});
  for (const [name, label] of mobileTargets) {
    await page.getByRole("button", { name: "打开我的菜单" }).click();
    await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: label, exact: true }).click();
    await page.waitForTimeout(700);
    const metrics = await measure(page);
    report.findings.push({ page: name, ...metrics });
    await page.screenshot({ path: resolve(outDir, `mobile-${name}.png`), fullPage: false });
  }
  await context.close();

  await browser.close();
  await writeFile(resolve(outDir, "report.json"), JSON.stringify(report, null, 2), "utf8");
  console.log(JSON.stringify({
    viewports: report.viewports.map(item => ({ width: item.width, theme: item.theme, overflow: item.horizontalOverflow, firstCoverY: item.firstCover?.y ?? null, fullyVisibleCards: item.fullyVisibleCards, channels: item.channelLabels, mobileNav: item.visibleMobileNav, sidebar: item.visibleSidebar })),
    pages: report.findings.map(item => ({ page: item.page, overflow: item.horizontalOverflow, documentWidth: item.document.width })),
  }, null, 2));
}

main().catch(error => { console.error(error); process.exit(1) });
