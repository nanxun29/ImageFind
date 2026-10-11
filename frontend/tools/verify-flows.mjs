/*
 * 五类主流程端到端核对。
 *
 * 对应实施计划的验收要求：
 *   1. 浏览 → 真实播放
 *   2. 文字搜索 → 命中定位（含图片搜索与命中类型筛选）
 *   3. 上传 → 进度 → 完成
 *   4. 失败任务 → 恢复
 *   5. 设置分类 → 保存
 * 并附带验证：收藏、批量管理、合集编辑、浏览器返回。
 *
 * 说明：这里用请求拦截提供隔离测试数据，验证的是前端与真实接口的契约
 * （请求形状、状态流转、界面反馈）；真实媒体解码与真实 NAS 传输不在本脚本范围内，
 * 已在 verification.md 的「未验证的环境能力」中单列。
 *
 * 用法：node tools/verify-flows.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

const source = { id: "source-1", kind: "local", name: "私有影片", status: "idle", enabled: true, config: { path: "/media/private", writable: true } };
const video = {
  id: "video-0", source_id: source.id, display_name: "PRIVATE-001.mp4", title: "示例影片：已整理的私人收藏",
  source_key: "collection/PRIVATE-001.mp4", source_name: source.name, source_kind: "local", source_driver: "local",
  size_bytes: 2_000_000_000, duration_ms: 5_400_000, width: 3840, height: 2160, status: "indexed", available: true,
  catalog_code: "PRIVATE-001", studio: "本地收藏", series: "示例系列", description: "示例简介",
  actors: ["示例演员"], tags: ["卧室"], tag_items: [{ id: "tag-1", name: "卧室", group_id: "group-1", group_name: "场景", selection_mode: "multi" }],
  liked: false, favorited: false, progress_ms: 900_000, completed: false,
  thumbnail_url: null, playback_url: `/api/v1/videos/video-0/stream`, download_url: `/api/v1/videos/video-0/download`,
};

/** 请求日志：用于断言「界面反馈确实来自真实接口调用」。 */
const log = { search: [], uploads: [], uploadChunks: [], preferences: [], videoState: [], collections: [], restore: [], retry: 0 };

