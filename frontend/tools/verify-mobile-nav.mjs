/*
 * 手机端逐项核验：点完头像菜单后，app 自报的顶栏标题与内容区页头是否一致。
 * 顶栏标题由 MobileShell 的 PAGE_TITLE 提供，是 app 对"当前在哪一页"的自述，
 * 因此能区分"没跳过去"和"跳过去了但页头缺失"。
 *
 * 用法：node tools/verify-mobile-nav.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const EXPECTED = [
  { entry: "资料库", title: "资料库", subtitle: "所有喜欢的影像，都在这里。", via: "menu" },
  // 手机没有独立「搜索」菜单项：搜索入口是顶栏放大镜，单独走 toSearch。
  { entry: "合集", title: "我的合集", subtitle: "为一段旅程，一个主题，留一个专属空间。", via: "menu" },
  { entry: "分类标签", title: "分类与标签", subtitle: "用熟悉的方式，整理你的影像。", via: "menu" },
  { entry: "人物", title: "影像中的人", subtitle: "把熟悉的面孔，和相关的记忆连在一起。", via: "menu" },
  { entry: "上传中心", title: "上传中心", subtitle: "每一次传输，都有清晰的去向。", via: "menu" },
  { entry: "任务中心", title: "任务中心", subtitle: "让整理在后台发生，把时间留给观看。", via: "menu" },
  { entry: "设置", title: "设置", subtitle: "把复杂的事安顿好，安心享受影像。", via: "menu" },
];

const video = i => ({
  id: `v${i}`, source_id: "s1", display_name: `示例-${i}.mp4`, title: `示例影片 ${i}`,
  source_key: `k${i}`, source_name: "私有影片", source_kind: "local", source_driver: "local",
  size_bytes: 2e9, duration_ms: 2_532_000, width: 3840, height: 2160, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 600_000, completed: false,
  playback_url: "/x", download_url: "/y", thumbnail_url: null,
});

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", error => console.log("PAGEERROR:", error.message.slice(0, 90)));

await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = body => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  if (path === "/status") return json({ configured: true, access_mode: "direct" });
  if (path === "/auth/me") return json({ csrf: "t" });
  if (path === "/sources") return json([{ id: "s1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/m", writable: true } }]);
  if (path === "/videos") return json([video(1), video(2)]);
  if (path === "/home") return json({ video_count: 2, recent: { id: "recent", title: "最近新增", total: 2, items: [video(1), video(2)] }, collections: { total: 1, items: [{ id: "c1", name: "示例合集", description: "x", video_count: 2, duration_ms: 4e7, thumbnail_url: null }] }, categories: [], people: [], unorganized: null });
  if (path === "/collections") return json([{ id: "c1", name: "示例合集", description: "x", video_count: 2, duration_ms: 4e7, thumbnail_url: null }]);
  if (path === "/tag-groups") return json([]);
  if (path === "/actors" || path === "/people" || path === "/tag-suggestions") return json([]);
  if (path === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
  if (path === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
  if (path === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
  if (path === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
  if (path === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
  if (path === "/backups" || path === "/tokens") return json([]);
  if (path === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
  if (path === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
  if (path === "/downloads/runtime") return json({ available: true, running: false });
  if (path === "/downloads") return json([]);
  if (path === "/activity") return json({ items: [], unread: 0 });
  if (path === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } });
  if (path === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
  if (path === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
  return json([]);
});

const probe = () => page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const head = document.querySelector(".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading, .content .settings-page > header");
  const h1 = head?.querySelector("h1");
  const ps = head ? [...head.querySelectorAll("p")].filter(p => !p.classList.contains("eyebrow")) : [];
  return {
    topTitle: norm(document.querySelector(".mobile-top-title-text")?.textContent),
    contentTitle: h1 ? norm(h1.textContent) : null,
    contentSubtitle: ps.length ? norm(ps[0].textContent) : null,
  };
});

const rows = [];
for (const item of EXPECTED) {
  await page.goto(base, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1400);
  await page.getByRole("button", { name: "打开我的菜单" }).click();
  const sheet = page.getByRole("dialog", { name: "我的空间" });
  await sheet.waitFor({ state: "visible", timeout: 8000 });
  await sheet.getByRole("button", { name: new RegExp(item.entry) }).first().click();
  await page.waitForTimeout(1800);
  const actual = await probe();
  rows.push({ item, actual });
}

console.log("入口        顶栏自述        内容区标题            副标题一致");
console.log("-".repeat(78));
for (const { item, actual } of rows) {
  console.log(
    `${item.entry.padEnd(11)} ${(actual.topTitle || "-").padEnd(15)} ${(actual.contentTitle || "-").padEnd(21)} ${actual.contentSubtitle === item.subtitle ? "是" : "否"}`,
  );
}
const bad = rows.filter(r => r.actual.contentTitle !== r.item.title || r.actual.contentSubtitle !== r.item.subtitle);
console.log(`\n合计 ${rows.length} 项，不一致 ${bad.length}`);
for (const { item, actual } of bad) {
  console.log(`  ${item.entry}: 顶栏「${actual.topTitle}」内容「${actual.contentTitle ?? "(无)"}」期望「${item.title}」`);
  console.log(`      副标题「${actual.contentSubtitle ?? "(无)"}」期望「${item.subtitle}」`);
}
await browser.close();
