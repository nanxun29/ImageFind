/*
 * 截取线上全部状态（页面 + 弹窗/浮层），供与原型逐张对比。
 *
 * 选择器全部来自 probe-live-dom.mjs 的实测，不再靠猜：
 *   - 桌面侧栏页没有 .video-card，播放器必须从首页进入
 *   - 以图搜视频 = [aria-label="以图搜视频"]
 *   - 资料库排序 = [aria-label="媒体排序"]；来源管理按钮 = 文本「媒体来源」
 *   - 只在开始时登录一次；只有 login 那一个状态才登出
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/shoot-live-full.mjs
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }
const outDir = path.resolve(process.env.SHOT_OUT || "../docs/redesign/live-shots");
fs.mkdirSync(outDir, { recursive: true });

/** 侧栏入口 → 页面键（登录后从首页出发） */
const NAV_ITEM = { library: 3, search: 2, collections: 4, tags: 7, people: 8, uploads: 5, tasks: 6, settings: 9 };
const NAV = { library: "资料库", search: "搜索", collections: "合集", tags: "分类标签", people: "人物", uploads: "上传", tasks: "任务中心", settings: "设置" };

/** 浮层：入口按视口分桌面/手机两套 */
const OVERLAYS = [
  { key: "home-upload-modal", page: "home", label: "上传对话框",
    click: async (page, w) => { if (w <= 720) await page.locator(".mobile-upload-action, .mobile-upload-status").first().click({ timeout: 10000 }); else await page.locator('[aria-label="上传"]:visible').first().click({ timeout: 10000 }) },
    ready: ".dialog" },
  { key: "home-notifications", page: "home", label: "通知与活动", desktopOnly: true,
    click: async page => { await page.locator(".notification-button").click({ timeout: 10000 }) }, ready: ".activity-popover" },
  { key: "home-account-menu", page: "home", label: "账户菜单 / 我的空间",
    click: async (page, w) => { if (w <= 720) await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 10000 }); else await page.locator(".avatar").click({ timeout: 10000 }) },
    ready: ".account-popover, .mobile-sheet" },
  { key: "home-appearance", page: "home", label: "外观与隐私", desktopOnly: true,
    click: async page => { await page.locator(".appearance-trigger").click({ force: true, timeout: 10000 }) }, ready: ".appearance-popover" },
  { key: "library-filters", page: "library", label: "资料库筛选/排序",
    // 共享 Select 会同时渲染一个原生 `<select>`（可访问兜底）和一个 role=combobox 的触发器，
    // 两者都带 aria-label；只有触发器是可点的，原生 select 被它盖住。
    // 手机端工具栏收在「筛选」面板里，入口是顶栏那颗 aria-label="筛选" 的图标。
    click: async (page, w) => { if (w <= 720) await page.locator('[aria-label="筛选"].mobile-top-icon').first().click({ timeout: 10000 }); else await page.locator('[role="combobox"][aria-label="媒体排序"]').first().click({ timeout: 10000 }) },
    ready: ".ui-select-menu, .mobile-sheet, [role=listbox]" },
  { key: "library-sources", page: "library", label: "媒体来源管理",
    click: async (page, w) => {
      if (w <= 720) {
        // 手机端「管理来源」在筛选/管理面板里（页面内的页头按钮不渲染）。
        await page.locator('[aria-label="筛选"].mobile-top-icon').first().click({ timeout: 10000 });
        await page.locator(".mobile-sheet").waitFor({ state: "visible", timeout: 8000 }).catch(() => {});
        await page.getByRole("button", { name: "管理来源" }).first().click({ timeout: 10000 });
      } else {
        await page.getByRole("button", { name: "媒体来源" }).first().click({ timeout: 10000 });
      }
    },
    ready: ".source-management, .source-grid, .source-card" },
  { key: "search-image-search", page: "search", label: "以图搜视频",
    click: async page => { await page.locator('[aria-label="以图搜视频"]').last().click({ timeout: 10000 }) } },
  { key: "search-filters", page: "search", label: "搜索筛选面板",
    click: async (page, w) => { if (w <= 720) await page.getByRole("button", { name: "筛选" }).first().click({ timeout: 10000 }); else await page.locator(".search-filter-toggle").click({ timeout: 10000 }) },
    ready: ".search-filter-panel, .mobile-sheet" },
  { key: "tags-new", page: "tags", label: "新建标签",
    click: async page => { await page.getByRole("button", { name: /新建标签|添加标签/ }).first().click({ timeout: 10000 }) },
    ready: ".dialog, .batch-panel" },
  { key: "uploads-new-download", page: "uploads", label: "新建下载",
    click: async (page, w) => { if (w <= 720) await page.locator(".mobile-top-icon").last().click({ timeout: 10000 }); else await page.getByRole("button", { name: "新建下载" }).first().click({ force: true, timeout: 10000 }) },
    ready: ".dialog, .mobile-sheet" },
  { key: "uploads-purge", page: "uploads", label: "清理任务记录",
    click: async page => { await page.getByRole("button", { name: /清理/ }).first().click({ force: true, timeout: 10000 }) }, ready: ".dialog" },
  { key: "tasks-cleanup", page: "tasks", label: "清理任务记录",
    click: async page => { await page.getByRole("button", { name: /清理任务记录/ }).first().click({ force: true, timeout: 10000 }) }, ready: ".dialog" },
  { key: "tasks-filters", page: "tasks", label: "任务筛选面板", mobileOnly: true,
    click: async page => { await page.locator(".mobile-top-icon").last().click({ timeout: 10000 }) }, ready: ".mobile-sheet" },
  { key: "profile-edit", page: "profile", label: "编辑资料",
    click: async page => { await page.getByRole("button", { name: /编辑资料/ }).first().click({ timeout: 10000 }) }, ready: ".dialog, .profile-form" },
  { key: "settings-ai", page: "settings", label: "AI 识别分区",
    click: async (page, w) => { await page.locator(w <= 720 ? ".mobile-settings-list" : ".settings-segments").getByRole("button", { name: "AI 识别" }).first().click({ timeout: 10000 }) }, ready: ".settings-grid" },
  { key: "settings-network", page: "settings", label: "网络分区",
    click: async (page, w) => { await page.locator(w <= 720 ? ".mobile-settings-list" : ".settings-segments").getByRole("button", { name: "网络" }).first().click({ timeout: 10000 }) }, ready: ".settings-grid" },
  { key: "settings-storage", page: "settings", label: "存储分区",
    click: async (page, w) => { await page.locator(w <= 720 ? ".mobile-settings-list" : ".settings-segments").getByRole("button", { name: "存储" }).first().click({ timeout: 10000 }) }, ready: ".settings-grid" },
  { key: "settings-backup", page: "settings", label: "备份与安全分区",
    click: async (page, w) => { await page.locator(w <= 720 ? ".mobile-settings-list" : ".settings-segments").getByRole("button", { name: /备份/ }).first().click({ timeout: 10000 }) }, ready: ".settings-grid" },
  { key: "settings-resources", page: "settings", label: "资源分区",
    click: async (page, w) => { await page.locator(w <= 720 ? ".mobile-settings-list" : ".settings-segments").getByRole("button", { name: "资源" }).first().click({ timeout: 10000 }) }, ready: ".settings-grid" },
];

