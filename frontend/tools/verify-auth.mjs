/*
 * 登录、初始化与网关界面验收核对。
 *
 * 计划要求：保留校验、密码显隐与会话恢复；写操作在请求完成后反馈结果，
 * 失败保留输入并允许恢复，避免重复提交。
 *
 * 用法：node tools/verify-auth.mjs
 */
import { chromium } from "playwright";

const baseURL = process.env.VERIFY_BASE_URL || "http://127.0.0.1:4173";

/** 所有端点的正确形状。给错形状会让界面在渲染时抛错，因此集中在这里维护。 */
const STUBS = {
  "/home": { video_count: 0, recent: { id: "recent", title: "最近新增", total: 0, items: [] }, collections: { total: 0, items: [] }, categories: [], people: [], unorganized: null },
  "/preferences": { autoplay: true, mask_covers: false, theme: "light", home_video_columns: 2, upload_paths: {} },
  "/jobs": { items: [], page: 1, page_size: 10, total: 0, pages: 1, retryable_failed_count: 0, terminal_count: 0 },
  "/profile": { nickname: "管理员", avatar: { text: "管", color: "#3974dc" }, role: "administrator", counts: { favorites: 0, likes: 0, history: 0, continue_watching: 0 } },
  "/activity": { items: [], unread: 0 },
  "/uploads": { items: [], status_items: [], active_count: 0, failed_count: 0, page: 1, page_size: 10, total: 0, pages: 1 },
  "/downloads/runtime": { available: true, running: false },
  "/system/resources": { profile: "balanced", manual_pause: false, running_jobs: 0, paused_jobs: 0, cpu_percent: 0, memory_total_bytes: 1, memory_available_bytes: 1, disk_available_bytes: 1, policy: { cpu_pause_percent: 70, cpu_resume_percent: 55, memory_reserve_mb: 768, memory_reserve_percent: 20, disk_reserve_gb: 5 } },
  "/backups/status": { empty: true, can_restore: true, blockers: {}, business_counts: {}, supported_format_versions: [1], max_upload_bytes: 1, max_extract_bytes: 1 },
  "/models": { component_health: {}, component_sizes: {}, component_versions: {}, runtime_dependencies: {}, runtime_environment: { state: "missing", size_bytes: 0, components: [] }, sources: {}, installations: {}, pip: {}, proxy: {} },
  "/storage/usage": { disk: { total_bytes: 1, used_bytes: 0, available_bytes: 1 }, app_bytes: 0, categories: {} },
  "/webdav/config": { enabled: false, source_id: null, relative_path: "", url: "", username: "imagefind", direct_access: true, direct_port: 8765, gateway_supported: false },
  "/search": { items: [], next_cursor: null, total_candidates: 0 },
};

async function mockApi(page, { configured, loginRejects = false, accessMode = "direct", sessionActive = false }) {
  await page.route("**/api/v1/**", async route => {
    const url = new URL(route.request().url());
    const path = url.pathname.slice(url.pathname.indexOf("/api/v1") + "/api/v1".length);
    const method = route.request().method();
    if (path === "/status") return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ configured, access_mode: accessMode }) });
    if (path === "/auth/login" || path === "/setup") {
      if (loginRejects) return route.fulfill({ status: 401, contentType: "application/json", body: JSON.stringify({ detail: "密码不正确" }) });
      return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ csrf_token: "csrf-token" }) });
    }
    // 会话恢复：只有在 sessionActive 时才认为已登录；否则返回 401，让登录界面出现。
    if (path === "/auth/me") {
      if (!sessionActive) return route.fulfill({ status: 401, contentType: "application/json", body: JSON.stringify({ detail: "需要登录" }) });
      return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({ csrf: "csrf-token" }) });
    }
    // /events 是 SSE：必须给出 text/event-stream，否则浏览器会不断重连并报 MIME 错误。
    if (path === "/events") return route.fulfill({ status: 200, contentType: "text/event-stream", body: "" });
    if (STUBS[path]) return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify(STUBS[path]) });
    if (method !== "GET") return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify({}) });
    return route.fulfill({ status: 200, contentType: "application/json", body: JSON.stringify([]) });
  });
}

const browser = await chromium.launch();
const out = [];

