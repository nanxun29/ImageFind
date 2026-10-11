/*
 * 桌面端真人操作：逐个点侧栏导航项与顶栏头像，记录每页是否真的打开了。
 * 每次操作后回首页重新开始，避免状态污染。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-desktop-clicks.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少密码"); process.exit(1) }

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
if (!login.ok()) { console.log("登录失败", login.status()); process.exit(1) }
const page = await context.newPage();
const pageErrors = [];
page.on("pageerror", e => pageErrors.push(e.message.slice(0, 200)));

await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(3000);

// 先看侧栏到底有哪些可点的入口
const navTexts = await page.evaluate(() =>
  [...document.querySelectorAll(".sidebar nav button, .sidebar nav a")].map(b => (b.textContent || "").replace(/\s+/g, " ").trim()));
console.log("侧栏可点入口:", JSON.stringify(navTexts, null, 0));
console.log();

const ITEMS = [...new Set(navTexts)];

const rows = [];
for (const item of ITEMS) {
  pageErrors.length = 0;
  await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(2600);

  const record = { item, clicked: false, landed: null, h1: null, textLen: 0, error: null, errors: [] };
  try {
    await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: item }).first().click({ timeout: 10000 });
    record.clicked = true;
  } catch (e) {
    record.error = "点击超时: " + String(e).split("\n")[0].slice(0, 70);
    rows.push(record);
    continue;
  }
  await page.waitForTimeout(2600);
  const state = await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    const head = document.querySelector(".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading, .content .profile-hero");
    const h1 = head?.querySelector("h1") ?? document.querySelector(".content h1");
    return {
      page: document.querySelector(".content > .page")?.className?.replace("page ", "") ?? null,
      h1: h1 ? norm(h1.textContent).slice(0, 26) : null,
      headFound: Boolean(head),
      textLen: (document.querySelector(".content")?.textContent || "").trim().length,
      asyncError: norm(document.querySelector(".content .async-error, .content .error.banner")?.textContent).slice(0, 50),
    };
  });
  Object.assign(record, { ...state, errors: [...new Set(pageErrors)] });
  rows.push(record);
}

await browser.close();

console.log("侧栏入口        点击  落地页面                     h1                        页头  字数  错误");
console.log("-".repeat(116));
for (const r of rows) {
  console.log(
    `${r.item.padEnd(15)} ${(r.clicked ? "是" : "否").padEnd(5)} ${String(r.landed ?? "-").padEnd(26)} ${String(r.h1 ?? "-").padEnd(25)} ${(r.headFound ? "有" : "无").padEnd(5)} ${String(r.textLen).padEnd(5)} ${r.error || r.errors[0] || r.asyncError || "无"}`,
  );
}
const bad = rows.filter(r => r.error || r.errors.length || !r.headFound || r.textLen < 80);
console.log(`\n异常 ${bad.length} / ${rows.length}`);
for (const r of bad) console.log(`  !! ${r.item}: page=${r.landed} h1=${r.h1} len=${r.textLen} err=${r.error || r.errors[0] || r.asyncError}`);
