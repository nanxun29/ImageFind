/*
 * 模拟真人操作：手机端在首页点头像 → 逐个点菜单项，记录每一项是否真的打开了。
 * 每次操作后都回到首页重新开始，避免状态污染。
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD="..."; node tools/probe-mobile-menu-clicks.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://192.168.5.100:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;
if (!password) { console.error("缺少密码"); process.exit(1) }

const ITEMS = ["资料库", "合集", "观看记录", "我的收藏", "上传中心", "任务中心", "分类标签", "人物", "设置"];

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 390, height: 844 }, locale: "zh-CN" });
const login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false } });
if (!login.ok()) { console.log("登录失败", login.status()); process.exit(1) }
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 160)));

const rows = [];
for (const item of ITEMS) {
  await page.goto(`${base}/`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(2500);

  const record = { item, openedMenu: false, clicked: false, landed: null, empty: null, error: null };
  try {
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 10000 });
    await page.getByRole("dialog", { name: "我的空间" }).waitFor({ state: "visible", timeout: 10000 });
    record.openedMenu = true;
  } catch (e) {
    record.error = "打开菜单失败: " + String(e).split("\n")[0].slice(0, 80);
    rows.push(record);
    continue;
  }
  try {
    await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: item, exact: true }).first().click({ timeout: 10000 });
    record.clicked = true;
  } catch (e) {
    record.error = "点菜单项失败: " + String(e).split("\n")[0].slice(0, 80);
    rows.push(record);
    continue;
  }
  await page.waitForTimeout(2500);
  const state = await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    const pageEl = document.querySelector(".content > .page");
    const head = document.querySelector(".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading, .content .profile-hero");
    const h1 = head?.querySelector("h1") ?? document.querySelector(".content h1");
    const empty = document.querySelector(".content .empty, .content .empty-state");
    return {
      page: pageEl?.className?.replace("page ", "") ?? null,
      h1: h1 ? norm(h1.textContent).slice(0, 24) : null,
      headFound: Boolean(head),
      empty: empty ? norm(empty.querySelector("h3,h2")?.textContent).slice(0, 24) : null,
      textLen: (document.querySelector(".content")?.textContent || "").trim().length,
      backVisible: Boolean(document.querySelector(".mobile-back")),
    };
  });
  Object.assign(record, { landed: state.page, h1: state.h1, headFound: state.headFound, empty: state.empty, textLen: state.textLen, backVisible: state.backVisible });
  rows.push(record);
}

await browser.close();

console.log("菜单项      开菜单  点击  落地页面                h1                      空态                页头  返回键  字数");
console.log("-".repeat(126));
for (const r of rows) {
  console.log(
    `${r.item.padEnd(11)} ${(r.openedMenu ? "是" : "否").padEnd(7)} ${(r.clicked ? "是" : "否").padEnd(5)} ${String(r.landed ?? "-").padEnd(22)} ${String(r.h1 ?? "-").padEnd(23)} ${String(r.empty ?? "-").padEnd(19)} ${(r.headFound ? "有" : "无").padEnd(5)} ${(r.backVisible ? "有" : "无").padEnd(6)} ${r.textLen ?? "-"}`,
  );
}
console.log();
for (const r of rows.filter(x => x.error)) console.log(`!! ${r.item}: ${r.error}`);
for (const r of rows.filter(x => !x.error && (x.h1 === "找到你记得的那一刻" || x.textLen < 100))) {
  console.log(`?? ${r.item}: 落到了 ${r.landed} / h1=${r.h1} / 字数=${r.textLen}（可疑）`);
}
