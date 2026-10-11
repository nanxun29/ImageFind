/*
 * 逐路由审计：把设计原型与线上实现的「页面级结构」抽出来做文本级比对。
 *
 * 每个路由抽取：
 *   - pageHead：h1（主标题）+ 其后的副标题 + 该页头里的操作按钮
 *   - 区块标题：h2 文本
 *   - 工具栏/标签按钮：常见 tab 文案
 *   - 是否横向溢出
 *
 * 用法：
 *   node tools/audit-pages.mjs            # 两侧都跑，输出报告
 *   AUDIT_TARGET=prototype node ...       # 只跑原型
 *   AUDIT_TARGET=live node ...            # 只跑线上
 *
 * 线上需要 IMAGEFIND_LIVE_PASSWORD。只登录一次，之后复用 cookie。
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
const target = process.env.AUDIT_TARGET || "both";
const width = Number(process.env.AUDIT_WIDTH || 1440);
const height = Number(process.env.AUDIT_HEIGHT || 900);

/** 原型路由 → 线上的页面键（用于通过头像/侧栏导航过去）。 */
const ROUTES = [
  { proto: "home", live: "home", name: "首页" },
  { proto: "library", live: "library", name: "资料库" },
  { proto: "search", live: "search", name: "搜索" },
  { proto: "collections", live: "collections", name: "合集" },
  { proto: "tags", live: "tags", name: "分类标签" },
  { proto: "people", live: "actors", name: "人物" },
  { proto: "uploads", live: "uploads", name: "上传中心" },
  { proto: "tasks", live: "tasks", name: "任务中心" },
  { proto: "profile", live: "profile", name: "个人中心" },
  { proto: "settings", live: "settings", name: "设置" },
  { proto: "login", live: "login", name: "登录" },
];

/** 页面内抽取脚本：对两种实现都适用（类名有交集也有差异，逐个尝试）。 */
const EXTRACT = () => {
  const pick = selectors => {
    for (const selector of selectors) {
      const node = document.querySelector(selector);
      if (node) {
        const text = (node.textContent || "").replace(/\s+/g, " ").trim();
        if (text) return { selector, text: text.slice(0, 120) };
      }
    }
    return null;
  };
  const all = selectors => {
    for (const selector of selectors) {
      const nodes = [...document.querySelectorAll(selector)];
      if (nodes.length) {
        return nodes
          .map(n => (n.textContent || "").replace(/\s+/g, " ").trim().slice(0, 60))
          .filter(Boolean)
          .slice(0, 14);
      }
    }
    return [];
  };
  const heading = pick(["main h1", ".content h1", ".page h1", "h1"]);
  // pageHead 的副标题：主标题所在容器里的 p
  let subtitle = null;
  const h1 = document.querySelector("main h1, .content h1, .page h1, h1");
  if (h1) {
    const scope = h1.closest(".page-head, .page-heading, header, .content > div") || h1.parentElement;
    const p = scope?.querySelector("p");
    if (p) subtitle = (p.textContent || "").replace(/\s+/g, " ").trim().slice(0, 120);
  }
  const headerButtons = (() => {
    const scope = h1?.closest(".page-head, .page-heading, header, .content > div");
    if (!scope) return [];
    return [...scope.querySelectorAll("button, a.btn, .btn")]
      .map(b => (b.textContent || "").replace(/\s+/g, " ").trim().slice(0, 40))
      .filter(Boolean)
      .slice(0, 8);
  })();
  return {
    url: location.href,
    title: document.title,
    heading,
    subtitle,
    headerButtons,
    sections: all(["main h2", ".content h2"]),
    navGroups: all([".nav-label", ".nav-section-label"]),
    navItems: all(["aside nav a, aside nav button", ".sidebar nav a, .sidebar nav button"]),
    searchPlaceholder: document.querySelector("input")?.getAttribute("placeholder") ?? null,
    overflowX: document.documentElement.scrollWidth > innerWidth + 1,
  };
};

fs.mkdirSync(outDir, { recursive: true });

async function runPrototype(browser) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  const results = {};
  for (const route of ROUTES) {
    await page.goto(pathToFileURL(path.join(prototypeDir, "index.html")).href + `#/${route.proto}`, {
      waitUntil: "domcontentloaded",
    });
    await page.waitForTimeout(900);
    results[route.proto] = await page.evaluate(EXTRACT);
    await page.screenshot({ path: path.join(outDir, `proto-${route.proto}-${width}.png`) });
  }
  await context.close();
  return results;
}

async function runLive(browser, password) {
  const context = await browser.newContext({ viewport: { width, height }, colorScheme: "light", locale: "zh-CN" });
  // 只登录一次，cookie 留在 context 里给所有页面复用。
  const login = await context.request.post(`${liveBase}/api/v1/auth/login`, {
    data: { password, remember_device: false },
  });
  if (!login.ok()) throw new Error(`线上登录失败 HTTP ${login.status()}`);
  const page = await context.newPage();
  await page.goto(`${liveBase}/`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(2500);

  const results = {};

  /** 通过侧栏（>720px）或头像菜单（≤720px）切到某个页面键。 */
  async function goTo(key) {
    await page.goto(`${liveBase}/`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1600);
    if (key === "home") return;
    const sidebar = page.locator(`.sidebar nav [class*="nav-item"]`);
    if (await sidebar.count()) {
      // 用文案匹配侧栏项
      const label = ROUTES.find(r => r.live === key)?.name;
      if (label) {
        const item = page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: label }).first();
        if (await item.count()) {
          await item.click({ force: true });
          await page.waitForTimeout(1500);
          return;
        }
      }
    }
  }

  for (const route of ROUTES) {
    try {
      if (route.live === "login") {
        results[route.proto] = { skipped: "线上已登录，登录页无法在不退出会话的情况下呈现" };
        continue;
      }
      await goTo(route.live);
      results[route.proto] = await page.evaluate(EXTRACT);
      await page.screenshot({ path: path.join(outDir, `live-${route.proto}-${width}.png`) });
    } catch (error) {
      results[route.proto] = { error: String(error).split("\n")[0].slice(0, 160) };
    }
  }
  await context.close();
  return results;
}

const browser = await chromium.launch();
const report = { width, generatedAt: new Date().toISOString() };

if (target === "both" || target === "prototype") {
  report.prototype = await runPrototype(browser);
}
if (target === "both" || target === "live") {
  const password = process.env.IMAGEFIND_LIVE_PASSWORD;
  if (!password) throw new Error("缺少 IMAGEFIND_LIVE_PASSWORD");
  report.live = await runLive(browser, password);
}
await browser.close();

const file = path.join(outDir, `audit-${width}.json`);
fs.writeFileSync(file, JSON.stringify(report, null, 2), "utf8");
console.log(`报告: ${file}`);

// 控制台打印精简对照
for (const route of ROUTES) {
  const p = report.prototype?.[route.proto];
  const l = report.live?.[route.proto];
  if (!p && !l) continue;
  console.log(`\n=== ${route.name} (${route.proto}) ===`);
  console.log(`  原型 h1   : ${p?.heading?.text ?? "(无)"}`);
  console.log(`  原型 副标题: ${p?.subtitle ?? "(无)"}`);
  if (l) {
    console.log(`  线上 h1   : ${l.heading?.text ?? l.skipped ?? l.error ?? "(无)"}`);
    console.log(`  线上 副标题: ${l.subtitle ?? "(无)"}`);
    console.log(`  一致      : ${p?.heading?.text === l.heading?.text ? "是" : "否"}`);
  }
}
