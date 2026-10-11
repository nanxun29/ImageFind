/*
 * 快速截取线上状态。
 *
 * 比 shoot-live-all.mjs 快的原因：
 *   1. 按页面分组 —— 一个页面只 goto 一次，在同页上连拍它名下的所有弹窗；
 *   2. 等元素出现而不是等固定秒数（线上通常 1–2 秒就齐，不必等 4.5 秒）；
 *   3. waitUntil:"commit" —— 服务器一响应就返回，不等 DOM 解析完；
 *   4. 3 个浏览器 context 并行；
 *   5. goto 失败自动重试（那台 NAS 偶发不可达）。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/shoot-live-fast.mjs
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }
const outDir = path.resolve("../docs/redesign/live-shots");
fs.mkdirSync(outDir, { recursive: true });

/** 每个页面：如何进入，以及它名下要拍的弹窗。 */
const PLAN = {
  home: {
    nav: null,
    ready: ".content h1, .mobile-home-grid",
    shots: [
      { key: "home", label: "首页" },
      { key: "home-upload-modal", label: "上传对话框", click: async (page, w) => {
          if (w <= 720) await page.locator(".mobile-upload-action, .mobile-upload-status").first().click({ timeout: 8000 });
          else await page.locator(".top-upload .upload-status").first().click({ timeout: 8000 });
        }, ready: ".dialog" },
      { key: "home-notifications", label: "通知与活动", desktopOnly: true,
        click: async page => { await page.locator(".notification-button").click({ timeout: 8000 }) },
        ready: ".activity-popover" },
      { key: "home-account-menu", label: "账户菜单", click: async (page, w) => {
          if (w <= 720) await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 });
          else await page.locator(".avatar").click({ timeout: 8000 });
        }, ready: ".account-popover, .mobile-sheet" },
      { key: "home-appearance", label: "外观与隐私", desktopOnly: true,
        click: async page => { await page.locator(".appearance-trigger").click({ timeout: 8000 }) },
        ready: ".appearance-popover" },
    ],
  },
  library: {
    nav: "资料库",
    ready: ".library-page, .media-browser",
    shots: [
      { key: "library", label: "资料库" },
      { key: "library-filters", label: "资料库筛选", click: async (page, w) => {
          if (w <= 720) await page.getByRole("button", { name: "筛选" }).click({ timeout: 8000 });
          else await page.locator(".browser-toolbar select, .filter-row select").first().click({ timeout: 8000 });
        } },
      { key: "library-sources", label: "媒体来源管理",
        click: async page => { await page.getByRole("button", { name: /管理来源|媒体来源/ }).first().click({ timeout: 8000 }) },
        ready: ".source-management, .source-grid" },
    ],
  },
  search: {
    nav: "搜索", desktopViaSidebar: true,
    ready: ".search-page",
    shots: [
      { key: "search", label: "搜索" },
      { key: "search-image-search", label: "以图搜索入口", click: async page => {
          await page.locator('.global-search .image-search, .search-box .icon-btn, [aria-label*="以图"]').first().click({ timeout: 8000 });
        } },
    ],
  },
  collections: {
    nav: "合集",
    ready: ".collections-page, .series-page",
    shots: [
      { key: "collections", label: "我的合集" },
      { key: "collections-manage", label: "管理合集", click: async page => {
          await page.getByRole("button", { name: /管理合集/ }).first().click({ timeout: 8000 });
        } },
    ],
  },
  tags: {
    nav: "分类标签",
    ready: ".tags-page",
    shots: [
      { key: "tags", label: "分类与标签" },
      { key: "tags-new", label: "新建标签", click: async page => {
          await page.getByRole("button", { name: /新建标签|添加标签/ }).first().click({ timeout: 8000 });
        } },
    ],
  },
  people: { nav: "人物", ready: ".actors-page", shots: [{ key: "people", label: "影像中的人" }] },
  uploads: {
    nav: "上传", menuPattern: /上传/,
    ready: ".transfer-center",
    shots: [
      { key: "uploads", label: "上传中心" },
      { key: "uploads-new-download", label: "新建下载", click: async page => {
          await page.getByRole("button", { name: /新建下载/ }).first().click({ timeout: 8000 });
        } },
    ],
  },
  tasks: {
    nav: "任务中心",
    ready: ".task-center",
    shots: [
      { key: "tasks", label: "任务中心" },
      { key: "tasks-job-detail", label: "任务详情", click: async page => {
          await page.locator(".task-row button").filter({ hasText: /详情|重试/ }).first().click({ timeout: 8000 });
        } },
      { key: "tasks-filters", label: "任务筛选", mobileOnly: true, click: async page => {
          await page.locator(".mobile-top-icon").last().click({ timeout: 8000 });
        }, ready: ".mobile-sheet" },
    ],
  },
  profile: {
    viaAvatar: true,
    ready: ".profile-page",
    shots: [
      { key: "profile", label: "个人中心" },
      { key: "profile-edit", label: "编辑资料", click: async page => {
          await page.getByRole("button", { name: /编辑资料/ }).first().click({ timeout: 8000 });
        } },
    ],
  },
  settings: {
    nav: "设置",
    ready: ".settings-page",
    shots: [
      { key: "settings", label: "设置" },
      { key: "settings-ai", label: "AI 识别分区", section: "AI 识别" },
      { key: "settings-network", label: "网络分区", section: "网络" },
      { key: "settings-storage", label: "存储分区", section: "存储" },
      { key: "settings-backup", label: "备份与安全分区", section: /备份/ },
      { key: "settings-resources", label: "资源分区", section: "资源" },
    ],
  },
  player: {
    play: true, ready: ".player-stage",
    shots: [{ key: "player", label: "播放器" }],
  },
  login: {
    logout: true, ready: ".login-layout, .login-form, .auth-card",
    shots: [{ key: "login", label: "登录" }],
  },
};

