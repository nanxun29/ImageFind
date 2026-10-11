/*
 * 个人中心与任务中心的手机验收核对。
 *
 * 计划要求：
 *   - 个人中心：手机双列封面，保留收藏／喜欢／观看记录与管理能力；
 *   - 任务中心：手机任务行只显示名称、状态／进度和必要操作，其他信息在详情里；
 *     重试、取消、重新选择文件等操作由真实能力字段决定。
 *
 * 用法：node tools/verify-profile-tasks.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const videos = Array.from({ length: 6 }, (_, index) => ({
  id: `video-${index}`, source_id: source.id, display_name: `PRIVATE-${index + 1}.mp4`, title: `私人收藏影片 ${index + 1}`,
  source_key: `collection/PRIVATE-${index + 1}.mp4`, source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 1920, height: 1080, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: true, favorited: true, progress_ms: 600_000, completed: false,
  last_played_at: "2026-07-27T12:00:00Z",
  playback_url: `/api/v1/videos/video-${index}/stream`, download_url: `/api/v1/videos/video-${index}/download`,
}));
// 一行可重试失败、一行可取消等待：用于验证「操作由能力字段决定」。
const jobs = [
  { id: "job-failed", kind: "index_video", lane: "ai", status: "failed", progress: .2, attempts: 2, error: "模型未就绪", created_at: "2026-07-28T10:00:00Z", video_title: "私人收藏影片 1" },
  { id: "job-queued", kind: "scan_source", lane: "scan", status: "queued", progress: 0, attempts: 1, created_at: "2026-07-28T10:00:00Z", video_title: "私人收藏影片 2" },
  { id: "job-done", kind: "index_video", lane: "ai", status: "completed", progress: 1, attempts: 1, created_at: "2026-07-28T09:00:00Z", video_title: "私人收藏影片 3" },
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
    else if (path === "/jobs") body = { items: jobs, page: 1, page_size: 10, total: jobs.length, pages: 1, retryable_failed_count: 1, terminal_count: 1 };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 6, likes: 6, history: 6, continue_watching: 6 } };
    else if (path === "/home") body = { video_count: 6, recent: { id: "recent", title: "最近新增", total: 6, items: videos }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
    else if (["/uploads", "/downloads", "/people", "/actors", "/collections", "/series", "/tag-suggestions", "/tag-groups"].includes(path)) body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/activity") body = { items: [], unread: 0 };
    else if (path === "/system/resources") body = { profile: "balanced", manual_pause: false, running_jobs: 1, paused_jobs: 0, cpu_percent: 10, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const out = [];
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
const page = await context.newPage();
await mock(page, "light");
await page.goto(baseURL, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1500);

// 个人中心：进入「观看记录」分页后才会有影片网格（默认落在概览）。
await page.getByRole("button", { name: "打开我的菜单" }).click();
await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "观看记录", exact: true }).click();
await page.waitForTimeout(1000);
await page.getByRole("button", { name: "观看记录", exact: true }).click();
await page.waitForTimeout(900);
out.push({ page: "个人中心", ...(await page.evaluate(() => {
  const grid = document.querySelector(".profile-videos .video-grid");
  const stats = document.querySelector(".profile-stats");
  const manage = [...document.querySelectorAll("button")].find(button => button.textContent?.trim() === "管理");
  const firstCard = grid?.querySelector(".video-card");
  const thumb = firstCard?.querySelector(".video-thumb");
  return {
    heading: document.querySelector(".profile-page h1")?.textContent ?? null,
    coverColumns: grid ? getComputedStyle(grid).gridTemplateColumns.split(" ").length : null,
    cardCount: grid ? grid.querySelectorAll(".video-card").length : 0,
    cardWidth: firstCard ? Math.round(firstCard.getBoundingClientRect().width) : null,
    coverRatio: thumb ? Number((thumb.getBoundingClientRect().width / thumb.getBoundingClientRect().height).toFixed(2)) : null,
    statColumns: stats ? getComputedStyle(stats).gridTemplateColumns.split(" ").length : null,
    manageVisible: Boolean(manage),
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  };
})) });
await page.screenshot({ path: "../docs/redesign/report/profile-mobile-390.png" });

// 任务中心
await page.goto(baseURL, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(1200);
await page.getByRole("button", { name: "打开我的菜单" }).click();
await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "任务中心", exact: true }).click();
await page.waitForTimeout(1200);
out.push({ page: "任务中心", ...(await page.evaluate(() => {
  const rows = [...document.querySelectorAll(".task-row")];
  const visible = row => getComputedStyle(row).display !== "none";
  const shown = rows.filter(visible);
  const cellVisible = (row, selector) => { const cell = row.querySelector(selector); return cell ? getComputedStyle(cell).display !== "none" && cell.getBoundingClientRect().width > 0 : null };
  const first = shown[0];
  const failed = shown.find(row => row.querySelector(".cell-status .chip")?.textContent?.includes("失败"));
  const queued = shown.find(row => row.querySelector(".cell-status .chip")?.textContent?.includes("等待"));
  return {
    rowCount: shown.length,
    nameVisible: first ? cellVisible(first, ".cell-name") : null,
    statusVisible: first ? cellVisible(first, ".cell-status") : null,
    thumbHidden: first ? !cellVisible(first, ".cell-thumb") : null,
    timeHidden: first ? !cellVisible(first, ".cell-time") : null,
    sizeHidden: first ? !cellVisible(first, ".cell-size") : null,
    headerHidden: (() => { const head = document.querySelector(".task-table > .row-head-line"); return head ? getComputedStyle(head).display === "none" : null })(),
    smallestAction: first ? Math.min(...[...first.querySelectorAll(".cell-actions > *")].map(node => Math.round(node.getBoundingClientRect().height))) : null,
    failedRetryVisible: Boolean(failed?.querySelector(".cell-actions button")?.textContent?.includes("重试")),
    queuedCancelVisible: Boolean(queued?.querySelector(".cell-actions button")?.textContent?.includes("取消")),
    copyButtonVisible: Boolean(first?.querySelector(".cell-actions .icon-button")),
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  };
})) });
await page.screenshot({ path: "../docs/redesign/report/tasks-mobile-390.png" });

await context.close();
await browser.close();
console.log(JSON.stringify(out, null, 2));