async function mock(page, state) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const method = route.request().method();
    const json = body => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(body) });

    // ---- 流程 1：浏览 → 播放 ----
    if (path === "/status") return json({ configured: true, access_mode: "direct" });
    if (path === "/auth/me") return json({ csrf: "t" });
    if (path === "/sources") return json([source]);
    if (path === "/videos") return json([video]);
    if (path === "/home") return json({ video_count: 1, recent: { id: "recent", title: "最近新增", total: 1, items: [video] }, collections: { total: 1, items: [{ id: "collection-1", name: "示例合集", description: "按顺序观看", video_count: 1, duration_ms: video.duration_ms }] }, categories: [], people: [], unorganized: null });
    if (/^\/videos\/[^/]+\/markers$/.test(path)) return json([]);
    if (/^\/videos\/[^/]+\/state$/.test(path)) {
      if (method !== "GET") log.videoState.push(route.request().postDataJSON());
      return json({ id: video.id, liked: true, favorited: true, progress_ms: 900_000 });
    }
    if (/^\/videos\/[^/]+\/progress$/.test(path)) return json({ ok: true });

    // ---- 流程 2：搜索 ----
    if (path === "/search") {
      log.search.push({ query: url.searchParams.toString(), body: method === "GET" ? null : route.request().postDataJSON() });
      return json({ items: [{
        frame_id: "frame-a", video_id: video.id, display_name: video.display_name, source_name: source.name, source_kind: "local",
        timestamp_ms: 754_000, segment_start_ms: 754_000, segment_end_ms: 772_000, thumbnail_url: "", playback_url: video.playback_url,
        score: 0.96, match_sources: ["semantic", "subtitle"], catalog_code: "PRIVATE-001",
        match_details: [{ type: "subtitle", text: "雪线以上没有树。", start_ms: 754_000, end_ms: 772_000 }],
      }], next_cursor: null, total_candidates: 1 });
    }
    if (path === "/query-images") { log.search.push({ image: true }); return json({ id: "query-image" }); }

    // ---- 流程 3/4：上传与任务 ----
    if (path === "/uploads" && method === "POST") {
      log.uploads.push(route.request().postDataJSON());
      return json({ id: "upload-1", filename: "voice.mp4", source_id: source.id, status: "receiving", progress: 0, bytes_received: 0, size_bytes: 5, relative_path: "", chunk_size: 5, total_chunks: 1, received_chunks: [], can_cancel: true });
    }
    if (/^\/uploads\/[^/]+\/chunks\//.test(path)) { log.uploadChunks.push(path); return json({ ok: true }); }
    if (/^\/uploads\/[^/]+\/complete$/.test(path)) return json({ id: "upload-1", status: "indexing", progress: 1 });
    if (path === "/uploads") return json({ items: state.uploads, status_items: state.uploads, active_count: state.uploads.filter(u => !["completed", "failed", "cancelled"].includes(u.status)).length, failed_count: state.uploads.filter(u => u.status === "failed").length, page: 1, page_size: 10, total: state.uploads.length, pages: 1 });
    if (/^\/uploads\/[^/]+\/retry$/.test(path)) { state.retried = true; log.retry = (log.retry ?? 0) + 1; return json({ ok: true }); }
    if (/^\/uploads\/[^/]+\/cancel$/.test(path)) return json({ ok: true });

    // ---- 流程 5：设置 ----
    if (path === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 0, likes: 0, history: 1, continue_watching: 1 } });
    if (path === "/activity") return json({ items: [], unread: 0 });
    if (path === "/jobs") return json({ items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 });
    if (path === "/downloads/runtime") return json({ available: true, running: false });
    if (path === "/tag-groups") return json([{ id: "group-1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 1, video_count: 1, tags: [{ id: "tag-1", group_id: "group-1", group_name: "场景", selection_mode: "multi", name: "卧室", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: .28, match_terms: [], video_count: 1 }] }]);
    if (path === "/people" || path === "/actors" || path === "/downloads" || path === "/series") return json([]);
    if (/^\/tags/.test(path)) return json({ ok: true });
    if (/^\/tag-suggestions/.test(path)) return json([]);
    if (path === "/preferences") {
      if (method === "PATCH") log.preferences.push(route.request().postDataJSON());
      return json({ autoplay: state.autoplay, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} });
    }
    if (path === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "missing", size_bytes: 0, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
    // 设置里的资源面板与存储面板都需要对象；给数组会让渲染抛错。
    if (path === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 5, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } });
    if (path === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 2e12, available_bytes: 2e12 }, app_bytes: 2e10, categories: {} });
    if (path === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
    if (path === "/tokens") return json([]);
    if (path === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
    if (path === "/backups") return json([]);

    // ---- 附带：合集编辑 / 回收站 ----
    if (/^\/collections/.test(path)) { if (method !== "GET") log.collections.push({ method, path, body: route.request().postDataJSON?.() ?? null }); return json([]); }
    if (/^\/trash/.test(path)) { if (method !== "GET") log.restore.push({ method, path }); return json([]); }

    return json([]);
  });
}

/** 逐步执行并记录：单步失败不终止整轮，错误会进入 steps 里。 */
async function step(name, action) {
  try {
    const value = await action();
    return { step: name, ok: true, ...(value && typeof value === "object" ? value : { value }) };
  } catch (error) {
    return { step: name, ok: false, error: String(error).split("\n")[0].slice(0, 200) };
  }
}

const browser = await chromium.launch();
const results = [];

async function openApp(page, theme = "light") {
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1400);
}

async function gotoViaAccount(page, label) {
  await page.getByRole("button", { name: "打开我的菜单" }).click();
  const sheet = page.getByRole("dialog", { name: "我的空间" });
  await sheet.waitFor({ state: "visible", timeout: 8000 });
  await sheet.getByRole("button", { name: label, exact: true }).click();
  // 必须等浮层真正卸载：它还挂着时遮罩会吃掉后续点击，导致「点了但没反应」的假失败。
  await sheet.waitFor({ state: "detached", timeout: 8000 }).catch(() => {});
  await page.waitForTimeout(800);
}

