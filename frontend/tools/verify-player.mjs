/*
 * 播放器页验收核对。
 *
 * 计划要求：保留真实视频、HLS、播放回退、进度保存、倍速、全屏、画中画与手势能力，
 * 只重做外围布局；手机播放器优先，简介、时间点与合集目录折叠呈现；
 * 无章节数据时不生成虚构章节。
 *
 * 用法：node tools/verify-player.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const video = {
  id: "video-0", source_id: source.id, display_name: "PRIVATE-001.mp4", title: "示例影片：已整理的私人收藏",
  source_key: "collection/PRIVATE-001.mp4", source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 3840, height: 2160, status: "indexed", available: true,
  catalog_code: "PRIVATE-001", studio: "本地收藏", series: "示例系列",
  description: "这是用于验证播放器外围布局的本地示例简介，用于确认折叠行为与展开后的正文呈现。",
  actors: ["示例演员"], tags: ["卧室"], tag_items: [{ id: "tag-1", name: "卧室", group_id: "group-1", group_name: "场景", selection_mode: "multi" }],
  liked: false, favorited: false, progress_ms: 900_000, completed: false,
  thumbnail_url: null, playback_url: `/api/v1/videos/video-0/stream`, download_url: `/api/v1/videos/video-0/download`,
};
const others = Array.from({ length: 4 }, (_, index) => ({ ...video, id: `video-${index + 1}`, title: `相关影片 ${index + 1}`, display_name: `PRIVATE-00${index + 2}.mp4`, playback_url: `/api/v1/videos/video-${index + 1}/stream`, download_url: `/api/v1/videos/video-${index + 1}/download` }));

async function mock(page, theme) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "t" };
    else if (path === "/sources") body = [source];
    else if (path === "/videos") body = [video, ...others];
    else if (path === "/home") body = { video_count: 5, recent: { id: "recent", title: "最近新增", total: 5, items: [video, ...others] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
    else if (/^\/videos\/[^/]+\/markers$/.test(path)) body = [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/series", "/tag-suggestions", "/tag-groups"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = url.searchParams.has("page") ? { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 } : [];
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const out = [];

// 手机：简介折叠、动作条横向滚动、检索面板不重复
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".mobile-home-grid .video-card").first().click();
  await page.waitForTimeout(1500);
  const before = await page.evaluate(() => {
    const fold = document.querySelector(".player-intro-fold");
    const actions = document.querySelector(".player-actions");
    const summary = fold?.querySelector("summary");
    const body = fold?.querySelector("p");
    return {
      playerVisible: Boolean(document.querySelector(".player-stage")),
      hasFold: Boolean(fold),
      foldOpen: fold ? fold.hasAttribute("open") : null,
      summaryText: summary?.textContent?.trim() ?? null,
      bodyVisibleBefore: body ? body.getBoundingClientRect().height > 0 : null,
      actionsScrollable: actions ? actions.scrollWidth > actions.clientWidth + 1 : null,
      smallestAction: actions ? Math.min(...[...actions.children].map(c => Math.round(c.getBoundingClientRect().height))) : null,
      aiPanelVisible: (() => { const panel = document.querySelector(".ai-panel"); return panel ? getComputedStyle(panel).display !== "none" : false })(),
      chapterLike: document.querySelectorAll(".chapter-list, .player-chapters").length,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  await page.locator(".player-intro-fold > summary").click();
  await page.waitForTimeout(400);
  const after = await page.evaluate(() => {
    const fold = document.querySelector(".player-intro-fold");
    const body = fold?.querySelector("p");
    return {
      foldOpen: fold ? fold.hasAttribute("open") : null,
      bodyText: body?.textContent?.slice(0, 24) ?? null,
      bodyVisibleAfter: body ? body.getBoundingClientRect().height > 0 : null,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  out.push({ viewport: "390x844", before, after });
  await page.screenshot({ path: "../docs/redesign/report/player-mobile-390.png" });
  await context.close();
}

// 桌面：简介不折叠，动作条不裁剪
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".home-rail-track .video-card").first().click();
  await page.waitForTimeout(1500);
  const desktop = await page.evaluate(() => {
    const body = document.querySelector(".description-card p");
    return {
      playerVisible: Boolean(document.querySelector(".player-stage")),
      hasFold: Boolean(document.querySelector(".player-intro-fold")),
      descriptionVisible: body ? body.getBoundingClientRect().height > 0 : null,
      actionsWrap: (() => { const actions = document.querySelector(".player-actions"); return actions ? getComputedStyle(actions).flexWrap : null })(),
      aiPanelVisible: (() => { const panel = document.querySelector(".ai-panel"); return panel ? getComputedStyle(panel).display !== "none" : false })(),
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  out.push({ viewport: "1440x900", desktop });
  await page.screenshot({ path: "../docs/redesign/report/player-desktop-1440.png" });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(out, null, 2));
