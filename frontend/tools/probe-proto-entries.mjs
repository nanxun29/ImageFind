/*
 * 找出原型里还没定位到的 6 个弹窗入口的真实选择器/文案。
 * 用法：node tools/probe-proto-entries.mjs
 */
import { chromium } from "playwright";
import path from "node:path";
import { pathToFileURL } from "node:url";

const prototypeDir = path.resolve(
  "C:/Users/nanxun/Documents/dsworkspace/imagefind/imagefind/prototype/web-redesign",
);
const INDEX_URL = pathToFileURL(path.join(prototypeDir, "index.html")).href;

const browser = await chromium.launch();

const dump = async (hash, viewport, note) => {
  const context = await browser.newContext({ viewport, locale: "zh-CN" });
  const page = await context.newPage();
  await page.goto(`${INDEX_URL}${hash}`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(800);
  const info = await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    return {
      buttons: [...document.querySelectorAll("button, a[href]")]
        .filter(el => el.getBoundingClientRect().width > 0)
        .map(el => ({
          text: norm(el.textContent).slice(0, 24),
          action: el.getAttribute("data-action"),
          cls: String(el.className).slice(0, 30),
          title: el.getAttribute("title"),
        })),
      headerActions: [...document.querySelectorAll(".page-actions, .top-actions, .toolbar")].map(el => norm(el.textContent).slice(0, 90)),
    };
  });
  console.log(`\n===== ${note}  ${hash} @${viewport.width} =====`);
  console.log("可见按钮：", JSON.stringify(info.buttons, null, 0).slice(0, 1400));
  await context.close();
};

await dump("#/home", { width: 1440, height: 900 }, "消息与动态 / 所有功能");
await dump("#/home", { width: 390, height: 844 }, "所有功能（手机）");
await dump("#/library", { width: 1440, height: 900 }, "媒体来源相关");
await dump("#/search", { width: 1440, height: 900 }, "以图搜视频");
await dump("#/collection/0", { width: 1440, height: 900 }, "添加到合集");

await browser.close();
