/*
 * 渲染「设计原型」的每个页面与每个弹窗并截图，作为对齐标准。
 *
 * 状态清单来自原型源码：
 *   页面 12 个 —— home / library / search / collections / collection 详情 / tags
 *                people / uploads / tasks / profile / settings / player / login
 *   弹窗 14 个 —— 任务详情、把新的影像带进来(upload)、媒体来源、所有功能(more)、
 *                消息与动态、添加到合集、以图搜视频、新建后台下载、添加媒体来源、
 *                新建标签、为人物命名、编辑个人资料、本地 AI 模型、备份详情
 *
 * 输出：docs/redesign/prototype-shots/<state>-<viewport>.png
 *       docs/redesign/prototype-shots/index.md（状态 → 文件 → 触发方式）
 *
 * 用法：node tools/shoot-prototype-all.mjs
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const prototypeDir = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const outDir = path.resolve("../docs/redesign/prototype-shots");
const INDEX_URL = pathToFileURL(path.join(prototypeDir, "index.html")).href;

/** 页面状态：hash 路由 + 可选的前置等待 */
const PAGES = [
  { key: "home", hash: "#/home", label: "首页" },
  { key: "library", hash: "#/library", label: "资料库" },
  { key: "search", hash: "#/search", label: "搜索" },
  { key: "collections", hash: "#/collections", label: "我的合集" },
  { key: "collection-detail", hash: "#/collection/0", label: "合集详情" },
  { key: "tags", hash: "#/tags", label: "分类与标签" },
  { key: "people", hash: "#/people", label: "影像中的人" },
  { key: "uploads", hash: "#/uploads", label: "上传中心" },
  { key: "tasks", hash: "#/tasks", label: "任务中心" },
  { key: "profile", hash: "#/profile", label: "个人中心" },
  { key: "settings", hash: "#/settings", label: "设置" },
  { key: "player", hash: "#/player/v1", label: "播放器" },
  { key: "login", hash: "#/login", label: "登录" },
];

/**
 * 弹窗状态：从某个页面出发，按原型自身的真实入口触发。
 * 入口是实测得到的（`probe-proto-entries.mjs`），不是猜的：
 *   notifications 按钮 = 顶栏铃铛（data-action="notifications"）
 *   sources 按钮       = 资料库的「媒体来源」「管理来源」（data-action="sources"）
 *   image-search 按钮  = 搜索页搜索框右侧的图片图标（data-action="image-search"）
 *   添加到合集         = 影片卡上的「更多操作」（data-action="media-menu"）里
 */
const MODALS = [
  { key: "home-upload-modal", page: "home", label: "把新的影像带进来", action: '[data-action="upload"]', viewports: ["1440", "390"] },
  { key: "home-notifications", page: "home", label: "消息与动态", action: '[data-action="notifications"]', viewports: ["1440"] },
  { key: "library-sources", page: "library", label: "媒体来源", action: '[data-action="sources"]', viewports: ["1440"] },
  { key: "library-add-source", page: "library", label: "添加媒体来源", clickText: "添加媒体来源", viewports: ["1440"] },
  { key: "search-image-search", page: "search", label: "以图搜视频", action: '[data-action="image-search"]', viewports: ["1440"] },
  { key: "collections-new", page: "collections", label: "新建合集", clickText: "新建合集", viewports: ["1440"] },
  { key: "card-more-menu", page: "library", label: "影片卡：更多操作", action: '[data-action="media-menu"]', viewports: ["1440"] },
  { key: "tags-new-tag", page: "tags", label: "新建标签", clickText: "新建标签", viewports: ["1440"] },
  { key: "profile-edit", page: "profile", label: "编辑个人资料", clickText: "编辑资料", viewports: ["1440"] },
  { key: "settings-ai-model", page: "settings", label: "本地 AI 模型", clickText: "AI 模型", viewports: ["1440"] },
  { key: "settings-backup", page: "settings", label: "备份详情", clickText: "备份", viewports: ["1440"] },
  { key: "tasks-job-detail", page: "tasks", label: "任务详情", action: '[data-action="job-detail"]', viewports: ["1440"] },
  { key: "uploads-new-download", page: "uploads", label: "新建后台下载", clickText: "新建下载", viewports: ["1440"] },
  // 手机端：头像菜单与「更多」面板
  { key: "mobile-account-menu", page: "home", label: "手机头像菜单", action: '[data-action="mobile-account"]', viewports: ["390"] },
];

const VIEWPORTS = [
  { name: "1440", width: 1440, height: 900 },
  { name: "390", width: 390, height: 844 },
];

fs.mkdirSync(outDir, { recursive: true });

const browser = await chromium.launch();
const rows = [];

/** 进入某个原型页面 */
async function gotoPage(page, hash) {
  await page.goto(`${INDEX_URL}${hash}`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(700);
}

for (const viewport of VIEWPORTS) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  const page = await context.newPage();

  // ---- 页面 ----
  for (const item of PAGES) {
    await gotoPage(page, item.hash);
    const file = `${item.key}-${viewport.name}.png`;
    await page.screenshot({ path: path.join(outDir, file) });
    rows.push({ kind: "页面", key: item.key, viewport: viewport.name, label: item.label, trigger: `hash ${item.hash}`, file, ok: true });
  }

  // ---- 弹窗 ----
  for (const item of MODALS) {
    if (!item.viewports.includes(viewport.name)) continue;
    const base = PAGES.find(p => p.key === item.page);
    await gotoPage(page, base.hash);
    let ok = true;
    let trigger = item.action ? `点击 ${item.action}` : `点击「${item.clickText}」`;
    try {
      if (item.action) {
        await page.locator(item.action).first().click({ timeout: 5000 });
      } else {
        await page.getByText(item.clickText, { exact: false }).first().click({ timeout: 5000 });
      }
      await page.waitForTimeout(700);
    } catch {
      ok = false;
      trigger += "（未找到入口）";
    }
    const file = `${item.key}-${viewport.name}.png`;
    await page.screenshot({ path: path.join(outDir, file) });
    rows.push({ kind: "弹窗", key: item.key, viewport: viewport.name, label: item.label, trigger, file, ok });
  }

  await context.close();
}

await browser.close();

const md = [
  "# 原型截图清单（对齐标准）",
  "",
  `生成时间：${new Date().toISOString()}`,
  "",
  "| 类型 | 状态 | 视口 | 说明 | 触发方式 | 文件 | 触发成功 |",
  "| --- | --- | --- | --- | --- | --- | --- |",
  ...rows.map(r => `| ${r.kind} | ${r.key} | ${r.viewport} | ${r.label} | ${r.trigger} | ${r.file} | ${r.ok ? "是" : "**否**"} |`),
  "",
].join("\n");
fs.writeFileSync(path.join(outDir, "index.md"), md, "utf8");

const failed = rows.filter(r => !r.ok);
console.log(`原型截图完成：${rows.length} 张 → ${outDir}`);
console.log(`触发失败 ${failed.length} 项`);
for (const r of failed) console.log(`  !! ${r.key}-${r.viewport} ${r.trigger}`);
