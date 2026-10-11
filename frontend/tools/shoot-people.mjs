import { chromium } from "playwright";
const base = "http://127.0.0.1:8765";
const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport:{width:1440,height:900}, locale:"zh-CN" });
const login = await ctx.request.post(`${base}/api/v1/auth/login`, { data:{ password:process.env.IMAGEFIND_LIVE_PASSWORD, remember_device:false }, timeout:20000 });
if(!login.ok()){ console.log("登录失败", login.status()); process.exit(1) }
const page = await ctx.newPage();
page.on("pageerror", e=>console.log("PAGEERROR:", e.message.slice(0,140)));
await page.goto(base, { waitUntil:"commit", timeout:40000 });
await page.locator(".sidebar nav button").first().waitFor({ state:"visible", timeout:25000 });
await page.waitForTimeout(1500);
await page.locator(".sidebar nav > .nav-item-8").click({ force:true });
await page.waitForTimeout(2500);
await page.screenshot({ path: "../docs/redesign/local-shots/people-1440.png" });
console.log(await page.evaluate(() => {
  const norm = v => (v||"").replace(/\s+/g," ").trim();
  return JSON.stringify({
    h1: norm(document.querySelector(".content h1")?.textContent),
    gridCards: document.querySelectorAll(".people-grid > article").length,
    cardTexts: [...document.querySelectorAll(".people-grid > article")].map(a=>norm(a.textContent).slice(0,30)),
    hasNotePanel: Boolean(document.querySelector(".people-note-panel")),
  }, null, 1);
}));
await browser.close();
