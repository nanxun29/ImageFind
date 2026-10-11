/*
 * 一次性测准手机底栏到底是什么。
 *
 * 背景：我先前的结论互相矛盾 —— 代码里侧栏是 `{!isMobile && <aside>}`（桌面专属），
 * 但 CSS 里有一整套手机底栏样式，用户也确认手机上底栏可用。
 * 矛盾的原因是我只查了 `aside.sidebar` 一个选择器就下了判断。
 * 这里把候选容器全部列出来，不再靠单一选择器推断。
 *
 * 用法：node tools/probe-bottomnav.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 160)));

await page.route("**/api/v1/**", async route => {
  const url = new URL(route.request().url());
  const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
  const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
  if (p === "/status") return json({ configured: true, access_mode: "direct" });
  if (p === "/auth/me") return json({ csrf: "t" });
  if (p === "/home") return json({ video_count: 0, recent: { id: "r", title: "x", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null });
  if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
  if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
  if (p === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
  if (p === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 0, pages: 1 });
  if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 0, categories: {} });
  if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
  return json([]);
});

for (const target of [{ key: "home", go: null }, { key: "library", go: "资料库" }, { key: "search", go: "searchIcon" }]) {
  await page.goto(base, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1800);
  if (target.go === "searchIcon") {
    await page.locator(".mobile-top-icon").first().click({ timeout: 8000 }).catch(() => {});
  } else if (target.go) {
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 8000 }).catch(() => {});
    const sheet = page.getByRole("dialog", { name: "我的空间" });
    await sheet.waitFor({ state: "visible", timeout: 8000 }).catch(() => {});
    await sheet.getByRole("button", { name: target.go, exact: true }).first().click({ timeout: 8000 }).catch(() => {});
    await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
  }
  await page.waitForTimeout(1800);

  console.log(`\n======== ${target.key} (390px) ========`);
  console.log(await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    const vis = el => { const b = el.getBoundingClientRect(); const cs = getComputedStyle(el); return b.width > 0 && b.height > 0 && cs.display !== "none" && cs.visibility !== "hidden" };
    const describe = el => ({
      tag: el.tagName,
      cls: String(el.className).slice(0, 36),
      text: norm(el.textContent).slice(0, 16),
      aria: el.getAttribute("aria-label"),
      visible: vis(el),
      box: (b => ({ w: Math.round(b.width), h: Math.round(b.height), y: Math.round(b.y) }))(el.getBoundingClientRect()),
    });
    const containers = [...document.querySelectorAll("aside, .sidebar, .primary-nav, .mobile-top, .mobile-channels")].map(el => ({
      ...describe(el),
      directButtons: [...el.querySelectorAll(":scope > button, :scope > nav > button")].map(describe),
    }));
    return JSON.stringify({
      sidebarCount: document.querySelectorAll(".sidebar").length,
      asideCount: document.querySelectorAll("aside").length,
      containers,
      uploadEntries: [...document.querySelectorAll("[class*=upload]")].filter(vis).map(el => ({ cls: String(el.className).slice(0, 36), text: norm(el.textContent).slice(0, 14) })).slice(0, 6),
    }, null, 1);
  }));
}

await browser.close();