const VIEWPORTS = [
  { name: "1440", width: 1440, height: 900 },
  { name: "390", width: 390, height: 844 },
];

/** 带重试的导航：那台 NAS 偶发不可达。 */
async function gotoWithRetry(page, url, tries = 3) {
  for (let i = 1; i <= tries; i++) {
    try {
      await page.goto(url, { waitUntil: "commit", timeout: 45000 });
      return true;
    } catch {
      if (i === tries) return false;
      await page.waitForTimeout(1500);
    }
  }
  return false;
}

async function waitFor(page, selector, timeout = 15000) {
  if (!selector) return false;
  try { await page.locator(selector).first().waitFor({ state: "visible", timeout }); return true }
  catch { return false }
}

async function navigateTo(page, plan, width) {
  if (plan.logout) return true;
  if (plan.play) {
    await page.locator(".video-card").first().click({ force: true, timeout: 10000 });
    return true;
  }
  if (!plan.nav && !plan.viaAvatar) return true;
  if (width <= 720) {
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 10000 });
    const sheet = page.getByRole("dialog", { name: "我的空间" });
    await waitFor(page, ".mobile-sheet", 10000);
    const pattern = plan.menuPattern ?? (plan.viaAvatar ? /观看记录/ : new RegExp(plan.nav));
    await sheet.getByRole("button", { name: pattern }).first().click({ timeout: 10000 });
    await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
    return true;
  }
  if (plan.viaAvatar) {
    await page.locator(".avatar").click({ timeout: 10000 });
    await waitFor(page, ".account-popover", 8000);
    await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click({ timeout: 8000 });
    return true;
  }
  await page.locator(".sidebar nav button").filter({ hasText: plan.nav }).first().click({ force: true, timeout: 10000 });
  return true;
}

const results = [];

async function runBatch(viewport, pageKeys, workerId) {
  const context = await chromium.launchPersistentContext === undefined ? null : null;
  const ctx = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  const login = await ctx.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
  if (!login.ok()) { console.log(`worker${workerId}: 登录失败 ${login.status()}`); await ctx.close(); return }
  const page = await ctx.newPage();

  for (const key of pageKeys) {
    const plan = PLAN[key];
    for (const shot of plan.shots) {
      if (shot.desktopOnly && viewport.width <= 720) continue;
      if (shot.mobileOnly && viewport.width > 720) continue;
      const note = [];
      // 只带 section 的分区截图：不重新进页面，直接在同一页切分区
      const ok = await gotoWithRetry(page, base);
      if (!ok) { note.push("导航超时"); results.push({ key: shot.key, viewport: viewport.name, note: note.join(" ") }); continue }
      await waitFor(page, plan.ready, 20000);
      try { await navigateTo(page, plan, viewport.width) } catch { note.push("导航未完成") }
      await waitFor(page, plan.ready, 15000);
      try {
        if (shot.section) {
          await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: shot.section }).first().click({ timeout: 8000 });
          await waitFor(page, ".settings-grid, .settings-section", 8000);
        } else if (shot.click) {
          await shot.click(page, viewport.width);
          await waitFor(page, shot.ready, 8000);
        }
      } catch { note.push("入口未找到") }
      await page.waitForTimeout(400);
      await page.screenshot({ path: path.join(outDir, `${shot.key}-${viewport.name}.png`) });
      results.push({ key: shot.key, viewport: viewport.name, label: shot.label, note: note.join(" ") });
    }
  }
  await ctx.close();
}

const browser = await chromium.launch();
const keys = Object.keys(PLAN);
const batches = [[], [], []];
keys.forEach((k, i) => batches[i % 3].push(k));

const started = Date.now();
await Promise.all(
  VIEWPORTS.flatMap(viewport =>
    batches.map((batch, i) => (batch.length ? runBatch(viewport, batch, i + 1) : Promise.resolve())),
  ),
);
await browser.close();

const failed = results.filter(r => r.note);
console.log(`线上截图完成：${results.length} 张，用时 ${((Date.now() - started) / 1000).toFixed(1)}s`);
console.log(`有问题的 ${failed.length} 项`);
for (const r of failed) console.log(`  !! ${r.key}-${r.viewport}: ${r.note}`);
