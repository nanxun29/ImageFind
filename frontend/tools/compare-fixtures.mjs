/*
 * 比对工具共享的接口桩与路由表。
 *
 * 为什么独立成模块：`structure-diff.mjs` 与 `visual-diff.mjs` 需要**完全一致**的桩，
 * 否则两侧抽出的结构不可比。早先 structure-diff 自己写了一份把 /auth/me 返回 401 的桩，
 * 结果 12 个路由全渲染成登录页，diff 全是假的 —— 这类错误必须靠共用一份来根除。
 */

/** 一条示例影片。字段形状必须与后端一致，否则页面会崩或退化成空态。 */
export const video = i => ({
  id: `v${i}`, source_id: "s1", display_name: `示例影片-${i}.mp4`, title: `示例影片 ${i}`,
  source_key: `k${i}`, source_name: "本地媒体库", source_kind: "local", source_driver: "local",
  size_bytes: 2_400_000_000, duration_ms: 2_532_000, width: 3840, height: 2160, status: "indexed", available: true,
  actors: [{ id: "a1", name: "示例演员" }], tags: [{ id: "t1", name: "自然" }],
  tag_items: [{ id: "t1", name: "自然", group_id: "g1", group_name: "场景", selection_mode: "multi" }],
  liked: false, favorited: false, progress_ms: 754_000, completed: false,
  playback_url: "/api/v1/videos/v1/stream", download_url: "/api/v1/videos/v1/download",
  thumbnail_url: null, catalog_code: "DEMO-001", studio: "本地收藏", series: "示例系列",
  description: "示例简介，用于并排比对时的版式参照。",
});

/** 路由表：原型 hash、实现侧入口、以及是否需要未登录态。 */
export const ROUTES = [
  { slug: "home", proto: "home", label: null },
  { slug: "library", proto: "library", label: "资料库" },
  { slug: "search", proto: "search", label: "搜索", via: "topIcon" },
  { slug: "collections", proto: "collections", label: "合集" },
  { slug: "tags", proto: "tags", label: "分类标签" },
  { slug: "people", proto: "people", label: "人物" },
  { slug: "uploads", proto: "uploads", label: "上传中心" },
  { slug: "tasks", proto: "tasks", label: "任务中心" },
  { slug: "profile", proto: "profile", label: "观看记录" },
  { slug: "settings", proto: "settings", label: "设置" },
  { slug: "player", proto: "player/v1", label: null, play: true },
  { slug: "login", proto: "login", label: null, auth: false },
];

/**
 * 安装接口桩。
 * @param page Playwright 页面
 * @param options.authenticated 是否已登录（login 路由要传 false）
 */
