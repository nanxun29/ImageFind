import { chromium } from "playwright";
import path from "node:path";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD || "LocalDev12345@";
const out = path.resolve(process.cwd(), "../docs/redesign/local-shots");

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR", String(e).slice(0, 200)));
await page.goto(base, { waitUntil: "commit", timeout: 40000 });
await page.locator(".mobile-top").waitFor({ state: "visible", timeout: 25000 });
await page.waitForTimeout(1500);
console.log("mobile-top", await page.locator(".mobile-top").count());
await page.getByRole("button", { name: "打开我的菜单" }).click({ force: true, timeout: 15000 });
await page.locator(".mobile-sheet").waitFor({ state: "visible", timeout: 12000 });
const items = await page.locator(".mobile-sheet button").evaluateAll(list => list.map(el => {
  const box = el.getBoundingClientRect();
  return { text: (el.textContent || "").trim().slice(0, 12), label: el.getAttribute("aria-label"), w: Math.round(box.width), h: Math.round(box.height), y: Math.round(box.y) };
}));
console.log(JSON.stringify(items, null, 1));
await page.screenshot({ path: path.join(out, "probe-mobile-menu.png") });
for (const name of ["搜索", "资料库"]) {
  try {
    await page.locator(".mobile-sheet").waitFor({ state: "visible", timeout: 8000 });
    await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name, exact: false }).first().click({ timeout: 8000 });
    console.log("clicked", name, "ok");
    await page.waitForTimeout(2000);
    await page.screenshot({ path: path.join(out, `probe-mobile-${name}.png`) });
    await page.goto(base, { waitUntil: "commit", timeout: 30000 });
    await page.locator(".mobile-top").waitFor({ state: "visible", timeout: 20000 });
    await page.waitForTimeout(1200);
    await page.getByRole("button", { name: "打开我的菜单" }).click({ force: true, timeout: 12000 });
    await page.locator(".mobile-sheet").waitFor({ state: "visible", timeout: 12000 });
  } catch (error) {
    console.log("clicked", name, "FAILED", String(error).split("\n")[0]);
    await page.screenshot({ path: path.join(out, `probe-mobile-${name}-fail.png`) });
    break;
  }
}
await browser.close();
