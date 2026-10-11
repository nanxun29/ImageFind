/*
 * 检查手机端（390px）首页顶栏：头像按钮是否存在、是否可见、是否可点。
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-mobile-topbar.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
if (!login.ok()) { console.log("登录失败", login.status()); process.exit(1) }
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 160)));

await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(3000);

console.log(JSON.stringify(await page.evaluate(() => {
  const norm = v => (v || "").replace(/\s+/g, " ").trim();
  const box = el => { if (!el) return null; const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height), display: cs.display, visibility: cs.visibility, opacity: cs.opacity, pointerEvents: cs.pointerEvents } };
  const avatar = document.querySelector(".mobile-top-avatar");
  const top = document.querySelector(".mobile-app .mobile-top");
  const topAction = document.querySelector(".mobile-upload-action");
  const topStatus = document.querySelector(".mobile-upload-status");
  return {
    pageClass: document.querySelector(".content > .page")?.className ?? null,
    topbarExists: Boolean(top),
    topbarBox: box(top),
    topbarHTML: top ? top.outerHTML.slice(0, 700) : null,
    avatarBox: box(avatar),
    avatarAria: avatar?.getAttribute("aria-label") ?? null,
    uploadActionBox: box(topAction),
    uploadStatusBox: box(topStatus),
    topIcons: [...document.querySelectorAll(".mobile-top-icon")].map(b => ({ aria: b.getAttribute("aria-label"), box: box(b) })),
    atAvatarCenter: (() => {
      if (!avatar) return null;
      const b = avatar.getBoundingClientRect();
      const el = document.elementFromPoint(b.x + b.width / 2, b.y + b.height / 2);
      return el ? `${el.tagName}.${String(el.className).slice(0, 40)}` : null;
    })(),
    h1sInTop: top ? [...top.querySelectorAll("h1")].map(n => norm(n.textContent)) : [],
  };
}), null, 2));
await page.screenshot({ path: "../docs/redesign/report/live-mobile-home.png" });
await browser.close();
