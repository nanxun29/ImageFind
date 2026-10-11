/*
 * 并排比对：对同一路由、同一视口，分别截「设计原型」与「正式实现」。
 *
 * 输出到 docs/redesign/report/compare/：
 *   proto-<route>-<w>.png   ← 原型
 *   impl-<route>-<w>.png    ← 实现
 *
 * 输出到 docs/redesign/report/compare/index.html：把两两配对并排展示，便于逐个页面验收。
 *
 * 用法：
 *   node tools/visual-diff.mjs                        # 实现侧走本地 dev server
 *   LIVE=1 IMAGEFIND_LIVE_PASSWORD=... node tools/visual-diff.mjs   # 实现侧走线上
 */
import { chromium } from "playwright";
import fs from "node:fs";
import path from "node:path";
import { pathToFileURL } from "node:url";
// 路由表、接口桩与导航步骤与 structure-diff 共用一份，避免两处各写一份再各自走偏。
import { ROUTES, installMock, navigateImpl } from "./compare-fixtures.mjs";

const prototypeDir = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const liveMode = process.env.LIVE === "1";
const implBase = liveMode ? (process.env.LIVE_BASE || "http://192.168.5.100:8765") : (process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173");
const outDir = path.resolve("../docs/redesign/report/compare");

/** 原型路由 → 实现侧入口（桌面侧栏文案 / 手机菜单文案） */
const VIEWPORTS = [
  { name: "1440", width: 1440, height: 900 },
  { name: "1024", width: 1024, height: 800 },
  { name: "768", width: 768, height: 900 },
  { name: "430", width: 430, height: 844 },
  { name: "390", width: 390, height: 844 },
  { name: "320", width: 320, height: 844 },
];


fs.mkdirSync(outDir, { recursive: true });

const browser = await chromium.launch();
const shots = [];

for (const viewport of VIEWPORTS) {
  // ---- 原型 ----
  {
    const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
    const page = await context.newPage();
    for (const route of ROUTES) {
      await page.goto(pathToFileURL(path.join(prototypeDir, "index.html")).href + `#/${route.proto}`, { waitUntil: "domcontentloaded" });
      await page.waitForTimeout(900);
      const file = path.join(outDir, `proto-${route.slug}-${viewport.name}.png`);
      await page.screenshot({ path: file });
      shots.push({ route: route.slug, viewport: viewport.name, side: "原型", file: path.basename(file) });
    }
    await context.close();
  }

  // ---- 实现 ----
  {
    const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
    if (liveMode) {
      const password = process.env.IMAGEFIND_LIVE_PASSWORD;
      if (!password) throw new Error("LIVE=1 需要 IMAGEFIND_LIVE_PASSWORD");
      const login = await context.request.post(`${implBase}/api/v1/auth/login`, { data: { password, remember_device: false } });
      if (!login.ok()) throw new Error(`线上登录失败 HTTP ${login.status()}`);
    }
    const page = await context.newPage();
    // 登录页要看**未登录**态，其余路由要已登录态。这里不能一次性决定：
    // 早先写成「只要 ROUTES 里有登录路由，就对整批路由返回 401」，
    // 结果 12 个路由全渲染成登录页 —— 同视口下 12 张图字节数完全相同，整批比对图作废。
    // 现在按路由处理：普通路由用已登录桩，只有登录路由才覆盖 /auth/me 返回 401。
    const wantsLoggedOut = route => route.auth === false;
    const install = async (loggedOut) => {
      await page.unroute("**/api/v1/auth/me").catch(() => {});
      if (!liveMode) await installMock(page, { authenticated: !loggedOut });
      if (loggedOut) {
        await page.route("**/api/v1/auth/me", r => r.fulfill({ status: 401, contentType: "application/json", body: JSON.stringify({ detail: "unauthorized" }) }));
      }
    };
    for (const route of ROUTES) {
      const loggedOut = wantsLoggedOut(route);
      if (liveMode && loggedOut) await context.request.post(`${implBase}/api/v1/auth/logout`, { data: {} }).catch(() => {});
      await install(loggedOut);
      await page.goto(`${implBase}/`, { waitUntil: "domcontentloaded" });
      await page.waitForTimeout(liveMode ? 2400 : 1600);
      // 导航与 structure-diff 共用一份实现（compare-fixtures.mjs 的 navigateImpl）。
      // 早先这里自己写了一份 if/else：桌面端「搜索」走到了手机顶栏图标的规则上，
      // 结果同一视口下 12 个路由截出完全相同的图（文件大小逐个相同），整批并排图不可用。
      try { await navigateImpl(page, route, viewport.width) } catch { /* 导航失败也照截，便于看出停在哪个页面 */ }
      await page.waitForTimeout(liveMode ? 2000 : 1400);
      const file = path.join(outDir, `impl-${route.slug}-${viewport.name}.png`);
      await page.screenshot({ path: file });
      shots.push({ route: route.slug, viewport: viewport.name, side: "实现", file: path.basename(file) });
    }
    await context.close();
  }
}

await browser.close();

// 生成并排索引页
const byKey = new Map();
for (const shot of shots) {
  const key = `${shot.route}-${shot.viewport}`;
  if (!byKey.has(key)) byKey.set(key, { route: shot.route, viewport: shot.viewport });
  byKey.get(key)[shot.side] = shot.file;
}
const rows = [...byKey.values()].map(item => `
  <section>
    <h2>${item.route} · ${item.viewport}px</h2>
    <div class="pair">
      <figure><figcaption>原型</figcaption><img src="${item["原型"]}" alt="原型 ${item.route}"></figure>
      <figure><figcaption>实现</figcaption><img src="${item["实现"]}" alt="实现 ${item.route}"></figure>
    </div>
  </section>`).join("\n");

fs.writeFileSync(path.join(outDir, "index.html"), `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><title>原型 vs 实现 并排比对</title>
<style>
  body{margin:0;padding:24px;background:#0f1115;color:#e6ebf2;font:14px/1.6 system-ui,"Segoe UI",sans-serif}
  h1{font-size:20px;margin:0 0 6px}
  p.note{color:#98a3b3;margin:0 0 24px}
  section{margin:0 0 40px;border-top:1px solid #232a35;padding-top:20px}
  h2{font-size:15px;margin:0 0 12px;color:#cbd5e1}
  .pair{display:grid;grid-template-columns:1fr 1fr;gap:16px}
  figure{margin:0}
  figcaption{font-size:12px;color:#98a3b3;margin-bottom:6px}
  img{width:100%;border:1px solid #232a35;border-radius:8px;display:block;background:#fff}
</style></head>
<body>
  <h1>原型 vs 实现 · 并排比对</h1>
  <p class="note">实现侧：${liveMode ? "线上 " + implBase : "本地 dev " + implBase}。逐页以此为准验收，文案一致不代表布局一致。</p>
${rows}
</body></html>`, "utf8");

console.log(`并排比对已生成：${path.join(outDir, "index.html")}`);
console.log(`截图 ${shots.length} 张，配对 ${byKey.size} 组`);