const PAGES_ONLY = [
  { key: "home", page: "home", label: "首页" },
  { key: "library", page: "library", label: "资料库" },
  { key: "search", page: "search", label: "搜索" },
  { key: "collections", page: "collections", label: "我的合集" },
  { key: "tags", page: "tags", label: "分类与标签" },
  { key: "people", page: "people", label: "影像中的人" },
  { key: "uploads", page: "uploads", label: "上传中心" },
  { key: "tasks", page: "tasks", label: "任务中心" },
  { key: "profile", page: "profile", label: "个人中心" },
  { key: "settings", page: "settings", label: "设置" },
  { key: "player", page: "home", label: "播放器", play: true },
];

// 登录页必须**最后**拍：它会注销会话，放在 PAGES_ONLY 里会让后面所有浮层都进不去页面。
const LOGIN_SHOT = { key: "login", page: "login", label: "登录", logout: true };

const browser = await chromium.launch();
const results = [];
// SHOT_KEYS=tags,tasks,uploads 只重拍这几个状态（迭代时用，默认全量）。
const keyFilter = (process.env.SHOT_KEYS || "").split(",").map(value => value.trim()).filter(Boolean);
const wanted = key => !keyFilter.length || keyFilter.includes(key);

async function gotoRetry(page, tries = 4) {
  // 先落到 about:blank：`page.goto(base)` 在 Chromium 里会保留 history.state，
  // 于是上一张（例如播放器）写进 imagefindNavigation 的页面会在重新加载后被恢复，
  // 后面的浮层就全部在一个"不是首页"的页面上找元素。
  await page.goto("about:blank", { timeout: 15000 }).catch(() => {});
  for (let i = 1; i <= tries; i++) {
    try { await page.goto(base, { waitUntil: "commit", timeout: 40000 }); return true }
    catch { if (i === tries) return false; await page.waitForTimeout(1500) }
  }
  return false;
}

