/*
 * 全路由核验：原型文案是否到位、有没有页面错误、有没有横向溢出。
 * 只检查设计 chrome（标题／副标题／区块名）与结构健康度，不检查业务数据。
 *
 * 用法：node tools/verify-all-pages.mjs
 */
import { chromium } from "playwright";

const base = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const EXPECTED = {
  home: { title: "每一帧，都值得珍藏。", subtitle: "欢迎回来，接着看你的世界。" },
  library: { title: "资料库", subtitle: "所有喜欢的影像，都在这里。" },
  search: { title: "找到你记得的那一刻", subtitle: "描述一个画面、一句字幕，或上传一张图片。" },
  collections: { title: "我的合集", subtitle: "为一段旅程，一个主题，留一个专属空间。" },
  tags: { title: "分类与标签", subtitle: "用熟悉的方式，整理你的影像。" },
  actors: { title: "影像中的人", subtitle: "把熟悉的面孔，和相关的记忆连在一起。" },
  uploads: { title: "上传中心", subtitle: "每一次传输，都有清晰的去向。" },
  tasks: { title: "任务中心", subtitle: "让整理在后台发生，把时间留给观看。" },
  settings: { title: "设置", subtitle: "把复杂的事安顿好，安心享受影像。" },
};

const MOBILE_ENTRY = {
  library: "资料库", search: "搜索", collections: "合集", tags: "分类标签",
  actors: "人物", uploads: "上传中心", tasks: "任务中心", settings: "设置",
};

const video = i => ({
  id: `v${i}`, source_id: "s1", display_name: `示例-${i}.mp4`, title: `示例影片 ${i}`,
  source_key: `k${i}`, source_name: "私有影片", source_kind: "local", source_driver: "local",
  size_bytes: 2e9, duration_ms: 2_532_000, width: 3840, height: 2160, status: "indexed", available: true,
  actors: [], tags: [], tag_items: [], liked: false, favorited: false, progress_ms: 600_000, completed: false,
  playback_url: "/x", download_url: "/y", thumbnail_url: null,
});

