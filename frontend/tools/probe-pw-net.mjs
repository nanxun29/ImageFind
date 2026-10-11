import { chromium } from "playwright";
const base = "http://192.168.5.100:8765";
for (const label of ["默认", "direct://", "绕过代理参数"]) {
  const opts = label === "direct://" ? { proxy: { server: "direct://" } } : {};
  const browser = await chromium.launch(label === "绕过代理参数" ? { args: ["--no-proxy-server"] } : {});
  const ctx = await browser.newContext({ viewport:{width:1440,height:900}, locale:"zh-CN", ...opts });
  const page = await ctx.newPage();
  const failures = [];
  page.on("requestfailed", r => failures.push(`${r.failure()?.errorText} ${r.url().slice(0,60)}`));
  try {
    const resp = await page.goto(base, { waitUntil:"domcontentloaded", timeout: 20000 });
    console.log(`[${label}] HTTP ${resp?.status()}  h1=${await page.evaluate(()=>document.querySelector("h1")?.textContent?.trim().slice(0,20))}`);
  } catch (e) {
    console.log(`[${label}] 失败: ${String(e).split("\n")[0].slice(0,90)}`);
  }
  if (failures.length) console.log(`   请求失败 ${failures.length}:`, failures.slice(0,3).join(" | "));
  await browser.close();
}
