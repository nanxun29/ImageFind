/*
 * 结构 diff：对同一路由，分别从「原型」和「实现」的 DOM 里抽出页面结构，
 * 并列成表并标出差异。这是「原型是规格」的机器判定版本 —— 不再靠肉眼看截图。
 *
 * 抽取内容：
 *   head   页头（h1 文本 + 副标题）
 *   blocks 内容区顶层区块的 class 与顺序
 *   toolbar 工具条里的分段/下拉选项文本
 *   table  表头列名
 *   empty  空态标题
 *
 * 用法：node tools/structure-diff.mjs
 * 输出：docs/redesign/report/compare/structure.json 与 structure.md
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
import { ROUTES, installMock, navigateImpl } from "./compare-fixtures.mjs";

const prototypeDir = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const implBase = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";
const outDir = path.resolve("../docs/redesign/report/compare");

/**
 * 抽取与实现无关的「可见文本清单」。
 *
 * 为什么不比 class：原型根是 `sidebar|workspace`，实现根是 `page.xxx` ——
 * 两种实现的 DOM 类名永远不可能相等，比 class 只会产出满屏假差异，把真问题淹没。
 * 文本则与实现无关，且能直接抓出「少一句 / 多一句」。
 *
 * 排除导航与页脚（`nav`/`aside`/`header`/`footer`），只看页面主体内容区。
 */
const EXTRACT = `(() => {
  const norm = v => (v || "").replace(/\\s+/g, " ").trim();
  const root = document.querySelector(".content") || document.querySelector(".workspace") || document.querySelector("main") || document.body;

  // 排除外壳：导航、侧栏、顶栏、页脚 —— 它们的差异单独由导航验收覆盖。
  const skip = new Set();
  for (const el of root.querySelectorAll("nav, aside, footer, .topbar, .sidebar, .bottom-nav, .demo-controller, .global-search, .mobile-top")) {
    skip.add(el);
  }
  const inSkipped = el => { for (const s of skip) if (s === el || s.contains(el)) return true; return false };

  // 页头只从**内容区**取：原型的 DOM 里侧栏账户卡也有一个 h1（「我的影像空间」），
  // 早先从 document 取 h1 会抓到它，产出「原型 我的影像空间 ≠ 实现 管理员」这种假差异。
  const content = document.querySelector(".content") || document.querySelector(".workspace") || document.querySelector("main") || document.body;
  const head = content.querySelector(".page-heading, .page-head, .browser-heading, .search-heading, .profile-head, .profile-hero, .welcome, .auth-card, .player-title") || content.querySelector("h1");
  const h1 = head?.querySelector("h1") ?? content.querySelector("h1");
  const sub = head?.querySelector("p:not(.eyebrow), .sub");
  const empty = content.querySelector(".empty, .empty-state");

  // 按阅读顺序收集可见文本：区块标题、按钮、标签、表格单元格等。
  const texts = [];
  const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
  while (walker.nextNode()) {
    const node = walker.currentNode;
    const parent = node.parentElement;
    if (!parent || inSkipped(parent)) continue;
    if (parent.closest("[aria-hidden=true], .demo-controller")) continue;
    const value = norm(node.nodeValue);
    if (!value || value.length > 60) continue;
    const box = parent.getBoundingClientRect();
    if (box.width === 0 || box.height === 0) continue;
    texts.push(value);
  }

  const uniq = [];
  const seen = new Set();
  for (const t of texts) { if (!seen.has(t)) { seen.add(t); uniq.push(t) } }

  return {
    head: norm(h1?.textContent).slice(0, 40),
    sub: norm(sub?.textContent).slice(0, 44),
    empty: norm(empty?.querySelector("h2, h3")?.textContent).slice(0, 30),
    texts: uniq.slice(0, 120),
  };
})()`;

const browser = await chromium.launch();
const results = [];

