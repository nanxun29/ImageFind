/*
 * 只审计「设计 chrome」，忽略数据。
 *
 * 抽取的是与业务数据无关的静态文案：页面标题/副标题、区块名、按钮文字、
 * 分组标签、搜索占位符、表格列表头。数据（视频名、合集名、数量、时间）一律排除。
 *
 * 用法：
 *   AUDIT_TARGET=prototype node tools/audit-chrome.mjs
 *   AUDIT_TARGET=live node tools/audit-chrome.mjs      # 需 IMAGEFIND_LIVE_PASSWORD
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";

const prototypeDir = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const liveBase = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const outDir = path.resolve("../docs/redesign/report/audit");

/** 线上页面键 → 用于导航的可点文案 */
const LIVE_NAV = {
  home: null,
  library: "资料库",
  search: "搜索",
  collections: "合集",
  tags: "分类与标签",
  actors: "演员与人物",
  uploads: "上传中心",
  tasks: "任务中心",
  settings: "设置",
};

const ROUTES = [
  ["home", "首页"],
  ["library", "资料库"],
  ["search", "搜索"],
  ["collections", "合集"],
  ["tags", "分类标签"],
  ["actors", "人物"],
  ["uploads", "上传中心"],
  ["tasks", "任务中心"],
  ["settings", "设置"],
];

const EXTRACT = () => {
  const norm = value => (value || "").replace(/\s+/g, " ").trim();
  const textOf = nodes =>
    nodes.map(n => norm(n.textContent)).filter(t => t && t.length <= 48).slice(0, 40);

  const h1 = document.querySelector("main h1, .content h1, .page h1, h1");
  let subtitle = null;
  if (h1) {
    const scope = h1.closest(".page-head, .page-heading, header, .content > div") || h1.parentElement;
    for (const p of scope?.querySelectorAll("p") ?? []) {
      const t = norm(p.textContent);
      if (t) { subtitle = t.slice(0, 120); break; }
    }
  }
  const headScope = h1?.closest(".page-head, .page-heading, header, .content > div");
  const actions = headScope
    ? textOf([...headScope.querySelectorAll("button, a")])
    : [];

  return {
    title: h1 ? norm(h1.textContent).slice(0, 100) : null,
    subtitle,
    actions,
    sectionTitles: textOf([...document.querySelectorAll("main h2, .content h2")])
      .map(t => t.replace(/^(继续观看|最近添加|最近新增|我的合集|合集)\S*$/, "$1")),
    tabs: textOf([...document.querySelectorAll('[role="tab"], .tabs button, .segment-nav button, .toolbar button')]),
    navGroups: textOf([...document.querySelectorAll(".nav-label, .nav-section-label")]),
    labels: textOf([
      ...document.querySelectorAll(
        "label > span, .field > span, .setting-title, .preference-title, .table-head span, .row-head-line span, th",
      ),
    ]),
    placeholders: [...document.querySelectorAll("input[placeholder], textarea[placeholder]")]
      .map(n => norm(n.getAttribute("placeholder"))).filter(Boolean).slice(0, 8),
    kbd: textOf([...document.querySelectorAll("kbd")]),
    footer: textOf([...document.querySelectorAll(".page-foot, .side-footer, .sidebar-bottom")]),
  };
};

fs.mkdirSync(outDir, { recursive: true });
const target = process.env.AUDIT_TARGET || "both";
const width = Number(process.env.AUDIT_WIDTH || 1440);
const height = Number(process.env.AUDIT_HEIGHT || 900);
const browser = await chromium.launch();
const report = { width };

if (target === "both" || target === "prototype") {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  const out = {};
  for (const [key] of ROUTES) {
    await page.goto(pathToFileURL(path.join(prototypeDir, "index.html")).href + `#/${key}`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(800);
    out[key] = await page.evaluate(EXTRACT);
  }
  report.prototype = out;
  await context.close();
}

if (target === "both" || target === "live") {
  const password = process.env.IMAGEFIND_LIVE_PASSWORD;
  if (!password) throw new Error("缺少 IMAGEFIND_LIVE_PASSWORD");
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  const login = await context.request.post(`${liveBase}/api/v1/auth/login`, {
    data: { password, remember_device: false },
  });
  if (!login.ok()) throw new Error(`登录失败 HTTP ${login.status()}`);
  const page = await context.newPage();
  const out = {};
  for (const [key] of ROUTES) {
    await page.goto(`${liveBase}/`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1500);
    const label = LIVE_NAV[key];
    if (label) {
      const item = page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: label }).first();
      if (await item.count()) {
        await item.click({ force: true }).catch(() => {});
        await page.waitForTimeout(1300);
      }
    }
    out[key] = await page.evaluate(EXTRACT);
  }
  report.live = out;
  await context.close();
}

await browser.close();
const file = path.join(outDir, `chrome-${width}.json`);
// 合并而不是覆盖：单跑一侧时不能把另一侧已有结果清掉。
const previous = fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, "utf8")) : {};
const merged = { ...previous, ...report, width };
fs.writeFileSync(file, JSON.stringify(merged, null, 2), "utf8");
console.log(`chrome 报告: ${file}（含 ${Object.keys(merged).filter(k => k !== "width").join(", ")}）`);
