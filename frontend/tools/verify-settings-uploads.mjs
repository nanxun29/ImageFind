/*
 * 设置与上传中心的手机验收核对。
 *
 * 计划要求：
 *   - 设置：桌面分类导航与配置并排；手机从分类列表进入独立配置页；
 *   - 上传中心：桌面只保留页面标题处上传入口（隐藏同页全局上传按钮）；
 *     手机只保留顶栏上传入口，新建下载放入更多菜单。
 *
 * 用法：node tools/verify-settings-uploads.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const uploads = [
  { id: "up-1", filename: "movie.mp4", source_id: source.id, status: "transferring", progress: .45, bytes_received: 45, size_bytes: 100, message: "传输到目标库 45%", relative_path: "", chunk_size: 10, total_chunks: 10, received_chunks: [0, 1], can_cancel: true, created_at: "2026-07-28T10:00:00Z" },
];

async function mock(page, theme) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    let body = {};
    if (path === "/status") body = { configured: true, access_mode: "direct" };
    else if (path === "/auth/me") body = { csrf: "t" };
    else if (path === "/sources") body = [source];
    else if (path === "/uploads") body = { items: uploads, status_items: uploads, active_count: 1, failed_count: 0, page: 1, page_size: 10, total: 1, pages: 1 };
    else if (path === "/downloads") body = [];
    else if (path === "/downloads/runtime") body = { available: true, running: false };
    else if (path === "/jobs") body = { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 };
    else if (path === "/models") body = { visual_ready: false, ocr_ready: false, faces_ready: false, pending_videos: 0, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "missing", size_bytes: 0, components: [] }, component_health: {}, sources: {}, installations: {}, pip: { index_url: "https://pypi.tuna.tsinghua.edu.cn/simple", pytorch_index_url: "" }, proxy: { enabled: false, url: "", username: "", has_password: false } };
    else if (path === "/tokens") body = [];
    else if (path === "/storage/usage") body = { disk: { total_bytes: 4e12, used_bytes: 2e12, available_bytes: 2e12 }, app_bytes: 2e10, categories: {} };
    else if (path === "/system/resources") body = { profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } };
    else if (path === "/webdav/config") body = { enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false };
    else if (path === "/backups/status") body = { empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 2e9, max_extract_bytes: 4e9 };
    else if (path === "/backups") body = [];
    else if (path === "/home") body = { video_count: 0, recent: { id: "recent", title: "最近新增", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null };
    else if (["/videos", "/people", "/actors", "/collections", "/series", "/tag-suggestions", "/tag-groups"].includes(path)) body = [];
    else if (path === "/preferences") body = { autoplay: true, mask_covers: false, theme, home_video_columns: 2, upload_paths: {} };
    else if (path === "/profile") body = { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: {} };
    else if (path === "/activity") body = { items: [], unread: 0 };
    await route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });
  });
}

const browser = await chromium.launch();
const out = [];

// 手机：设置两级结构 + 上传中心入口去重
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.getByRole("button", { name: "打开我的菜单" }).click();
  await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: "设置", exact: true }).click();
  await page.waitForTimeout(900);
  const index = await page.evaluate(() => {
    const list = document.querySelector(".mobile-settings-list");
    const items = list ? [...list.querySelectorAll("button")] : [];
    return {
      hash: window.location.hash,
      listVisible: Boolean(list),
      itemCount: items.length,
      labels: items.map(button => button.textContent?.trim()),
      smallestItem: items.length ? Math.min(...items.map(button => Math.round(button.getBoundingClientRect().height))) : null,
      gridVisible: (() => { const grid = document.querySelector(".settings-grid"); return grid ? getComputedStyle(grid).display !== "none" : false })(),
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  await page.locator(".mobile-settings-list > button").first().click();
  await page.waitForTimeout(900);
  const detail = await page.evaluate(() => {
    const visible = [...document.querySelectorAll(".settings-section")].filter(section => getComputedStyle(section).display !== "none" && section.getBoundingClientRect().height > 0);
    return {
      hash: window.location.hash,
      listVisible: Boolean(document.querySelector(".mobile-settings-list")),
      visibleSections: visible.length,
      sectionTitle: visible[0]?.querySelector("h2")?.textContent?.trim() ?? null,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  // 浏览器返回应回到分类列表
  await page.goBack();
  await page.waitForTimeout(900);
  const back = await page.evaluate(() => ({ hash: window.location.hash, listVisible: Boolean(document.querySelector(".mobile-settings-list")) }));
  out.push({ page: "设置", viewport: "390", index, detail, back });
  await page.screenshot({ path: "../docs/redesign/report/settings-index-mobile-390.png" });

  // 上传中心：手机上只有顶栏一个上传入口
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1200);
  await page.getByRole("button", { name: "打开我的菜单" }).click();
  await page.getByRole("dialog", { name: "我的空间" }).getByRole("button", { name: /^上传/, exact: false }).first().click();
  await page.waitForTimeout(1200);
  const uploadsMobile = await page.evaluate(() => {
    const topAction = document.querySelector(".mobile-app .mobile-upload-action");
    const topStatus = document.querySelector(".mobile-app .mobile-upload-status");
    const headingActions = document.querySelector(".transfer-center > .page-heading > .page-heading-actions");
    // 只统计真正的「上传入口」按钮（页头的继续上传），不是描述上传中心的文字链接。
    const headingUpload = document.querySelectorAll(".transfer-center > .page-heading .continue-upload");
    const visibleUpload = [...headingUpload].filter(button => getComputedStyle(button).display !== "none" && button.getBoundingClientRect().width > 0);
    return {
      topUploadEntry: Boolean(topAction || topStatus),
      headingUploadButtons: visibleUpload.length,
      headingUploadPresent: headingUpload.length,
      newDownloadVisible: (() => { const button = [...(headingActions?.querySelectorAll("button") ?? [])].find(item => /新建下载/.test(item.textContent || "")); return button ? getComputedStyle(button).display !== "none" : false })(),
      headingActionsVisible: headingActions ? getComputedStyle(headingActions).display !== "none" : null,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  });
  out.push({ page: "上传中心", viewport: "390", ...uploadsMobile });
  await page.screenshot({ path: "../docs/redesign/report/uploads-mobile-390.png" });
  await context.close();
}

// 桌面：设置仍是并排
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mock(page, "light");
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".sidebar nav > .nav-item-9").click();
  await page.waitForTimeout(900);
  out.push({ page: "设置", viewport: "1440", ...(await page.evaluate(() => {
    const nav = document.querySelector(".settings-segments");
    const grid = document.querySelector(".settings-grid");
    const navBox = nav?.getBoundingClientRect();
    const gridBox = grid?.getBoundingClientRect();
    return {
      hash: window.location.hash,
      indexListRendered: Boolean(document.querySelector(".mobile-settings-list")),
      navVisible: nav ? getComputedStyle(nav).display !== "none" : false,
      sideBySide: navBox && gridBox ? gridBox.left >= navBox.right - 1 : null,
      overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
    };
  })) });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(out, null, 2));
