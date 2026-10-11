/*
 * 确认两类截图失败的真正成因：
 *   A. 桌面设置分区点击报 "Element is not visible"
 *   B. 手机端头像菜单导航 click 超时
 *
 * 做法：在本地实例（稳定）上进入对应页面，把候选元素逐个列出「命中数 / 可见数」，
 * 并打印中心点命中谁 —— 以此判断是隐藏副本还是真的没渲染。
 *
 * 用法：
 *   $env:LIVE_BASE="http://127.0.0.1:8765"; $env:IMAGEFIND_LIVE_PASSWORD='...'; node tools/probe-blockers.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }

const DESCRIBE = `(sel) => {
  const norm = v => (v || "").replace(/\\s+/g, " ").trim();
  const vis = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
  const all = [...document.querySelectorAll(sel)];
  return {
    total: all.length,
    visible: all.filter(vis).length,
    detail: all.slice(0, 6).map(el => {
      const b = el.getBoundingClientRect();
      const cs = getComputedStyle(el);
      const hit = document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2);
      return {
        text: norm(el.textContent).slice(0, 14),
        aria: el.getAttribute("aria-label"),
        cls: String(el.className).slice(0, 34),
        display: cs.display,
        box: { w: Math.round(b.width), h: Math.round(b.height) },
        hitSelf: Boolean(hit && (el === hit || el.contains(hit))),
      };
    }),
  };
}`;

const browser = await chromium.launch();

async function session(width) {
  const context = await browser.newContext({ viewport: { width, height: width <= 720 ? 844 : 900 }, locale: "zh-CN" });
  let login = null;
  for (let i = 1; i <= 4; i++) {
    try { login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false }, timeout: 20000 }); if (login.ok()) break } catch { /* retry */ }
    await new Promise(r => setTimeout(r, 1500));
  }
  if (!login?.ok()) throw new Error("登录失败");
  const page = await context.newPage();
  await page.goto(base, { waitUntil: "commit", timeout: 40000 });
  await page.locator(".sidebar nav button, .mobile-top").first().waitFor({ state: "visible", timeout: 25000 }).catch(() => {});
  await page.waitForTimeout(1500);
  return { context, page };
}

const report = async (page, label, sels) => {
  console.log(`\n===== ${label} =====`);
  console.log("  page:", await page.evaluate(() => document.querySelector(".content > .page")?.className ?? "(无)"));
  for (const [name, sel] of sels) {
    const d = await page.evaluate(`(${DESCRIBE})(${JSON.stringify(sel)})`);
    console.log(`  ${name.padEnd(22)} sel=${sel.padEnd(34)} 命中 ${d.total} / 可见 ${d.visible}`);
    for (const x of d.detail) {
      if (!x.hitSelf || x.display === "none") {
        console.log(`      ↳ "${x.text}" aria=${x.aria} display=${x.display} ${x.box.w}x${x.box.h} hitSelf=${x.hitSelf}`);
      }
    }
  }
};

// ---- A. 桌面设置分区 ----
{
  const { context, page } = await session(1440);
  await page.locator(".sidebar nav button").filter({ hasText: "设置" }).first().click({ force: true, timeout: 15000 });
  await page.waitForTimeout(2500);
  await report(page, "桌面设置页（点击分区前）", [
    ["设置分段", ".settings-segments button"],
    ["手机分类列表", ".mobile-settings-list > button"],
    ["设置网格", ".settings-grid"],
    ["设置分区块", ".settings-section"],
  ]);
  // 尝试点「存储」并报告结果
  const store = page.locator(".settings-segments button").filter({ hasText: "存储" });
  console.log("  点「存储」：匹配", await store.count(), "→ 可见", await store.locator("visible=true").count().catch(() => "n/a"));
  try {
    await store.first().click({ timeout: 8000 });
    await page.waitForTimeout(1500);
    console.log("  点击成功；可见分区:", await page.evaluate(() => [...document.querySelectorAll(".settings-section")].filter(s => getComputedStyle(s).display !== "none").map(s => (s.querySelector("h2")?.textContent || "").trim())));
  } catch (e) {
    console.log("  点击失败:", String(e).split("\n")[0].slice(0, 100));
  }
  await context.close();
}

// ---- B. 手机导航 ----
{
  const { context, page } = await session(390);
  await report(page, "手机首页", [
    ["头像菜单按钮", '[aria-label="打开我的菜单"]'],
    ["顶栏", ".mobile-top"],
    ["底栏/sidebar", ".sidebar"],
    ["频道条", ".mobile-channels"],
  ]);
  // 尝试打开菜单
  try {
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 });
    await page.waitForTimeout(1200);
    const sheet = await page.evaluate(`(${DESCRIBE})('.mobile-sheet')`);
    console.log(`  菜单浮层: 命中 ${sheet.total} / 可见 ${sheet.visible}`);
    const items = await page.evaluate(() => [...document.querySelectorAll(".mobile-account-list button")].map(b => (b.textContent || "").replace(/\s+/g, " ").trim().slice(0, 16)));
    console.log("  菜单项:", JSON.stringify(items));
  } catch (e) {
    console.log("  打开菜单失败:", String(e).split("\n")[0].slice(0, 110));
  }
  await context.close();
}

await browser.close();
