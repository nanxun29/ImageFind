import { chromium } from "playwright";
import path from "node:path";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD || "LocalDev12345@";
const out = path.resolve(process.cwd(), "../docs/redesign/local-shots");

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
console.log("login", login.status());
const page = await context.newPage();
page.on("console", m => { if (m.type() === "error") console.log("CONSOLE", m.text().slice(0, 300)) });
page.on("pageerror", e => console.log("PAGEERROR", String(e).slice(0, 400)));
await page.goto(base, { waitUntil: "commit", timeout: 40000 });
await page.locator(".sidebar nav button").first().waitFor({ state: "visible", timeout: 25000 });
const items = await page.locator(".sidebar nav > button").evaluateAll(list => list.map(el => ({ cls: el.className, text: el.textContent?.trim().slice(0, 20), visible: !!(el.offsetWidth || el.offsetHeight) })));
console.log(JSON.stringify(items, null, 1));
await page.locator(".sidebar nav > .nav-item-5").click({ force: true, timeout: 10000 }).catch(e => console.log("CLICK FAIL", String(e).split("\n")[0]));
await page.waitForTimeout(2500);
await page.screenshot({ path: path.join(out, "probe-uploads.png") });
console.log("h1", await page.locator("h1").first().textContent().catch(() => "none"));
await browser.close();
