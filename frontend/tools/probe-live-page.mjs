/*
 * 快速核对线上某个页面的页头结构，避免审计里出现"整行空"的假象。
 * 用法：node tools/probe-live-page.mjs library
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
const wanted = process.argv[2] || "library";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, {
  data: { password, remember_device: false },
});
if (!login.ok()) throw new Error(`登录失败 ${login.status()}`);
const page = await context.newPage();
await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(2000);

// 列出侧栏可点项及 href，便于确认导航方式
const items = await page.evaluate(() =>
  [...document.querySelectorAll(".sidebar nav button, .sidebar nav a")].map(n => ({
    text: (n.getAttribute("aria-label") || n.textContent || "").replace(/\s+/g, " ").trim().slice(0, 40),
    href: n.getAttribute("href"),
    cls: String(n.className).slice(0, 40),
  })),
);
console.log("侧栏项:", JSON.stringify(items, null, 1));

const target = items.find(i => i.text.includes(wanted));
if (target?.href) {
  await page.goto(`${base}/${target.href.replace(/^\//, "")}`, { waitUntil: "domcontentloaded" });
} else {
  await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: wanted }).first().click({ force: true });
}
await page.waitForTimeout(2200);

console.log(
  "\n页面:",
  JSON.stringify(
    await page.evaluate(() => {
      const norm = v => (v || "").replace(/\s+/g, " ").trim();
      const heads = [...document.querySelectorAll("h1, h2")].map(n => n.tagName + ":" + norm(n.textContent).slice(0, 50));
      // 只取内容区的 h1：侧栏品牌也叫 h1，必须排除 `.sidebar` / `aside`
      const scoped = document.querySelector("main .page h1, .content .page h1, main h1");
      const head = document.querySelector("main .page-heading, .content .page-heading, main .page-head, .content .page-head");
      return {
        url: location.href,
        scopedH1: scoped ? norm(scoped.textContent) : null,
        headingEls: heads.slice(0, 12),
        headText: head ? norm(head.textContent).slice(0, 140) : null,
        eyebrowEls: [...document.querySelectorAll(".content .eyebrow")].map(n => norm(n.textContent)),
      };
    }),
    null,
    1,
  ),
);
await browser.close();
