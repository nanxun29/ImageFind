/*
 * 手机端逐页检查顶栏头像按钮（aria-label="打开我的菜单"）是否存在且可见。
 * verify-flows.mjs 的 gotoViaAccount 依赖它；若某页缺它，流程就会卡住。
 *
 * 用法：node tools/probe-mobile-avatar.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 160)));

await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
  const v = {
    id: "video-0", source_id: "source-1", display_name: "PRIVATE-001.mp4", title: "示例影片", source_key: "k",
    source_name: "私有影片", source_kind: "local", source_driver: "local", size_bytes: 1, duration_ms: 2_532_000,
    width: 3840, height: 2160, status: "indexed", available: true, actors: [], tags: [], tag_items: [],
    liked: false, favorited: false, progress_ms: 754_000, completed: false,
    playback_url: "/api/v1/videos/video-0/stream", download_url: "/api/v1/videos/video-0/download", thumbnail_url: null,
  };
  if (p === "/status") return json({ configured: true, access_mode: "direct" });
  if (p === "/auth/me") return json({ csrf: "t" });
  if (p === "/sources") return json([{ id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/vol1", writable: true } }]);
  if (p === "/videos") return json([v]);
  if (p === "/home") return json({ video_count: 1, recent: { id: "recent", title: "最近新增", total: 1, items: [v] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null });
  if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 0, likes: 0, history: 0, continue_watching: 0 } });
  if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
  if (p === "/tag-groups" || p === "/tag-suggestions" || p === "/actors" || p === "/people" || p === "/collections" || p === "/downloads") return json([]);
  if (p === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
  if (p === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
  if (p === "/downloads/runtime") return json({ available: true, running: false });
  if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
  if (p === "/activity") return json({ items: [], unread: 0 });
  if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
  return json([]);
});

const PAGES = [
  { key: "home", label: null },
  { key: "library", label: "资料库" },
  { key: "series", label: "合集" },
  { key: "uploads", label: "上传中心" },
  { key: "tasks", label: "任务中心" },
  { key: "tags", label: "分类标签" },
  { key: "actors", label: "人物" },
  { key: "settings", label: "设置" },
  { key: "search", via: "searchIcon" },
];

const rows = [];
for (const target of PAGES) {
  await page.goto(base, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  let error = null;
  try {
    if (target.via === "searchIcon") {
      await page.locator(".mobile-top-icon").first().click({ timeout: 6000 });
    } else if (target.label) {
      await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 6000 });
      const sheet = page.getByRole("dialog", { name: "我的空间" });
      await sheet.waitFor({ state: "visible", timeout: 6000 });
      const pattern = target.key === "uploads" ? /上传/ : new RegExp(target.label);
      await sheet.getByRole("button", { name: pattern }).first().click({ timeout: 6000 });
      await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 6000 }).catch(() => {});
    }
  } catch (e) {
    error = String(e).split("\n")[0].slice(0, 80);
  }
  await page.waitForTimeout(1500);
  const state = await page.evaluate(() => {
    const avatar = document.querySelector(".mobile-top-avatar");
    const box = avatar?.getBoundingClientRect();
    const cs = avatar ? getComputedStyle(avatar) : null;
    return {
      page: document.querySelector(".content > .page")?.className?.replace("page ", "") ?? null,
      topbar: Boolean(document.querySelector(".mobile-app .mobile-top")),
      avatarExists: Boolean(avatar),
      avatarVisible: Boolean(box && box.width > 0 && box.height > 0 && cs?.display !== "none" && cs?.visibility !== "hidden"),
      h1: (document.querySelector(".content h1")?.textContent || "").replace(/\s+/g, " ").trim().slice(0, 22),
    };
  });
  rows.push({ key: target.key, error, ...state });
}

await browser.close();

console.log("页面        导航错误      落地 page                      顶栏  头像存在  头像可见  h1");
console.log("-".repeat(106));
for (const r of rows) {
  console.log(
    `${r.key.padEnd(11)} ${String(r.error ?? "-").padEnd(13)} ${String(r.page ?? "-").padEnd(30)} ${(r.topbar ? "有" : "无").padEnd(5)} ${(r.avatarExists ? "是" : "否").padEnd(9)} ${(r.avatarVisible ? "是" : "否").padEnd(9)} ${r.h1}`,
  );
}
const bad = rows.filter(r => !r.avatarVisible);
console.log(`\n头像不可见 ${bad.length} / ${rows.length}`);
for (const r of bad) console.log(`  !! ${r.key}: page=${r.page} topbar=${r.topbar} exists=${r.avatarExists}`);