async function mock(page) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const json = body => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
    if (path === "/status") return json({ configured: true, access_mode: "direct" });
    if (path === "/auth/me") return json({ csrf: "t" });
    if (path === "/sources") return json([{ id: "s1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/m", writable: true } }]);
    if (path === "/videos") return json([video(1), video(2), video(3), video(4)]);
    if (path === "/home") return json({
      video_count: 4,
      recent: { id: "recent", title: "最近新增", total: 4, items: [video(1), video(2), video(3), video(4)] },
      collections: { total: 1, items: [{ id: "c1", name: "示例合集", description: "按顺序观看", video_count: 3, duration_ms: 4e7, thumbnail_url: null }] },
      categories: [], people: [], unorganized: null,
    });
    if (path === "/collections") return json([{ id: "c1", name: "示例合集", description: "按顺序观看", video_count: 3, duration_ms: 4e7, thumbnail_url: null }]);
    if (path === "/tag-groups") return json([]);
    if (path === "/actors" || path === "/people" || path === "/tag-suggestions") return json([]);
    if (path === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 2e10, categories: {} });
    if (path === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} });
    if (path === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
    if (path === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
    if (path === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
    if (path === "/backups" || path === "/tokens") return json([]);
    if (path === "/jobs") return json({ items: [], page: 1, page_size: 20, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
    if (path === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 20, total: 0, pages: 1 });
    if (path === "/downloads/runtime") return json({ available: true, running: false });
    if (path === "/downloads") return json([]);
    if (path === "/activity") return json({ items: [], unread: 0 });
    if (path === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } });
    if (path === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
    if (path === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
    return json([]);
  });
}

const browser = await chromium.launch();
const results = [];

for (const viewport of [{ name: "1440", width: 1440, height: 900 }, { name: "390", width: 390, height: 844 }]) {
  const context = await browser.newContext({ viewport: { width: viewport.width, height: viewport.height }, locale: "zh-CN" });
  const page = await context.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message.slice(0, 90)));
  await mock(page);

  for (const [key, expected] of Object.entries(EXPECTED)) {
    errors.length = 0;
    await page.goto(base, { waitUntil: "domcontentloaded" });
    await page.waitForTimeout(1200);

    /**
     * 导航到目标页，并等到「目标标题出现」。用轮询而不是标志位：
     * 菜单点击是异步的，固定等待会读到上一页的页头（这正是先前误报的原因）。
     */
    const waitForTitle = () =>
      page
        .waitForFunction(
          title => {
            const head = document.querySelector(
              ".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading",
            );
            return (head?.querySelector("h1")?.textContent || "").trim() === title;
          },
          expected.title,
          { timeout: 10000 },
        )
        .catch(() => {});

    if (key === "home") {
      await page.waitForTimeout(400);
    } else if (viewport.width > 720) {
      const item = page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: MOBILE_ENTRY[key] }).first();
      await item.click({ force: true }).catch(() => {});
    } else if (key === "search") {
      // 手机没有「搜索」菜单项：入口是顶栏放大镜。
      await page.locator(".mobile-top-icon").first().click().catch(() => {});
    } else {
      const trigger = page.getByRole("button", { name: "打开我的菜单" });
      if (await trigger.isVisible().catch(() => false)) {
        await trigger.click();
        const sheet = page.getByRole("dialog", { name: "我的空间" });
        await sheet.waitFor({ state: "visible", timeout: 8000 }).catch(() => {});
        const item = sheet.getByRole("button", { name: new RegExp(MOBILE_ENTRY[key]) }).first();
        await item.click().catch(() => {});
      } else {
        // 搜索页的顶栏是搜索表单，没有头像按钮：先按返回回到主外壳。
        await page.locator(".mobile-back, .page-back").first().click().catch(() => {});
        await page.waitForTimeout(800);
        await trigger.click().catch(() => {});
        const sheet = page.getByRole("dialog", { name: "我的空间" });
        await sheet.waitFor({ state: "visible", timeout: 6000 }).catch(() => {});
        await sheet.getByRole("button", { name: new RegExp(MOBILE_ENTRY[key]) }).first().click().catch(() => {});
      }
    }
    await waitForTitle();
    await page.waitForTimeout(700);

    const probe = await page.evaluate(() => {
      const norm = v => (v || "").replace(/\s+/g, " ").trim();
      const head = document.querySelector(".content .page-heading, .content .page-head, .content .browser-heading, .content .search-heading, .content .settings-page > header");
      const h1 = head?.querySelector("h1");
      const ps = head ? [...head.querySelectorAll("p")].filter(p => !p.classList.contains("eyebrow")) : [];
      return {
        title: h1 ? norm(h1.textContent) : null,
        subtitle: ps.length ? norm(ps[0].textContent) : null,
        h1Count: document.querySelectorAll(".content h1").length,
        pageClass: document.querySelector(".content > .page")?.className ?? null,
        sectionTitles: [...document.querySelectorAll(".content h2")].map(n => norm(n.textContent).slice(0, 30)).slice(0, 8),
        overflowX: document.documentElement.scrollWidth > innerWidth + 1,
      };
    });

    results.push({
      viewport: viewport.name,
      key,
      titleOk: probe.title === expected.title,
      subtitleOk: probe.subtitle === expected.subtitle,
      title: probe.title,
      subtitle: probe.subtitle,
      expectedSubtitle: expected.subtitle,
      overflowX: probe.overflowX,
      errors: [...new Set(errors)],
      debug: `${probe.pageClass ?? "-"} | h1=${probe.h1Count} | ${JSON.stringify(probe.sectionTitles)}`,
    });
  }
  await context.close();
}

console.log("视口   路由        标题  副标题  溢出  页面错误");
console.log("-".repeat(74));
for (const r of results) {
  console.log(
    `${r.viewport.padEnd(6)} ${r.key.padEnd(11)} ${(r.titleOk ? "是" : "否").padEnd(5)} ${(r.subtitleOk ? "是" : "否").padEnd(6)} ${(r.overflowX ? "有" : "无").padEnd(5)} ${r.errors.length ? r.errors.join(" | ") : "无"}`,
  );
}
const bad = results.filter(r => !r.titleOk || !r.subtitleOk);
const overflow = results.filter(r => r.overflowX);
const withErrors = results.filter(r => r.errors.length);
console.log(`\n合计 ${results.length} 项；文案不一致 ${bad.length}；横向溢出 ${overflow.length}；有页面错误 ${withErrors.length}`);
for (const r of bad) {
  console.log(`  文案 ${r.viewport}/${r.key}: 标题「${r.title ?? "(无)"}」副标题「${r.subtitle ?? "(无)"}」期望副标题「${r.expectedSubtitle}」`);
}
for (const r of withErrors) {
  console.log(`  错误 ${r.viewport}/${r.key}: ${r.errors.join(" | ")}`);
}
await browser.close();