async function enterPage(page, target, width) {
  if (target.logout) return;
  if (target.play) { await page.locator(".video-card").first().click({ force: true, timeout: 12000 }); return }
  if (!target.page || target.page === "home") return;
  const nav = NAV[target.page];
  if (width <= 720) {
    // 手机端的搜索入口是顶栏那颗「搜索」图标（头像菜单里**没有**搜索这一项，
    // 这是原型 mobile.js 的形态：搜索是顶栏一级入口，不是"更多"里的二级页）。
    if (target.page === "search") {
      await page.locator('[aria-label="搜索"].mobile-top-icon').first().click({ force: true, timeout: 15000 });
      await page.locator(".mobile-top-search").waitFor({ state: "visible", timeout: 12000 }).catch(() => {});
      return;
    }
    // 手机导航唯一的入口是顶栏头像菜单，条件是：
    //   1) 顶栏已就绪（否则按不到）
    //   2) 上一张截图留下的浮层已卸载（否则遮罩吃掉点击 → 表现为 click 超时）
    const openSheet = async () => {
      await page.locator(".mobile-top").waitFor({ state: "visible", timeout: 20000 });
      await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 6000 }).catch(() => {});
      await page.locator(".mobile-more-backdrop, .ui-sheet").waitFor({ state: "detached", timeout: 4000 }).catch(() => {});
      await page.getByRole("button", { name: "打开我的菜单" }).click({ force: true, timeout: 15000 });
      await page.locator(".mobile-sheet").waitFor({ state: "visible", timeout: 12000 });
    };
    try {
      await openSheet();
    } catch {
      // 兜底：搜索页等二级页顶栏没有头像，先回首页再试一次。
      await page.locator(".mobile-back, .mobile-brand").first().click({ timeout: 8000 }).catch(() => {});
      await page.waitForTimeout(1200);
      await gotoRetry(page);
      await openSheet();
    }
    const pattern = target.page === "profile" ? /观看记录/ : target.page === "uploads" ? /上传/ : new RegExp(nav);
    await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: pattern }).first().click({ timeout: 15000 });
    await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 12000 }).catch(() => {});
    return;
  }
  if (target.page === "profile") {
    await page.locator(".avatar").click({ timeout: 12000 });
    await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click({ timeout: 12000 });
    return;
  }
  // 侧栏用 nav-item-N 精确定位：按文本过滤会命中页面内同名文字（如设置页里的「设置」），
  // 严格模式与可见性判断都会因此出错。NAV_ITEM 给出稳定的序号。
  // 「上传中心」是个例外：侧栏那一条是 UploadStatusButton（`.upload-status`），没有 nav-item-N。
  if (target.page === "uploads") {
    await page.locator(".sidebar nav > .upload-status").first().click({ force: true, timeout: 12000 });
    return;
  }
  const order = NAV_ITEM[target.page];
  const selector = order ? `.sidebar nav > .nav-item-${order}` : ".sidebar nav button";
  await page.locator(selector).first().click({ force: true, timeout: 12000 });
}

for (const viewport of [{ name: "1440", width: 1440, height: 900 }, { name: "390", width: 390, height: 844 }]) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  let login = null;
  for (let i = 1; i <= 4; i++) {
    try { login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false }, timeout: 20000 }); if (login.ok()) break }
    catch { /* 瞬时不可达，重试 */ }
    await new Promise(r => setTimeout(r, 2000));
  }
  if (!login?.ok()) { console.log(`[${viewport.name}] 登录失败`); await context.close(); continue }
  const page = await context.newPage();

  const shoot = async (key, label, prepare) => {
    if (!wanted(key)) return;
    const note = [];
    if (!await gotoRetry(page)) { results.push({ key, viewport: viewport.name, note: "导航超时" }); return }
    // 等应用真正挂载完再操作：固定等 2.5 秒不够（那台 NAS 有时更慢），
    // 会导致后续 click 报 "Element is not visible"。等侧栏或内容标题出现为准。
    await page.locator(".sidebar nav button, .content h1, .mobile-top").first()
      .waitFor({ state: "visible", timeout: 25000 }).catch(() => {});
    await page.waitForTimeout(1200);
    try { await prepare() } catch (e) { note.push("导航未完成: " + String(e).split("\n")[0].slice(0, 110)) }
    await page.waitForTimeout(1200);
    await page.screenshot({ path: path.join(outDir, `${key}-${viewport.name}.png`) });
    results.push({ key, viewport: viewport.name, label, note: note.join(" ") });
  };

  // 页面
  for (const target of PAGES_ONLY) {
    await shoot(target.key, target.label, async () => {
      if (target.logout) {
        await context.request.post(`${base}/api/v1/auth/logout`, { data: {} }).catch(() => {});
        await page.waitForTimeout(1800);
        return;
      }
      await enterPage(page, target, viewport.width);
    });
  }

  // 浮层
  for (const item of OVERLAYS) {
    if (item.desktopOnly && viewport.width <= 720) continue;
    if (item.mobileOnly && viewport.width > 720) continue;
    await shoot(item.key, item.label, async () => {
      await enterPage(page, PAGES_ONLY.find(p => p.key === item.page), viewport.width);
      await item.click(page, viewport.width);
      if (item.ready) await page.locator(item.ready).first().waitFor({ state: "visible", timeout: 8000 }).catch(() => {});
    });
  }

  // 登录页放最后：它会注销会话，先拍它后面所有浮层都进不去。
  await shoot(LOGIN_SHOT.key, LOGIN_SHOT.label, async () => {
    await context.request.post(`${base}/api/v1/auth/logout`, { data: {} }).catch(() => {});
    await page.waitForTimeout(1800);
  });

  await context.close();
}

await browser.close();
const failed = results.filter(r => r.note);
console.log(`线上截图：${results.length} 张 → ${outDir}`);
console.log(`有问题 ${failed.length} 项`);
for (const r of failed) console.log(`  !! ${r.key}-${r.viewport}: ${r.note}`);