for (const route of ROUTES) {
  const proto = await (async () => {
    const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
    const page = await context.newPage();
    await page.goto(pathToFileURL(path.join(prototypeDir, "index.html")).href + `#/${route.proto}`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(900);
    const value = await page.evaluate(EXTRACT);
    await context.close();
    return value;
  })();

  const impl = await (async () => {
    const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
    const page = await context.newPage();
    await installMock(page, { authenticated: route.auth !== false });
    await page.goto(implBase, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1600);
    try { await navigateImpl(page, route, 1440) } catch { /* 停在原页也照抽，方便看出差异 */ }
    await page.waitForTimeout(1400);
    const value = await page.evaluate(EXTRACT);
    await context.close();
    return value;
  })();

  const diffs = [];
  if (proto.head !== impl.head) diffs.push(`页头：原型「${proto.head}」≠ 实现「${impl.head}」`);
  if (proto.sub && proto.sub !== impl.sub) diffs.push(`副标题：原型「${proto.sub}」≠ 实现「${impl.sub}」`);

  // 文本集合差：只报「原型有实现没有」（缺失）与「实现有原型没有」（多余）。
  // 两边都可能因演示数据而产生业务文本差异，因此业务性文本单独标注、不与 chrome 混在一起。
  const protoOnly = proto.texts.filter(t => !impl.texts.includes(t));
  const implOnly = impl.texts.filter(t => !proto.texts.includes(t));
  const shown = list => list.slice(0, 40);

  results.push({ route: route.slug, proto, impl, protoOnly, implOnly, diffs });
}

await browser.close();
fs.mkdirSync(outDir, { recursive: true });
fs.writeFileSync(path.join(outDir, "structure.json"), JSON.stringify(results, null, 2), "utf8");

const md = [
  "# 原型 vs 实现 · 内容 diff（1440px 桌面）",
  "",
  `生成时间：${new Date().toISOString()}`,
  "",
  "比较对象是**可见文本**，不是 DOM class —— 两种实现的类名不可能相等（原型根是",
  "`sidebar|workspace`，实现根是 `.page`），比 class 只会产出假差异。导航与页脚已排除，",
  "它们由 `verify-desktop-nav.mjs` 单独覆盖。",
  "",
  "「原型独有」里属于**演示数据**的条目（示例影片名、示例人物、演示计数）不算缺陷；",
  "属于**界面文案**的条目才是要修的对齐问题。",
  "",
  ...results.map(r => [
    `## ${r.route}`,
    "",
    `| 项 | 原型 | 实现 |`,
    `| --- | --- | --- |`,
    `| 页头 | ${r.proto.head || "—"} | ${r.impl.head || "—"} |`,
    `| 副标题 | ${r.proto.sub || "—"} | ${r.impl.sub || "—"} |`,
    `| 空态 | ${r.proto.empty || "—"} | ${r.impl.empty || "—"} |`,
    "",
    r.diffs.length ? `**页头差异**\n\n${r.diffs.map(d => "- " + d).join("\n")}\n` : "",
    `原型独有 ${r.protoOnly.length} 条：${r.protoOnly.slice(0, 30).join(" ／ ") || "—"}`,
    "",
    `实现独有 ${r.implOnly.length} 条：${r.implOnly.slice(0, 30).join(" ／ ") || "—"}`,
    "",
  ].join("\n")),
].join("\n");

fs.writeFileSync(path.join(outDir, "structure.md"), md, "utf8");

const headDiffs = results.reduce((n, r) => n + r.diffs.length, 0);
console.log(`内容 diff 完成：${results.length} 路由，页头差异 ${headDiffs} 项`);
console.log(`  报告：${path.join(outDir, "structure.md")}`);
for (const r of results) {
  console.log(`  ${r.route.padEnd(12)} 页头差异 ${r.diffs.length}  原型独有 ${String(r.protoOnly.length).padStart(3)}  实现独有 ${String(r.implOnly.length).padStart(3)}`);
}
