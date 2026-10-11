import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD || "LocalDev12345@";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
const page = await context.newPage();
await page.goto(base, { waitUntil: "commit", timeout: 40000 });
await page.locator(".sidebar nav button").first().waitFor({ state: "visible", timeout: 25000 });
await page.locator(".sidebar nav > .nav-item-3").click({ force: true, timeout: 12000 });
await page.waitForTimeout(2000);
const info = await page.locator('[aria-label="媒体排序"]').evaluateAll(list => list.map(el => {
  const box = el.getBoundingClientRect();
  const style = getComputedStyle(el);
  return { tag: el.tagName, cls: el.className, w: Math.round(box.width), h: Math.round(box.height), x: Math.round(box.x), y: Math.round(box.y), display: style.display, visibility: style.visibility };
}));
console.log("sort triggers", JSON.stringify(info, null, 1));
try {
  await page.locator('[aria-label="媒体排序"]:visible').first().click({ timeout: 6000 });
  console.log("click ok");
} catch (error) {
  console.log("click failed", String(error).split("\n")[0]);
}
await page.waitForTimeout(800);
console.log("menus", await page.locator(".ui-select-menu").count(), await page.locator('[role=listbox]').count());
await browser.close();
