/*
 * 在「资料库」页与「设置」页上，列出每个匹配元素的可见性，用来解释
 * "Element is not visible" —— 同一语义往往有隐藏副本，选择器必须过滤可见性。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-visibility.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
let login = null;
for (let i = 1; i <= 4; i++) {
  try { login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false }, timeout: 20000 }); if (login.ok()) break }
  catch { /* retry */ }
  await new Promise(r => setTimeout(r, 2000));
}
if (!login?.ok()) { console.log("登录失败"); process.exit(1) }
const page = await context.newPage();

const report = async (label, prepare) => {
  await page.goto(base, { waitUntil: "commit", timeout: 40000 });
  await page.waitForTimeout(3000);
  try { await prepare() } catch (e) { console.log(`(${label} 准备异常: ${String(e).split("\n")[0].slice(0, 70)})`) }
  await page.waitForTimeout(2000);
  console.log(`\n========= ${label} =========`);
  console.log(await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    const vis = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
    const group = (sel, name) => {
      const all = [...document.querySelectorAll(sel)];
      const shown = all.filter(vis);
      return `${name}  sel="${sel}"  共 ${all.length} / 可见 ${shown.length}` + (all.length && !shown.length ? "   ← 全部隐藏，选择器不可用" : "");
    };
    return [
      group('[aria-label="媒体排序"]', '排序下拉'),
      group('.sidebar nav button', '侧栏项'),
      group('.search-filter-toggle', '搜索筛选'),
      group('[aria-label="以图搜视频"]', '以图搜索'),
      group('.settings-segments button', '设置分段'),
      group('.notification-button', '通知'),
      group('.appearance-trigger', '外观'),
      group('.avatar', '头像'),
      '--- 可见的顶栏/侧栏按钮文本 ---',
      [...document.querySelectorAll('.sidebar nav button, .top-actions button, .browser-heading button, .page-heading button, .search-toolbar button, .search-box button')]
        .filter(vis).map(el => `"${norm(el.textContent).slice(0,16)}" aria=${el.getAttribute('aria-label')} .${String(el.className).slice(0,26)}`).join('\n'),
    ].join('\n');
  }));
};

await report("资料库", async () => {
  await page.locator('.sidebar nav button').filter({ hasText: "资料库" }).first().click({ force: true, timeout: 12000 });
});
await report("设置", async () => {
  await page.locator('.sidebar nav button').filter({ hasText: "设置" }).first().click({ force: true, timeout: 12000 });
});

await browser.close();
