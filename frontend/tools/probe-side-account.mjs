/*
 * 查桌面侧栏底部「个人中心」为什么点不动：位置、可见性、中心点命中谁。
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-side-account.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少密码"); process.exit(1) }

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
if (!login.ok()) { console.log("登录失败", login.status()); process.exit(1) }
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 160)));

await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(3000);

console.log(JSON.stringify(await page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const info = el => {
    if (!el) return null;
    const b = el.getBoundingClientRect();
    const cs = getComputedStyle(el);
    const cx = b.x + b.width / 2, cy = b.y + b.height / 2;
    const hit = document.elementFromPoint(cx, cy);
    return {
      tag: el.tagName,
      cls: String(el.className).slice(0, 50),
      text: norm(el.textContent).slice(0, 40),
      box: { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height) },
      inViewport: b.top >= 0 && b.bottom <= innerHeight && b.left >= 0 && b.right <= innerWidth,
      display: cs.display,
      visibility: cs.visibility,
      overflow: cs.overflow,
      hitAtCenter: hit ? `${hit.tagName}.${String(hit.className).slice(0, 34)}` : null,
      hitsSelf: hit ? (el === hit || el.contains(hit)) : null,
    };
  };
  const sidebar = document.querySelector(".sidebar");
  return {
    viewport: { w: innerWidth, h: innerHeight },
    sidebar: info(sidebar),
    sidebarScrollHeight: sidebar?.scrollHeight,
    sidebarClientHeight: sidebar?.clientHeight,
    sideAccount: info(document.querySelector(".side-account")),
    accountButton: info(document.querySelector(".side-account button, .sidebar .account, .sidebar .avatar")),
    sideFooter: info(document.querySelector(".side-footer")),
    sidebarBottom: info(document.querySelector(".sidebar-bottom")),
    allSidebarButtons: [...document.querySelectorAll(".sidebar button")].map(b => ({
      text: norm(b.textContent).slice(0, 26),
      aria: b.getAttribute("aria-label"),
      box: (() => { const r = b.getBoundingClientRect(); return { y: Math.round(r.y), h: Math.round(r.height) } })(),
    })),
  };
}), null, 2));
await page.screenshot({ path: "../docs/redesign/report/compare/live-desktop-sidebar.png", clip: { x: 0, y: 0, width: 240, height: 900 } });
await browser.close();