// 1) 密码显隐 + 登录成功进入应用
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mockApi(page, { configured: true });
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  const initial = await page.evaluate(() => ({
    heading: document.querySelector(".auth-card h1")?.textContent ?? null,
    inputType: document.querySelector(".auth-card input")?.getAttribute("type") ?? null,
    togglePresent: Boolean(document.querySelector(".password-toggle")),
    toggleLabel: document.querySelector(".password-toggle")?.getAttribute("aria-label") ?? null,
    submitText: document.querySelector(".auth-card button.primary")?.textContent?.trim() ?? null,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  await page.locator(".password-toggle").click();
  const revealed = await page.evaluate(() => ({
    inputType: document.querySelector(".auth-card input")?.getAttribute("type") ?? null,
    toggleLabel: document.querySelector(".password-toggle")?.getAttribute("aria-label") ?? null,
    pressed: document.querySelector(".password-toggle")?.getAttribute("aria-pressed") ?? null,
  }));
  // 在登录之前截图，否则拍到的是进入应用之后的界面。
  await page.screenshot({ path: "../docs/redesign/report/login-mobile-390.png" });
  await page.locator(".auth-card input").first().fill("correct-horse-battery");
  await page.locator(".auth-card button.primary").click();
  await page.waitForTimeout(1800);
  const afterLogin = await page.evaluate(() => ({
    authGone: !document.querySelector(".auth-shell"),
    appShell: Boolean(document.querySelector(".app-shell")),
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  out.push({ case: "登录", viewport: "390", initial, revealed, afterLogin });
  await context.close();
}

// 2) 密码错误：保留输入、给出反馈、可再次提交
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mockApi(page, { configured: true, loginRejects: true });
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  await page.locator(".auth-card input").first().fill("wrong-password");
  await page.locator(".auth-card button.primary").click();
  await page.waitForTimeout(1500);
  out.push({ case: "密码错误", viewport: "390", ...(await page.evaluate(() => ({
    errorShown: document.querySelector(".auth-card .error")?.textContent?.trim() ?? null,
    passwordRetained: document.querySelector(".auth-card input")?.value ?? null,
    submitEnabled: !document.querySelector(".auth-card button.primary")?.hasAttribute("disabled"),
    stillOnAuth: Boolean(document.querySelector(".auth-shell")),
  }))) });
  await context.close();
}

// 3) 初始化（未配置）：确认密码不一致时给出反馈
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await mockApi(page, { configured: false });
  await page.goto(baseURL, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1500);
  const setup = await page.evaluate(() => ({
    heading: document.querySelector(".auth-card h1")?.textContent ?? null,
    passwordFields: document.querySelectorAll(".auth-card input[type=password]").length,
    submitText: document.querySelector(".auth-card button.primary")?.textContent?.trim() ?? null,
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  await page.locator(".auth-card input").first().fill("password-one");
  await page.locator(".auth-card input[type=password]").nth(1).fill("password-two");
  await page.locator(".auth-card button.primary").click();
  await page.waitForTimeout(900);
  const mismatch = await page.evaluate(() => ({
    errorShown: document.querySelector(".auth-card .error")?.textContent?.trim() ?? null,
    stillOnAuth: Boolean(document.querySelector(".auth-shell")),
  }));
  out.push({ case: "初始化", viewport: "390", setup, mismatch });
  await context.close();
}

// 4) 网关无权：给出重新验证入口
{
  const context = await browser.newContext({ viewport: { width: 390, height: 844 }, colorScheme: "light", locale: "zh-CN" });
  const page = await context.newPage();
  await page.addInitScript(() => { window.__IMAGEFIND_BASE__ = "/app/imagefind/"; });
  await mockApi(page, { configured: true, accessMode: "gateway" });
  await page.goto(`${baseURL}/app/imagefind/`, { waitUntil: "domcontentloaded" });
  await page.waitForTimeout(1800);
  const gateway = await page.evaluate(() => ({
    heading: document.querySelector(".auth-card h1")?.textContent ?? null,
    hasRetry: Boolean([...document.querySelectorAll(".auth-card button")].find(item => /重新验证/.test(item.textContent || ""))),
    overflow: document.documentElement.scrollWidth > window.innerWidth + 1,
  }));
  out.push({ case: "网关", viewport: "390", gateway });
  await context.close();
}

await browser.close();
console.log(JSON.stringify(out, null, 2));
