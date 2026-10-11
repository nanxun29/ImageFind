/*
 * 对线上部署逐页体检（修正版）。
 *
 * 关键：每次都从首页重新开始，否则手机端停在搜索页后没有头像按钮，后续步骤全部失败
 * （那是探测方式的问题，不是应用坏了）。
 * 个人中心在桌面走顶栏头像弹出层，不在侧栏。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-live-pages.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少 IMAGEFIND_LIVE_PASSWORD"); process.exit(1) }

const PAGES = [
  { key: "home", label: null },
  { key: "search", label: "搜索", via: "topIcon" },
  { key: "library", label: "资料库" },
  { key: "series", label: "合集" },
  { key: "tags", label: "分类标签" },
  { key: "actors", label: "人物" },
  { key: "uploads", label: "上传中心", menuPattern: /上传/ },
  { key: "tasks", label: "任务中心" },
  { key: "profile", label: "个人中心", via: "avatar" },
  { key: "settings", label: "设置" },
];

const browser = await chromium.launch();
const results = [];

for (const viewport of [{ name: "desktop", width: 1440, height: 900 }, { name: "mobile", width: 390, height: 844 }]) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
  if (!login.ok()) { console.log("登录失败", login.status()); break }
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", e => errors.push(e.message.slice(0, 160)));

  for (const target of PAGES) {
    errors.length = 0;
    // 每次从首页重新开始
    await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(2000);

    let navError = null;
    try {
      if (target.key === "home") {
        /* 已在首页 */
      } else if (target.via === "topIcon") {
        await page.locator(".mobile-top-icon").first().click({ timeout: 8000 });
      } else if (target.via === "avatar") {
        if (viewport.width <= 720) {
          await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 });
          await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: /观看记录|我的收藏/ }).first().click({ timeout: 8000 });
        } else {
          await page.locator(".avatar").click({ timeout: 8000 });
          await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click({ timeout: 8000 });
        }
      } else if (viewport.width <= 720) {
        await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 });
        const sheet = page.getByRole("dialog", { name: "我的空间" });
        await sheet.waitFor({ state: "visible", timeout: 8000 });
        const pattern = target.menuPattern ?? new RegExp(target.label);
        await sheet.getByRole("button", { name: pattern }).first().click({ timeout: 8000 });
        await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
      } else {
        await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: target.label }).first().click({ force: true, timeout: 8000 });
      }
    } catch (e) {
      navError = String(e).split("\n")[0].slice(0, 120);
    }
    await page.waitForTimeout(2200);

    const state = await page.evaluate(() => {
      const norm = v => (v || "").replace(/\s+/g, " ").trim();
      const head = document.querySelector(".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading");
      const h1 = head?.querySelector("h1") ?? document.querySelector(".content h1");
      const empty = document.querySelector(".content .empty, .content .empty-state");
      return {
        pageClass: document.querySelector(".content > .page")?.className ?? null,
        h1: h1 ? norm(h1.textContent).slice(0, 30) : null,
        headVisible: head ? getComputedStyle(head).display !== "none" : false,
        emptyTitle: empty ? norm(empty.querySelector("h3, h2")?.textContent).slice(0, 26) : null,
        textLen: (document.querySelector(".content")?.textContent || "").trim().length,
        overflowX: document.documentElement.scrollWidth - innerWidth,
      };
    });

    results.push({ viewport: viewport.name, key: target.key, navError, ...state, errors: [...new Set(errors)] });
  }
  await context.close();
}

await browser.close();

console.log("视口     页面      打开  页头  h1                      空态                    字数  溢出  错误");
console.log("-".repeat(112));
for (const r of results) {
  console.log(
    `${r.viewport.padEnd(8)} ${r.key.padEnd(9)} ${(r.navError ? "否" : "是").padEnd(5)} ${(r.headVisible ? "是" : "否").padEnd(4)} ${(r.h1 ?? "-").padEnd(22)} ${(r.emptyTitle ?? "-").padEnd(22)} ${String(r.textLen).padEnd(5)} ${String(r.overflowX).padEnd(5)} ${r.errors.length ? r.errors[0] : "无"}`,
  );
}
const bad = results.filter(r => r.navError || r.errors.length || !r.headVisible);
console.log(`\n异常 ${bad.length} / ${results.length}`);
for (const r of bad) {
  console.log(`  ${r.viewport}/${r.key}: nav=${r.navError ?? "-"} page=${r.pageClass} errors=${JSON.stringify(r.errors)}`);
}