// ============ 手机：五类主流程 ============
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  const state = { uploads: [], autoplay: true, retried: false };
  await mock(page, state);
  await openApp(page);

  // 流程 1：浏览 → 播放 → 进度保存 → 收藏
  const browse = await page.evaluate(() => ({ cards: document.querySelectorAll(".mobile-home-grid .video-card").length }));
  await page.locator(".mobile-home-grid .video-card").first().click();
  await page.waitForTimeout(1400);
  const playback = await page.evaluate(() => ({
    playerVisible: Boolean(document.querySelector(".player-stage")),
    videoElement: Boolean(document.querySelector("video")),
    progressInput: Boolean(document.querySelector('.player-progress')),
  }));
  const favButton = page.locator(".player-actions").getByRole("button", { name: /收藏/ });
  await favButton.click({ force: true });
  await page.waitForTimeout(600);
  results.push({ flow: "1 浏览→播放", viewport: "390", browse, playback, favoriteRequests: log.videoState.length });

  // 流程 2：文字搜索 → 命中定位；图片搜索；命中类型筛选
  await page.goBack();
  await page.waitForTimeout(800);
  await page.locator(".mobile-app .mobile-top-icon").first().click();
  await page.waitForTimeout(600);
  await page.locator('.mobile-app .mobile-top-search input:not([type="file"])').fill("雪山");
  await page.getByRole("button", { name: "开始搜索" }).click();
  await page.waitForTimeout(1000);
  const searchHit = await page.evaluate(() => {
    const row = document.querySelector(".mobile-result-row");
    return { rows: document.querySelectorAll(".mobile-result-row").length, primaryHit: row?.querySelector(".mobile-result-hit b")?.textContent ?? null, times: row?.querySelector(".mobile-result-hit em")?.textContent ?? null };
  });
  await page.locator(".mobile-result-main").first().click();
  await page.waitForTimeout(900);
  const located = await page.evaluate(() => ({ playerVisible: Boolean(document.querySelector(".player-stage")) }));
  results.push({ flow: "2 搜索→命中定位", viewport: "390", searchHit, located, searchRequests: log.search.length });

  // 流程 3：上传 → 进度 → 完成
  await page.goBack();
  await page.waitForTimeout(700);
  results.push(await step("3 上传→进度", async () => {
    await page.locator(".mobile-app .mobile-upload-status, .mobile-app .mobile-upload-action").first().click();
    // 等待对话框真正挂载，再找文件输入（输入框在 .drop-zone 的 label 内部）。
    await page.locator(".dialog").waitFor({ state: "visible", timeout: 15000 });
    const picker = await page.evaluate(() => ({ title: document.querySelector(".dialog h2")?.textContent ?? null, fileInputs: document.querySelectorAll('input[type=file]').length, dropZone: document.querySelectorAll(".drop-zone").length }));
    const fileInput = page.locator(".drop-zone input[type=file]").first();
    const fileInputFound = await fileInput.count() > 0;
    if (fileInputFound) await fileInput.setInputFiles({ name: "voice.mp4", mimeType: "video/mp4", buffer: Buffer.from("voice") });
    await page.waitForTimeout(400);
    const startButton = page.getByRole("button", { name: "开始上传" });
    const enabled = await startButton.isEnabled();
    if (enabled) { await startButton.click(); await page.waitForTimeout(1200); }
    return {
      picker,
      fileInputFound,
      startEnabled: enabled,
      toastText: await page.evaluate(() => document.querySelector(".toast-host")?.textContent?.trim() ?? null),
      uploadRequests: log.uploads.length,
      chunkRequests: log.uploadChunks.length,
      dialogClosed: await page.evaluate(() => !document.querySelector(".dialog")),
    };
  }));

  // 流程 4：失败任务 → 恢复
  state.uploads = [{ id: "upload-failed", filename: "broken.mp4", source_id: source.id, status: "failed", progress: .2, bytes_received: 20, size_bytes: 100, error: "目标目录不可写", relative_path: "", chunk_size: 10, total_chunks: 10, received_chunks: [0], can_retry: true, can_discard: true, created_at: "2026-07-28T10:00:00Z" }];
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1200);
  await gotoViaAccount(page, "上传中心");
  await page.waitForTimeout(1200);
  const failedVisible = await page.evaluate(() => ({ rows: document.querySelectorAll(".transfer-row").length, failedChip: document.querySelector(".cell-status .chip")?.textContent?.trim() ?? null, rowText: document.querySelector(".transfer-row")?.textContent?.replace(/\s+/g, " ").trim().slice(0, 120) ?? null, actionLabels: [...document.querySelectorAll(".transfer-row .cell-actions button, .transfer-row button")].map(b => b.getAttribute("aria-label") ?? b.textContent?.trim()).filter(Boolean) }));
  // 失败行的重试按钮可见文案是「重试」，但可访问名称是「重新入库 <文件名>」，
  // 因此按 aria-label 前缀定位，避免命中页头的「重试全部失败」。
  const retry = page.locator('.transfer-row .cell-actions button[aria-label^="重新入库"]').first();
  const hasRetry = await retry.count();
  if (hasRetry) { await retry.click(); await page.waitForTimeout(900); }  results.push({ flow: "4 失败→恢复", viewport: "390", failedVisible, retryButton: hasRetry > 0, retryRequests: log.retry ?? 0 });

  // 流程 5：设置分类 → 保存
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1200);
  await gotoViaAccount(page, "设置");
  const settingsIndex = await page.evaluate(() => ({ list: document.querySelectorAll(".mobile-settings-list > button").length }));
  // 设置分区已按原型重组为 外观 / AI 识别 / 网络 / 存储 / 备份与安全 / 资源；
  // 「自动播放下一部」属于个人偏好，现在在「外观」分区下。
  await page.locator(".mobile-settings-list > button", { hasText: "外观" }).first().click();
  // 点完分类只改了 hash 与 state，DOM 换到配置区需要一次渲染；固定等待会偶发地
  // 还在分类列表上取样（.settings-section 全 display:none）。改为等配置区真的出现。
  await page.locator(".settings-grid").waitFor({ state: "visible", timeout: 10000 });
  await page.waitForTimeout(400);
  const autoplaySwitch = page.getByRole("switch", { name: "自动播放下一部" }).first();
  const switchVisible = await autoplaySwitch.count();
  if (switchVisible) { await autoplaySwitch.click(); await page.waitForTimeout(900); }
  const panelInfo = await page.evaluate(() => ({
    visibleSections: [...document.querySelectorAll(".settings-section")].filter(s => getComputedStyle(s).display !== "none" && s.getBoundingClientRect().height > 0).map(s => s.querySelector("h2")?.textContent?.trim() ?? "?"),
    switches: [...document.querySelectorAll('.settings-section [role="switch"], .settings-section .preference-switch')].map(s => s.getAttribute("aria-label") ?? s.textContent?.trim().slice(0, 20)),
  }));
  results.push({ flow: "5 设置→保存", viewport: "390", settingsIndex, switchVisible: switchVisible > 0, panelInfo, preferencePatches: log.preferences.length, lastPatch: log.preferences.at(-1) ?? null });

  // 浏览器返回：设置配置页 → 分类列表
  await page.goBack();
  await page.waitForTimeout(900);
  results.push({ flow: "附：浏览器返回", viewport: "390", ...(await page.evaluate(() => ({ backToList: document.querySelectorAll(".mobile-settings-list > button").length > 0, hash: window.location.hash }))) });

  await context.close();
}

// ============ 桌面：外壳与主流程可用性 ============
{
  const context = await browser.newContext({ viewport: { width: 1440, height: 900 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  const state = { uploads: [], autoplay: true, retried: false };
  await mock(page, state);
  await openApp(page);
  const shell = await page.evaluate(() => ({
    sidebarWidth: Math.round(document.querySelector(".sidebar")?.getBoundingClientRect().width ?? 0),
    topbarHeight: Math.round(document.querySelector(".topbar")?.getBoundingClientRect().height ?? 0),
    homeCards: document.querySelectorAll(".home-rail-track .video-card").length,
  }));
  await page.locator(".home-rail-track .video-card").first().click();
  await page.waitForTimeout(1200);
  const desktopPlayer = await page.evaluate(() => ({
    playerVisible: Boolean(document.querySelector(".player-stage")),
    introFolded: Boolean(document.querySelector(".player-intro-fold")),
    aiPanelVisible: (() => { const p = document.querySelector(".ai-panel"); return p ? getComputedStyle(p).display !== "none" : false })(),
  }));
  results.push({ flow: "桌面外壳与播放", viewport: "1440", shell, desktopPlayer });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(results, null, 2));
