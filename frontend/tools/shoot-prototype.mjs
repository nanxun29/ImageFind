/*
 * 截取设计原型在 1920×1080 下的桌面首页，用于与线上实现逐块对比。
 * 用法：node tools/shoot-prototype.mjs
 */
import { chromium } from "playwright";
import path from "node:path";
import { pathToFileURL } from "node:url";

const prototype = path.resolve(
  process.env.PROTOTYPE_DIR ||
    "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);

const browser = await chromium.launch();
const context = await browser.newContext({
  viewport: { width: 1920, height: 1080 },
  colorScheme: "light",
  locale: "zh-CN",
});
const page = await context.newPage();
page.on("pageerror", error => console.log("PAGEERROR:", error.message));

await page.goto(pathToFileURL(path.join(prototype, "index.html")).href, {
  waitUntil: "domcontentloaded",
});
await page.waitForTimeout(2500);

const report = await page.evaluate(() => {
  const rect = selector => {
    const node = document.querySelector(selector);
    if (!node) return null;
    const box = node.getBoundingClientRect();
    return { x: Math.round(box.x), y: Math.round(box.y), w: Math.round(box.width), h: Math.round(box.height) };
  };
  const text = selector => document.querySelector(selector)?.textContent?.replace(/\s+/g, " ").trim().slice(0, 80) ?? null;
  const all = selector => [...document.querySelectorAll(selector)].map(n => n.textContent?.replace(/\s+/g, " ").trim().slice(0, 40));
  return {
    viewport: { w: innerWidth, h: innerHeight },
    // 外壳候选选择器，原型用哪套就量哪套
    sidebarClasses: [...document.querySelectorAll("aside, nav, .sidebar, .rail, .side")].map(n => n.className).slice(0, 10),
    topbarClasses: [...document.querySelectorAll("header, .topbar")].map(n => n.className).slice(0, 6),
    h1: text("h1"),
    sectionTitles: all("h2").slice(0, 12),
    navItems: all("aside a, aside button, .sidebar a, .sidebar button").slice(0, 24),
    groupLabels: all(".nav-group-label, .group-label, aside p, .sidebar p").slice(0, 12),
    searchPlaceholder: document.querySelector("input")?.getAttribute("placeholder") ?? null,
    // 尝试量几个通用容器
    asideFirst: rect("aside"),
    headerFirst: rect("header"),
    mainFirst: rect("main"),
    overflowX: document.documentElement.scrollWidth > innerWidth + 1,
  };
});

console.log(JSON.stringify(report, null, 2));
await page.screenshot({ path: "../docs/redesign/report/prototype-1920.png" });
console.log("截图: docs/redesign/report/prototype-1920.png");
await browser.close();
