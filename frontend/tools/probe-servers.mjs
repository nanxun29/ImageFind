import { chromium } from "playwright";

const targets = [
  { name: "prototype", url: "http://127.0.0.1:8766/index.html" },
  { name: "implementation", url: "http://127.0.0.1:8765/" },
];

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const login = await context.request.post("http://127.0.0.1:8765/api/v1/auth/login", { data: { password: process.env.IMAGEFIND_LIVE_PASSWORD || "LocalDev12345@", remember_device: false } });
console.log("login", login.status());

for (const target of targets) {
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(String(error).slice(0, 120)));
  await page.goto(target.url, { waitUntil: "commit", timeout: 30000 });
  await page.waitForTimeout(3500);
  const heading = await page.locator("h1").first().textContent().catch(() => "(none)");
  console.log(`${target.name}: h1=${JSON.stringify(heading?.trim())} errors=${errors.length}`, errors.slice(0, 2));
  await page.close();
}
await browser.close();
