/*
 * 精确诊断桌面设置页「点了分区但没有任何分区渲染」的缺陷。
 *
 * 输出：
 *   - location.hash（点击前后）
 *   - 每个 .settings-section 的 h2 与 display
 *   - 六个分段按钮的 aria-selected / class
 *   - 反射进 React 的状态线索：URL 与实际渲染的对应关系
 *
 * 用法：$env:IMAGEFIND_LIVE_PASSWORD='...'; $env:LIVE_BASE=http://127.0.0.1:8765; node tools/diag-settings.mjs
 */
import { chromium } from "playwright";

const base = process.env.LIVE_BASE || "http://127.0.0.1:8765";
const password = process.env.IMAGEFIND_LIVE_PASSWORD;

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, locale: "zh-CN" });
let login = null;
for (let i = 1; i <= 4; i++) {
  try { login = await context.request.post(`${base}/api/v1/auth/login`, { data: { password, remember_device: false }, timeout: 20000 }); if (login.ok()) break } catch { /* retry */ }
  await new Promise(r => setTimeout(r, 1500));
}
if (!login?.ok()) { console.log("登录失败"); process.exit(1) }
const page = await context.newPage();
page.on("pageerror", e => console.log("PAGEERROR:", e.message.slice(0, 200)));

const snap = async label => {
  const d = await page.evaluate(() => {
    const norm = v => (v || "").replace(/\s+/g, " ").trim();
    return {
      hash: location.hash,
      pageClass: document.querySelector(".content > .page")?.className ?? null,
      segments: [...document.querySelectorAll(".settings-segments button")].map(b => ({
        text: norm(b.textContent).slice(0, 12),
        cls: String(b.className).slice(0, 20),
        selected: b.getAttribute("aria-selected"),
        pressed: b.getAttribute("aria-pressed"),
      })),
      sections: [...document.querySelectorAll(".settings-section")].map(s => ({
        h2: norm(s.querySelector("h2")?.textContent).slice(0, 18),
        cls: String(s.className).slice(0, 70),
        display: getComputedStyle(s).display,
      })),
    };
  });
  console.log(`\n===== ${label} =====`);
  console.log("hash:", d.hash, " page:", d.pageClass);
  console.log("分段:", JSON.stringify(d.segments));
  console.log("分区 display:");
  for (const s of d.sections) console.log(`   ${s.display.padEnd(6)} ${s.h2.padEnd(20)} ${s.cls}`);
};

await page.goto(base, { waitUntil: "commit", timeout: 40000 });
await page.locator(".sidebar nav button").first().waitFor({ state: "visible", timeout: 25000 }).catch(() => {});
await page.waitForTimeout(1500);
await page.locator(".sidebar nav button").filter({ hasText: "设置" }).first().click({ force: true, timeout: 15000 });
await page.waitForTimeout(2500);
await snap("刚进设置页");

// 逐个点六个分区，每次都记录 hash 与可见分区
const names = ["外观", "AI 识别", "网络", "存储", "备份与安全", "资源"];
for (const name of names) {
  const btn = page.locator(".settings-segments button").filter({ hasText: name }).first();
  try {
    await btn.click({ timeout: 8000 });
  } catch (e) {
    console.log(`\n[${name}] 点击失败: ${String(e).split("\n")[0].slice(0, 90)}`);
    continue;
  }
  await page.waitForTimeout(1200);
  const d = await page.evaluate(() => ({
    hash: location.hash,
    visible: [...document.querySelectorAll(".settings-section")].filter(s => getComputedStyle(s).display !== "none").map(s => (s.querySelector("h2")?.textContent || "").trim()),
    total: document.querySelectorAll(".settings-section").length,
  }));
  console.log(`\n[${name}] hash=${d.hash}  可见分区=${JSON.stringify(d.visible)}  (共 ${d.total} 个分区块)`);
}

await browser.close();
