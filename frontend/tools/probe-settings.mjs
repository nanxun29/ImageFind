import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD || "LocalDev12345@";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR", String(e).slice(0, 300)));
await page.goto(base, { waitUntil: "commit", timeout: 40000 });
await page.locator(".sidebar nav button").first().waitFor({ state: "visible", timeout: 25000 });
await page.locator(".sidebar nav > .nav-item-9").click({ force: true, timeout: 12000 });
await page.waitForTimeout(2500);
const rows = await page.locator(".settings-segments button").evaluateAll(list => list.map(el => {
  const box = el.getBoundingClientRect();
  const style = getComputedStyle(el);
  return { text: el.textContent?.trim(), w: Math.round(box.width), h: Math.round(box.height), display: style.display, visibility: style.visibility, opacity: style.opacity };
}));
console.log(JSON.stringify(rows, null, 1));
console.log("segments", await page.locator(".settings-segments").count(), "mobile-list", await page.locator(".mobile-settings-list").count());
const theme = await page.locator(".theme-preview").first().evaluate(el => { const b = el.getBoundingClientRect(); const s = getComputedStyle(el); return { w: Math.round(b.width), h: Math.round(b.height), display: s.display }; });
console.log("theme-preview", theme);
const option = await page.locator(".theme-option").first().evaluate(el => { const s = getComputedStyle(el); return { display: s.display, justify: s.justifyContent, cols: s.gridTemplateColumns, align: s.alignItems }; });
console.log("theme-option", option);
await browser.close();
