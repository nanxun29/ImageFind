/*
 * 一次性 dump 线上各页的真实 DOM 线索，用来把截图脚本的选择器定准。
 * 覆盖上次没截到的状态：library-filters、search、player、uploads、tasks-job-detail、tags-new。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-live-dom.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
// 那台 NAS 偶发瞬时不可达（curl 通、Playwright 那一下超时），因此登录必须重试。
let login = null;
for (let i = 1; i <= 4; i++) {
  try {
    login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false }, timeout: 20000 });
    if (login.ok()) break;
    console.log(`登录第 ${i} 次返回 ${login.status()}`);
  } catch (e) {
    console.log(`登录第 ${i} 次异常: ${String(e).split("\n")[0].slice(0, 70)}`);
  }
  await new Promise(r => setTimeout(r, 2000));
}
if (!login || !login.ok()) { console.log("登录失败，退出"); await browser.close(); process.exit(1) }
const page = await context.newPage();

const DUMP = `(() => {
  const norm = v => (v || "").replace(/\\s+/g, " ").trim();
  const vis = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
  return {
    pageClass: document.querySelector(".content > .page")?.className ?? null,
    h1: norm(document.querySelector(".content h1")?.textContent).slice(0, 24),
    buttons: [...document.querySelectorAll("button, a[href]")].filter(vis).map(el => ({
      t: norm(el.textContent).slice(0, 22),
      aria: el.getAttribute("aria-label"),
      cls: String(el.className).slice(0, 34),
    })).slice(0, 60),
    selects: [...document.querySelectorAll("select")].filter(vis).map(el => ({ aria: el.getAttribute("aria-label"), cls: String(el.className).slice(0, 30) })),
    cards: [...document.querySelectorAll("[class*=card], [class*=row]")].filter(vis).slice(0, 3).map(el => String(el.className).slice(0, 50)),
  };
})()`;

async function visit(label, fn) {
  await page.goto(base, { waitUntil: "commit", timeout: 45000 });
  await page.waitForTimeout(3000);
  try { await fn() } catch (e) { console.log(`  (${label} 导航异常: ${String(e).split("\n")[0].slice(0, 60)})`) }
  await page.waitForTimeout(1500);
  const d = await page.evaluate(DUMP);
  console.log(`\n========= ${label} =========`);
  console.log("pageClass:", d.pageClass, "| h1:", d.h1);
  console.log("selects:", JSON.stringify(d.selects));
  console.log("cards:", JSON.stringify(d.cards));
  console.log("buttons:");
  for (const b of d.buttons) console.log(`   "${b.t}"  aria=${b.aria}  .${b.cls}`);
}

const nav = async name => {
  await page.locator(".sidebar nav button").filter({ hasText: name }).first().click({ force: true, timeout: 10000 });
};

await visit("library", () => nav("资料库"));
await visit("search", () => nav("搜索"));
await visit("player", async () => { await page.locator(".video-card").first().click({ force: true, timeout: 10000 }) });
await visit("uploads", () => nav("上传"));
await visit("tasks", () => nav("任务中心"));
await visit("tags", () => nav("分类标签"));

await browser.close();
