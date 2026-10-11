/*
 * 登录线上 ImageFind，在 1920×1080 下量外壳几何，并截图。
 * 密码从 IMAGEFIND_LIVE_PASSWORD 读取。
 * 用法：node tools/measure-live-1920.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://192.168.5.100:8765";

const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) {
  console.error("缺少 IMAGEFIND_LIVE_PASSWORD");
  process.exit(1);
}

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1920, height: 1080 },
  colorScheme: "light",
  locale: "zh-CN",
  // 线上是 http 直连，自签证书不影响
  ignoreHTTPSErrors: true,
});
const page = await context.newPage();

// 通过接口登录，拿到 cookie 与 csrf，写入 context
const login = await context.request.post(`${base}/api/v1/auth/login`, {
  data: { password, remember_device: false },
});
console.log("登录 HTTP:", login.status());
if (!login.ok()) {
  console.log("登录失败，响应前 200 字：", (await login.text()).slice(0, 200));
  await browser.close();
  process.exit(1);
}
const { csrf_token: csrf } = await login.json();

await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
await page.waitForTimeout(3000);

// 如果停在登录界面，用页面表单再登一次
if (await page.locator(".auth-shell").count()) {
  console.log("接口 cookie 未生效，改用表单登录…");
  await page.locator(".auth-card input").first().fill(password);
  await page.locator(".auth-card button.primary").click();
  await page.waitForTimeout(4000);
}

const report = await page.evaluate(() => {
  const rect = selector => {
    const node = document.querySelector(selector);
    if (!node) return null;
    const box = node.getBoundingClientRect();
    return { x: Math.round(box.x), y: Math.round(box.y), w: Math.round(box.width), h: Math.round(box.height) };
  };
  const input = document.querySelector(".global-search input");
  return {
    url: location.href,
    authVisible: Boolean(document.querySelector(".auth-shell")),
    viewport: { w: innerWidth, h: innerHeight },
    sidebar: rect(".sidebar"),
    topbar: rect(".topbar"),
    content: rect(".content"),
    page: rect(".content > .page"),
    searchForm: rect(".global-search"),
    searchInput: input ? { x: Math.round(input.getBoundingClientRect().x), w: Math.round(input.getBoundingClientRect().width) } : null,
    navGroups: [...document.querySelectorAll(".nav-section-label")].map(n => n.textContent.trim()),
    navItems: [...document.querySelectorAll(".sidebar nav button")].map(b => (b.getAttribute("aria-label") || b.textContent || "").trim().slice(0, 14)),
    footerSettings: Boolean(document.querySelector(".side-footer-settings")),
    mobileShellCount: document.querySelectorAll(".mobile-app .mobile-top").length,
    cssHref: [...document.querySelectorAll('link[rel=stylesheet]')].map(l => l.getAttribute("href")),
    jsSrc: [...document.querySelectorAll("script[src]")].map(s => s.getAttribute("src")),
    railCards: document.querySelectorAll(".home-rail-track .video-card").length,
    overflowX: document.documentElement.scrollWidth > innerWidth + 1,
  };
});

console.log(JSON.stringify(report, null, 2));
await page.screenshot({ path: "../docs/redesign/report/live-1920.png", fullPage: false });
console.log("截图: docs/redesign/report/live-1920.png");
await browser.close();
