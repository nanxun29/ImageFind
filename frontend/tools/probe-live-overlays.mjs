import { chromium } from "playwright";
const base = "http://192.168.5.100:8765";
const pw = process.env.IMAGEFIND_LIVE_PASSWORD;
const browser = await chromium.launch();
const ctx = await browser.newContext({ viewport:{width:1440,height:900}, locale:"zh-CN" });
const login = await ctx.request.post(`${base}/api/v1/auth/login`, { data:{ password:pw, remember_device:false } });
console.log("登录:", login.status());
const page = await ctx.newPage();
page.on("pageerror", e=>console.log("PAGEERROR:", e.message.slice(0,120)));
await page.goto(base, { waitUntil:"domcontentloaded" });
await page.waitForTimeout(4000);
console.log(await page.evaluate(() => {
  const q = s => document.querySelectorAll(s).length;
  return JSON.stringify({
    shell: document.querySelector(".app-shell")?.className?.slice(0,90),
    authScreen: q(".auth-card, .login-form"),
    topUpload: q(".top-upload .upload-status"),
    uploadStatus: q(".upload-status"),
    notification: q(".notification-button"),
    avatar: q(".avatar"),
    appearance: q(".appearance-trigger"),
    sidebar: q(".sidebar"),
    navItems: q(".sidebar nav button"),
    h1: document.querySelector(".content h1")?.textContent?.trim().slice(0,20),
  });
}));
await browser.close();
