/*
 * 抽取各页「区块结构」并与原型逐项 diff。
 *
 * 区块结构 = 只属于设计的东西：
 *   - 区块标题（h2）及其顺序
 *   - 工具条分段（tabs）
 *   - 表格列头
 *   - 主要按钮文案
 *   - 空状态标题/说明
 *   - 输入占位符
 * 业务数据（影片名、合集名、数量、时间）一律排除。
 *
 * 用法：node tools/diff-page-structure.mjs
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const prototypeDir = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";
const outDir = path.resolve("../docs/redesign/report/audit");

/** 原型路由 → 线上导航入口 */
const ROUTES = [
  { proto: "library", live: "资料库", name: "资料库" },
  { proto: "search", live: "搜索", searchPage: true, name: "搜索" },
  { proto: "collections", live: "合集", name: "合集" },
  { proto: "tags", live: "分类标签", name: "分类与标签" },
  { proto: "people", live: "人物", name: "人物" },
  { proto: "uploads", live: "上传中心", name: "上传中心" },
  { proto: "tasks", live: "任务中心", name: "任务中心" },
  { proto: "profile", live: "观看记录", name: "个人中心" },
];

const EXTRACT = () => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const texts = (selector, limit = 24, max = 44) =>
    [...document.querySelectorAll(selector)]
      .map(n => norm(n.textContent))
      .filter(t => t && t.length <= max)
      .slice(0, limit);
  return {
    sections: texts("main h2, .content h2", 16, 40),
    tabs: texts('[role="tab"], .tabs button, .segment-nav button, .toolbar button, .filter-tabs button, .recognition-filter button, .home-layout-toggle button', 20),
    headers: texts(".row-head-line span, .table-head span, .file-head span, th", 12, 24),
    buttons: texts(".page-actions button, .page-heading-actions button, .toolbar button.secondary, main .empty button", 20),
    empties: texts(".empty h3, .empty-state h2", 8, 40),
    emptyDescs: texts(".empty p, .empty-state p", 8, 60),
    placeholders: [...document.querySelectorAll("input[placeholder], textarea[placeholder]")]
      .map(n => norm(n.getAttribute("placeholder"))).filter(Boolean).slice(0, 8),
    fields: texts("label > span, .field > span, .setting-title", 14, 30),
  };
};

const video = i => ({
  id: `v${i}`, source_id: "s1", display_name: `示例-${i}.mp4`, title: `示例影片 ${i}`,
  source_key: `k${i}`, source_name: "私有影片", source_kind: "local", source_driver: "local",
  size_bytes: 2e9, duration_ms: 2_532_000, width: 3840, height: 2160, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 600_000, completed: false,
  playback_url: "/x", download_url: "/y", thumbnail_url: null,
});

async function mock(page) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
    if (p === "/status") return json({ configured: true, access_mode: "direct" });
    if (p === "/auth/me") return json({ csrf: "t" });
    if (p === "/sources") return json([{ id: "s1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/m", writable: true } }]);
    if (p === "/videos") return json([video(1), video(2), video(3)]);
    if (p === "/home") return json({ video_count: 3, recent: { id: "recent", title: "最近新增", total: 3, items: [video(1)] }, collections: { total: 1, items: [{ id: "c1", name: "示例合集", description: "x", video_count: 3, duration_ms: 4e7, thumbnail_url: null }] }, categories: [], people: [], unorganized: null });
    if (p === "/collections") return json([{ id: "c1", name: "示例合集", description: "按顺序观看", video_count: 3, duration_ms: 4e7, thumbnail_url: null }]);
    if (p === "/tag-groups") return json([{ id: "g1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 1, video_count: 1, tags: [{ id: "t1", group_id: "g1", group_name: "场景", selection_mode: "multi", name: "卧室", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 1 }] }]);
    if (p === "/actors" || p === "/people") return json([{ id: "a1", name: "示例演员", video_count: 3, person_id: null, hidden: false, face_count: 2 }]);
    if (p === "/tag-suggestions") return json([]);
    if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
    if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 2, likes: 1, history: 3, continue_watching: 2 } });
    if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
    if (p === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
    if (p === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
    if (p === "/downloads/runtime") return json({ available: true, running: false });
    if (p === "/downloads") return json([]);
    if (p === "/activity") return json({ items: [], unread: 0 });
    if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
    return json([]);
  });
}

fs.mkdirSync(outDir, { recursive: true });
const browser = await chromium.launch();
const report = {};

// 原型侧
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
  const page = await context.newPage();
  const out = {};
  for (const route of ROUTES) {
    await page.goto(pathToFileURL(path.join(prototypeDir, "index.html")).href + `#/${route.proto}`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(800);
    out[route.proto] = await page.evaluate(EXTRACT);
  }
  report.prototype = out;
  await context.close();
}

// 线上侧
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page);
  const out = {};
  for (const route of ROUTES) {
    await page.goto(base, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1400);
    if (route.searchPage) {
      await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: route.live }).first().click({ force: true }).catch(() => {});
    } else if (route.proto === "profile") {
      await page.locator(".avatar").click().catch(() => {});
      await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click().catch(() => {});
    } else {
      await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: route.live }).first().click({ force: true }).catch(() => {});
    }
    await page.waitForTimeout(1500);
    out[route.proto] = await page.evaluate(EXTRACT);
  }
  report.live = out;
  await context.close();
}

await browser.close();
const file = path.join(outDir, "page-structure.json");
fs.writeFileSync(file, JSON.stringify(report, null, 2), "utf8");
console.log(`结构报告: ${file}\n`);

const KEYS = ["sections", "tabs", "headers", "buttons", "placeholders", "fields", "empties"];
for (const route of ROUTES) {
  const p = report.prototype[route.proto];
  const l = report.live[route.proto];
  console.log("=".repeat(78));
  console.log(`### ${route.name} (${route.proto})`);
  for (const key of KEYS) {
    const pv = JSON.stringify(p?.[key] ?? []);
    const lv = JSON.stringify(l?.[key] ?? []);
    if (pv === "[]" && lv === "[]") continue;
    const same = pv === lv;
    console.log(`  ${same ? "一致" : "不同"} ${key}`);
    if (!same) {
      console.log(`      原型: ${pv}`);
      console.log(`      线上: ${lv}`);
    }
  }
}
