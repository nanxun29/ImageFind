/*
 * 渲染「当前线上部署」的同批状态并截图，用于与原型逐张对比。
 *
 * 状态清单与 shoot-prototype-all.mjs 一致（页面 + 弹窗），保证可比。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/shoot-live-all.mjs
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }

const outDir = path.resolve("../docs/redesign/live-shots");

/** 页面：实现里的导航方式 */
const PAGES = [
  { key: "home", label: "首页", nav: null },
  { key: "library", label: "资料库", nav: "资料库" },
  { key: "search", label: "搜索", nav: "搜索", desktopViaSidebar: true },
  { key: "collections", label: "我的合集", nav: "合集" },
  { key: "tags", label: "分类与标签", nav: "分类标签" },
  { key: "people", label: "影像中的人", nav: "人物" },
  { key: "uploads", label: "上传中心", nav: "上传" },
  { key: "tasks", label: "任务中心", nav: "任务中心" },
  { key: "profile", label: "个人中心", viaAvatar: true },
  { key: "settings", label: "设置", nav: "设置" },
  { key: "player", label: "播放器", play: true },
  { key: "login", label: "登录", logout: true },
];

/** 弹窗/浮层：与原型弹窗清单对应 */
const OVERLAYS = [
  { key: "home-upload-modal", page: "home", label: "上传对话框", click: async (page, w) => {
      if (w <= 720) await page.locator(".mobile-upload-action, .mobile-upload-status").first().click({ timeout: 6000 });
      else await page.locator(".top-upload .upload-status").first().click({ timeout: 6000 });
    } },
  { key: "home-notifications", page: "home", label: "通知与活动", click: async page => { await page.locator(".notification-button").click({ timeout: 6000 }) } },
  { key: "home-account-menu", page: "home", label: "账户菜单", click: async (page, w) => {
      if (w <= 720) await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 6000 });
      else await page.locator(".avatar").click({ timeout: 6000 });
    } },
  { key: "home-appearance", page: "home", label: "外观与隐私", click: async page => { await page.locator(".appearance-trigger").click({ timeout: 6000 }) } },
  { key: "library-filters", page: "library", label: "资料库筛选", click: async (page, w) => {
      if (w <= 720) await page.getByRole("button", { name: "筛选" }).click({ timeout: 6000 });
      else await page.locator(".filter-row select, .browser-toolbar select").first().click({ timeout: 6000 }).catch(() => {});
    } },
  { key: "library-sources", page: "library", label: "媒体来源管理", click: async page => {
      await page.getByRole("button", { name: /管理来源|媒体来源/ }).first().click({ timeout: 6000 });
    } },
  { key: "search-image-search", page: "search", label: "以图搜索入口", click: async page => {
      await page.locator('[aria-label*="以图"], .search-box .icon-btn, .global-search .image-search').first().click({ timeout: 6000 });
    } },
  { key: "collections-manage", page: "collections", label: "管理合集", click: async page => {
      await page.getByRole("button", { name: /管理合集|新建合集/ }).first().click({ timeout: 6000 });
    } },
  { key: "tags-new", page: "tags", label: "新建标签", click: async page => {
      await page.getByRole("button", { name: /新建标签|添加标签/ }).first().click({ timeout: 6000 });
    } },
  { key: "profile-edit", page: "profile", label: "编辑资料", click: async page => {
      await page.getByRole("button", { name: /编辑资料|个人资料/ }).first().click({ timeout: 6000 });
    } },
  { key: "settings-ai", page: "settings", label: "AI 识别分区", click: async page => {
      await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: "AI 识别" }).first().click({ timeout: 6000 });
    } },
  { key: "settings-network", page: "settings", label: "网络分区", click: async page => {
      await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: "网络" }).first().click({ timeout: 6000 });
    } },
  { key: "settings-storage", page: "settings", label: "存储分区", click: async page => {
      await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: "存储" }).first().click({ timeout: 6000 });
    } },
  { key: "settings-backup", page: "settings", label: "备份与安全分区", click: async page => {
      await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: /备份/ }).first().click({ timeout: 6000 });
    } },
  { key: "settings-resources", page: "settings", label: "资源分区", click: async page => {
      await page.locator(".settings-segments, .mobile-settings-list").getByRole("button", { name: "资源" }).first().click({ timeout: 6000 });
    } },
  { key: "tasks-job-detail", page: "tasks", label: "任务详情", click: async page => {
      await page.locator(".task-row button").filter({ hasText: /详情|重试/ }).first().click({ timeout: 6000 }).catch(() => {});
    } },
  { key: "tasks-filters", page: "tasks", label: "任务筛选面板", click: async (page, w) => {
      if (w <= 720) await page.locator(".mobile-top-icon").last().click({ timeout: 6000 }).catch(() => {});
    } },
  { key: "uploads-new-download", page: "uploads", label: "新建下载", click: async page => {
      await page.getByRole("button", { name: /新建下载/ }).first().click({ timeout: 6000 });
    } },
];

