import { chromium } from "playwright";
import { installMock } from "./compare-fixtures.mjs";
const base = "http://127.0.0.1:4173";
const browser = await chromium.launch();
for (const vp of [{w:1440,h:900,dpr:1},{w:1601,h:832,dpr:1},{w:1601,h:832,dpr:1.25},{w:1920,h:1080,dpr:1}]) {
  const ctx = await browser.newContext({ viewport:{width:vp.w,height:vp.h}, deviceScaleFactor:vp.dpr, locale:"zh-CN" });
  const page = await ctx.newPage();
  await installMock(page, { authenticated:true });
  await page.goto(base, { waitUntil:"domcontentloaded" });
  await page.waitForTimeout(2000);
  const s = await page.evaluate(() => ({
    innerWidth: window.innerWidth,
    dpr: window.devicePixelRatio,
    mq720: matchMedia("(max-width: 720px)").matches,
    shell: document.querySelector(".app-shell")?.className?.includes("mobile-app") ? "MOBILE" : "DESKTOP",
    sidebar: document.querySelectorAll(".sidebar").length,
    mobileTop: document.querySelectorAll(".mobile-top").length,
    sidebarBox: (() => { const el=document.querySelector(".sidebar"); if(!el) return null; const b=el.getBoundingClientRect(); return {w:Math.round(b.width),h:Math.round(b.height)} })(),
    h1: document.querySelector(".content h1")?.textContent?.trim().slice(0,20),
  }));
  console.log(`${vp.w}x${vp.h} dpr=${vp.dpr}`.padEnd(24), JSON.stringify(s));
  await ctx.close();
}
await browser.close();