export async function installMock(page, { authenticated = true } = {}) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const p = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const json = b => route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(b) });
    if (p === "/status") return json({ configured: true, access_mode: "direct" });
    if (p === "/auth/me") return authenticated ? json({ csrf: "t" }) : route.fulfill({ status: 401, contentType: "application/json", body: JSON.stringify({ detail: "unauthorized" }) });
    if (p === "/sources") return json([{ id: "s1", kind: "local", name: "本地媒体库", status: "idle", enabled: true, config: { path: "/vol1/media", writable: true } }]);
    if (p === "/videos") return json([video(1), video(2), video(3)]);
    if (p === "/home") return json({
      video_count: 3,
      recent: { id: "recent", title: "最近新增", total: 3, items: [video(1), video(2), video(3)] },
      collections: { total: 1, items: [{ id: "c1", name: "示例合集", description: "按顺序观看", video_count: 3, duration_ms: 43_200_000, thumbnail_url: null }] },
      categories: [], people: [], unorganized: null,
    });
    if (p === "/collections") return json([{ id: "c1", name: "示例合集", description: "按顺序观看", video_count: 3, duration_ms: 43_200_000, thumbnail_url: null }]);
    if (p === "/tag-groups") return json([{ id: "g1", name: "场景", selection_mode: "multi", sort_order: 0, tag_count: 2, video_count: 3, tags: [
      { id: "t1", group_id: "g1", group_name: "场景", selection_mode: "multi", name: "自然", ai_enabled: true, ai_method: "visual", ai_description: "", ai_threshold: 0.28, match_terms: [], video_count: 2 },
      { id: "t2", group_id: "g1", group_name: "场景", selection_mode: "multi", name: "旅行", ai_enabled: false, ai_method: "visual", ai_description: "", ai_threshold: 0.28, match_terms: [], video_count: 1 },
    ] }]);
    if (p === "/tag-suggestions") return json([]);
    if (p === "/actors") return json([{ id: "a1", name: "示例演员", video_count: 3, person_id: null, hidden: false, thumbnail_url: null }]);
    if (p === "/people") return json([{ id: "pe1", name: "人物 1", face_count: 2, actor_id: null, hidden: false, thumbnail_url: null }]);
    if (p === "/jobs") return json({ items: [
      { id: "j1", kind: "scan_source", lane: "scan", status: "failed", progress: 0, attempts: 1, error: "目标目录不可写", created_at: "2026-07-28T14:25:00Z", video_title: "旅行影像" },
      { id: "j2", kind: "index_video", lane: "ai", status: "running", progress: 0.63, attempts: 1, created_at: "2026-07-28T14:32:00Z", video_title: "山野之间" },
      { id: "j3", kind: "index_video", lane: "ai", status: "queued", progress: 0, attempts: 1, created_at: "2026-07-28T14:20:00Z", video_title: "湖光，与远山" },
    ], page: 1, page_size: 20, total: 3, pages: 1, retryable_failed_count: 1, terminal_count: 0 });
    if (p === "/uploads") return json({ items: [], status_items: [], active_count: 0, failed_count: 5, page: 1, page_size: 20, total: 0, pages: 1 });
    if (p === "/downloads/runtime") return json({ available: true, running: false });
    if (p === "/downloads") return json([]);
    if (p === "/storage/usage") return json({ disk: { total_bytes: 4e12, used_bytes: 1.68e12, available_bytes: 2.3e12 }, app_bytes: 2e10, categories: { media: { available: true, bytes: 1e10 } } });
    if (p === "/profile") return json({ nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 2, likes: 1, history: 3, continue_watching: 2 } });
    if (p === "/preferences") return json({ autoplay: true, mask_covers: false, theme: "light", home_video_columns: 4, upload_paths: {} });
    if (p === "/models") return json({ component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "ready", size_bytes: 1, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} });
    if (p === "/backups/status") return json({ empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 });
    if (p === "/backups" || p === "/tokens") return json([]);
    if (p === "/activity") return json({ items: [], unread: 0 });
    if (p === "/system/resources") return json({ profile: "balanced", manual_pause: false, running_jobs: 1, paused_jobs: 0, cpu_percent: 12, memory_total_bytes: 8e9, memory_available_bytes: 5e9, disk_available_bytes: 2e12, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } });
    if (p === "/webdav/config") return json({ enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false });
    if (p === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
    return json([]);
  });
}

/** 在实现侧导航到某个路由。失败不抛错 —— 让调用方自己判断停在哪个页面。 */
export async function navigateImpl(page, route, width) {
  if (route.auth === false) return; // 未登录时直接渲染登录页
  if (route.play) { await page.locator(".video-card").first().click({ force: true, timeout: 6000 }); return }
  if (route.via === "topIcon" && width <= 720) { await page.locator(".mobile-top-icon").first().click({ timeout: 6000 }); return }
  if (route.slug === "search" && width > 720) {
    await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: "搜索" }).first().click({ force: true, timeout: 6000 });
    return;
  }
  if (route.label && width <= 720) {
    await page.getByRole("button", { name: "打开我的菜单" }).click({ timeout: 6000 });
    const sheet = page.getByRole("dialog", { name: "我的空间" });
    await sheet.waitFor({ state: "visible", timeout: 6000 });
    const pattern = route.slug === "uploads" ? /上传/ : new RegExp(route.label);
    await sheet.getByRole("button", { name: pattern }).first().click({ timeout: 6000 });
    await page.locator(".mobile-sheet").waitFor({ state: "detached", timeout: 6000 }).catch(() => {});
    return;
  }
  if (route.label && width > 720) {
    if (route.slug === "profile") {
      await page.locator(".avatar").click({ timeout: 6000 });
      await page.locator(".account-popover").getByRole("button", { name: "个人中心" }).click({ timeout: 6000 });
      return;
    }
    await page.locator(".sidebar nav button, .sidebar nav a").filter({ hasText: route.label }).first().click({ force: true, timeout: 6000 });
  }
}