const PAGES_FOR_OVERLAY = Object.fromEntries(PAGES.map(p => [p.key, p]));

async function navigate(page, target, width) {
  if (target.logout) return;
  if (target.play) { await page.locator(".video-card").first().click({ force: true, timeout: 8000 }); return }
  if (!target.nav && !target.viaAvatar) return;
  if (width <= 720) {
    if (target.viaAvatar) { /* 头像菜单里的观看记录 */ }
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 });
    const sheet = page.getByRole("dialog", { name: "我的空间" });
    await sheet.waitFor({ state: "visible", timeout: 8000 });
    const pattern = target.nav === "上传" ? /上传/ : new RegExp(target.nav || "观看记录");
    await sheet.getByRole("button", { name: pattern }).first().click({ timeout: 8000 });
    await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
    return;
  }
  if (target.viaAvatar) {
    await page.locator(".avatar").click({ timeout: 8000 });
    await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click({ timeout: 8000 });
    return;
  }
  await page.locator(".sidebar nav button").filter({ hasText: target.nav }).first().click({ force: true, timeout: 8000 });
}

fs.mkdirSync(outDir, { recursive: true });

const browser = await chromium.launch();
const rows = [];

for (const viewport of [{ name: "1440", width: 1440, height: 900 }, { name: "390", width: 390, height: 844 }]) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
  if (!login.ok()) { console.log("登录失败", login.status()); break }
  const page = await context.newPage();
  const openPage = async (key) => {
    const target = PAGES_FOR_OVERLAY[key];
    if (target?.logout) {
      await context.request.post(`${base}/api/v1/auth/logout`, { data: {} }).catch(() => {});
      await page.goto(base, { waitUntil: "domcontentloaded" });
    } else {
      await page.goto(base, { waitUntil: "domcontentloaded" });
      // 线上比本地慢：实测 4 秒后顶栏与侧栏入口才齐。等待不足会让弹窗入口全部找不到。
      await page.waitForTimeout(4500);
      await page.evaluate(() => window.history.replaceState({ ...window.history.state }, "")).catch(() => {});
      try { await navigate(page, target, viewport.width) } catch { /* 记录在 ok 里由调用方判断 */ }
    }
    await page.waitForTimeout(1800);
  };

  for (const item of PAGES) {
    await openPage(item.key);
    const file = `${item.key}-${viewport.name}.png`;
    await page.screenshot({ path: path.join(outDir, file) });
    rows.push({ key: item.key, viewport: viewport.name, label: item.label, file });
  }

  for (const item of OVERLAYS) {
    await openPage(item.page);
    let note = "";
    try { await item.click(page, viewport.width); await page.waitForTimeout(900) } catch (e) { note = "入口未找到" }
    const file = `${item.key}-${viewport.name}.png`;
    await page.screenshot({ path: path.join(outDir, file) });
    rows.push({ key: item.key, viewport: viewport.name, label: item.label, file, note });
  }

  // 重新登录取回会话，供下一个视口使用
  await context.request.post(`${base}/api/v1/auth/logout`, { data: {} }).catch(() => {});
  await context.close();
}

await browser.close();
const failed = rows.filter(r => r.note);
console.log(`线上截图完成：${rows.length} 张 → ${outDir}`);
console.log(`入口未找到 ${failed.length} 项`);
for (const r of failed) console.log(`  !! ${r.key}-${r.viewport}`);
