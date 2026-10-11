(function () {
  "use strict";

  const D = window.IFData;
  const app = document.getElementById("app");
  const frame = document.getElementById("deviceFrame");
  const sheetLayer = document.getElementById("sheetLayer");
  const toastRegion = document.getElementById("toastRegion");
  let sheetReturnFocus = null;
  let pendingConfirm = null;
  let serverCheckTimer = null;
  const controls = {
    device: document.getElementById("deviceSelect"),
    platform: document.getElementById("platformSelect"),
    theme: document.getElementById("themeSelect"),
    scenario: document.getElementById("scenarioSelect")
  };
  frame.appendChild(sheetLayer);
  frame.appendChild(toastRegion);

  const saved = safeParse(sessionStorage.getItem("if-prototype-state"));
  const params = new URLSearchParams(location.search);
  const state = Object.assign({
    route: "home",
    device: "iphone",
    platform: "ios",
    theme: "light",
    scenario: "default",
    connected: true,
    selectedLibraryTab: "videos",
    libraryFilter: "all",
    searchResultType: "all",
    filterPeople: true,
    selectedWorkbenchTab: "overview",
    playerTab: "markers",
    query: "山谷里的雾",
    searchDone: true,
    searchFilters: ["visual", "ocr", "subtitle", "metadata"],
    liked: { v01: true, v05: true },
    favorites: { v01: true, v04: true, v09: true },
    playing: false,
    privacy: false,
    selectionMode: false,
    selectedVideos: [],
    selectedTransferTab: "upload",
    selectedJobLane: "all",
    transferStatus: "open",
    transferQuery: "",
    transferLibrary: "all",
    transferPage: 1,
    downloadStatus: "open",
    downloadPage: 1,
    jobsStatus: "open",
    jobsQuery: "",
    jobsPage: 1,
    laneStripOpen: false,
    selectedModelTab: "components",
    currentVideo: "v01",
    currentTime: 1845000,
    serverCheck: "valid",
    serverUrl: "https://imagefind.local",
    currentCollection: "c1",
    currentPerson: "p1"
  }, saved || {});

  ["route", "device", "platform", "theme", "scenario"].forEach(function(key){
    if (params.has(key)) state[key] = params.get(key);
  });
  // 原型专用深链参数，便于截图与审计直接落到某个状态。
  if (params.has("tab")) state.selectedTransferTab = params.get("tab");
  if (params.has("transferStatus")) state.transferStatus = params.get("transferStatus");
  if (params.has("jobsLane")) state.selectedJobLane = params.get("jobsLane");
  if (params.has("jobsStatus")) state.jobsStatus = params.get("jobsStatus");
  if (params.has("jobsQuery")) state.jobsQuery = params.get("jobsQuery");
  if (state.selectedTransferTab === "all") state.selectedTransferTab = "upload";
  // 场景即深链：每个传输场景落到确定的分段，截图与审计可复现。
  if (["transfer-empty", "transfer-filtered", "transfer-scale", "transfer-error"].indexOf(state.scenario) >= 0) state.selectedTransferTab = "upload";
  if (state.scenario === "transfer-downloads") state.selectedTransferTab = "download";
  if (state.scenario === "jobs-filtered") { state.selectedJobLane = "all"; state.jobsStatus = "open"; state.jobsQuery = "不存在的任务关键字"; }
  if (state.scenario === "transfer-filtered") { state.transferStatus = "failed"; state.transferQuery = "不存在的素材名"; }

  // 分段 id 收敛：旧会话（sessionStorage）里可能存着已废弃的 "all"/"history"，
  // 不校验就会出现「一个 tablist 零个选中项」，审计的 tablist 规则会直接失败。
  function pickSegment(value, allowed, fallback) { return allowed.indexOf(value) >= 0 ? value : fallback; }
  state.transferStatus = pickSegment(state.transferStatus, ["open", "active", "waiting", "failed", "done"], "open");
  state.downloadStatus = pickSegment(state.downloadStatus, ["open", "active", "waiting", "paused", "failed", "done"], "open");
  state.jobsStatus = pickSegment(state.jobsStatus, ["open", "active", "waiting", "failed", "done"], "open");
  // 通道分段只允许自有通道；旧会话里残留的 transfer / download 一律收敛到「全部」，
  // 否则任务中心会因为一个不属于它的通道而空着。
  state.selectedJobLane = pickSegment(state.selectedJobLane, ["all", "ai", "scan"], "all");

  if (params.get("presentation") === "1") document.body.classList.add("presentation");

  const deviceSpecs = {
    iphone: { w: 393, h: 852, platform: "ios" },
    "android-phone": { w: 412, h: 915, platform: "android" },
    ipad: { w: 1024, h: 1366, platform: "ios" },
    "android-tablet": { w: 1280, h: 800, platform: "android" }
  };

  const navItems = [
    ["home", "home", "首页"],
    ["search", "search", "搜索"],
    ["publish", "upload", "添加"],
    ["library", "library", "资料库"],
    ["profile", "user", "我的"]
  ];

  function safeParse(value) {
    try { return value ? JSON.parse(value) : null; } catch (error) { return null; }
  }

  function persist() {
    sessionStorage.setItem("if-prototype-state", JSON.stringify(state));
  }

  function esc(value) {
    return String(value == null ? "" : value).replace(/[&<>'"]/g, function (char) {
      return { "&": "&amp;", "<": "&lt;", ">": "&gt;", "'": "&#39;", '"': "&quot;" }[char];
    });
  }

  function icon(name, extra) {
    return '<svg class="icon ' + (extra || "") + '" aria-hidden="true"><use href="#i-' + name + '"></use></svg>';
  }

  function artStyle(art) {
    const original = art || D.arts[0];
    const a = D.arts[Math.max(0, D.arts.indexOf(original)) % 2];
    return "--art-bg:" + a.bg + ";--art-a:" + a.a + ";--art-b:" + a.b + ";--art-c:" + a.c + ";--x:" + a.x + ";--y:" + a.y;
  }

  function formatPercent(value) { return Math.round(value * 100) + "%"; }
  function formatSize(bytes) {
    const value = Number(bytes) || 0;
    if (value <= 0) return "0 B";
    const units = ["B", "KB", "MB", "GB", "TB"];
    let size = value, unit = 0;
    while (size >= 1024 && unit < units.length - 1) { size = size / 1024; unit += 1; }
    return size.toFixed(unit === 0 || size >= 100 ? 0 : 1) + " " + units[unit];
  }
  function formatSpeed(bytesPerSecond) { return bytesPerSecond > 0 ? formatSize(bytesPerSecond) + "/s" : "—"; }
  function formatEta(seconds) {
    if (seconds == null || seconds <= 0) return "—";
    const minutes = Math.round(seconds / 60);
    if (minutes < 1) return "不到 1 分钟";
    if (minutes < 60) return "约 " + minutes + " 分钟";
    return "约 " + Math.floor(minutes / 60) + " 小时 " + (minutes % 60) + " 分钟";
  }
  /// 相对时间：原型用固定的 data.now 作为“现在”，保证截图与审计可复现。
  function relativeTime(iso) {
    const then = new Date(iso).getTime();
    const now = new Date(D.now).getTime();
    if (!then || isNaN(then)) return "";
    const minutes = Math.max(0, Math.round((now - then) / 60000));
    if (minutes < 1) return "刚刚";
    if (minutes < 60) return minutes + " 分钟前";
    const hours = Math.floor(minutes / 60);
    if (hours < 24) return hours + " 小时前";
    const days = Math.floor(hours / 24);
    return days === 1 ? "昨天" : days + " 天前";
  }
  function badgeCount(count) { return count > 99 ? "99+" : String(count); }
  function formatTime(ms) {
    const total = Math.max(0, Math.floor((ms || 0) / 1000));
    const hours = Math.floor(total / 3600);
    const minutes = Math.floor((total % 3600) / 60);
    const seconds = total % 60;
    return (hours ? hours + ":" + String(minutes).padStart(2, "0") : String(minutes)) + ":" + String(seconds).padStart(2, "0");
  }
  function isTablet() { return state.device === "ipad" || state.device === "android-tablet"; }
  function platformLabel() { return state.platform === "ios" ? "iOS" : "Android"; }

  function setDevice() {
    const spec = deviceSpecs[state.device];
    document.documentElement.style.setProperty("--frame-w", spec.w + "px");
    document.documentElement.style.setProperty("--frame-h", spec.h + "px");
    document.documentElement.style.setProperty("--frame-ratio", String(spec.w / spec.h));
    frame.dataset.device = state.device;
    frame.dataset.theme = state.theme;
    frame.dataset.platform = state.platform;
    controls.device.value = state.device;
    controls.platform.value = state.platform;
    controls.theme.value = state.theme;
    controls.scenario.value = state.scenario;
    document.querySelector('meta[name="theme-color"]').content = state.theme === "dark" ? "#17181c" : "#ffffff";
  }

  function nav(active) {
    const content = navItems.map(function (item) {
      const publish = item[0] === "publish";
      return '<button class="nav-item ' + (publish ? "publish-nav " : "") + (active === item[0] ? "active" : "") + '" ' + (publish ? 'data-action="new-transfer"' : 'data-route="' + item[0] + '"') + ' type="button" aria-label="' + item[2] + '" ' + (active === item[0] ? 'aria-current="page"' : '') + '>' +
        '<span class="nav-icon-wrap">' + icon(item[1]) + '</span><span>' + item[2] + '</span></button>';
    }).join("");
    if (isTablet()) return '<aside class="nav-rail"><div class="rail-logo">IF</div>' + content + '</aside>';
    return '<nav class="bottom-nav" aria-label="主导航">' + content + '</nav>';
  }

  function shell(content, active, options) {
    const opts = options || {};
    const rail = isTablet() && !opts.immersive;
    return '<div class="app-shell ' + (rail ? "with-rail" : "") + '">' +
      (rail ? nav(active) : "") +
      '<div class="app-main">' + content + (!rail && !opts.hideNav ? nav(active) : "") + '</div></div>';
  }

  function topbar(title, options) {
    const opts = options || {};
    return '<header class="topbar ' + (opts.inline ? "inline" : "") + (opts.sticky ? " sticky" : "") + '">' +
      (opts.back ? '<button class="icon-button" data-action="back" type="button" aria-label="返回">' + icon("back") + '</button>' : "") +
      '<h1>' + esc(title) + '</h1>' +
      (opts.action || "") + '</header>';
  }

  function mediaCard(video, wide) {
    const masked = state.scenario === "privacy" || state.privacy;
    const progress = video.progress_ms ? Math.min(100, video.progress_ms / video.duration_ms * 100) : 0;
    return '<article class="media-card ' + (wide ? "wide" : "") + '" data-player="' + video.id + '" tabindex="0" role="button" aria-label="播放 ' + esc(video.title) + '">' +
      '<div class="poster ' + (masked ? "poster-mask" : "") + '"><div class="poster-art" style="' + artStyle(video.art) + '"></div>' +
      (masked ? '<span class="poster-badge">隐私保护</span>' : "") +
      (!masked && video.tags && video.tags.length ? '<span class="poster-tags">'+video.tags.slice(0,2).map(function(tag){return '<span>'+esc(tag)+'</span>';}).join("")+'</span>' : '') +
      '<span class="duration">' + video.duration + '</span>' +
      (progress ? '<span class="progress-track"><span style="width:' + progress + '%"></span></span>' : "") + '</div>' +
      '<h2 class="media-title">' + esc(video.title) + '</h2></article>';
  }

  function personButton(person) {
    return '<button class="person" data-person="' + person.id + '" type="button"><span class="avatar"><span class="person-art" style="--coat:' + person.coat + ';--skin:' + person.skin + '"></span></span><span>' + esc(person.name) + '</span></button>';
  }

  // 词汇只有一个来源：data.js 的 D.vocabulary（对应 backend/imagefind/uploads.py:26-38 与 jobs.py:19-33）。
  const V = D.vocabulary;

  /// 状态芯片文案：后端 uploads.status 的词优先（上传失败 / 已取消 …），
  /// 没有对应词的 transferring / indexing 回落到阶段名。
  function uploadStatusLabel(task) {
    // 状态胶囊只读短状态词，不再回显 stage_label（阶段名只属于阶段行/详情）。
    return V.uploadPhase[task.status] || V.devicePhase[task.status] || V.uploadPhase[task.stage] || "上传中";
  }
  /// 阶段文案：服务端 stage_label 优先（uploads.py:118）。
  function uploadPhaseLabel(task) {
    return task.stage_label || V.uploadPhase[task.stage] || V.uploadPhase[task.status] || "上传处理中";
  }
  function stageIndexOfPhase(phase) {
    if (phase === "receiving") return 0;
    if (phase === "external_copying" || phase === "external_verifying") return 2;
    if (phase === "cataloging" || phase === "ai_queued") return 3;
    return 1;
  }
  function stageProgressOf(task, index) {
    if (index === 0) return task.progress;
    if (index === 1) return task.local_progress;
    if (index === 2) return task.remote_progress;
    return task.status === "completed" ? 1 : 0;
  }
  function downloadStatusLabel(task) {
    const map = { queued: "等待下载", downloading: "下载中", paused: "已暂停", transferring: "下载中", completed: "下载完成", failed: "下载失败", missing: "文件丢失", cancelled: "已取消" };
    return map[task.status] || task.status;
  }
  function jobStatusKey(job) {
    if (job.status === "queued" && job.resource_wait) return "resource_wait";
    return job.status;
  }
  function jobStatusLabel(job) { return V.jobStatus[jobStatusKey(job)] || job.status; }
  function jobLaneLabel(lane) { return V.jobLane[lane] || lane; }
  function jobKindLabel(kind) { return V.jobKind[kind] || kind; }
  function statusPillLabel(label, tone) {
    return '<span class="status-pill ' + (tone || "") + '">' + esc(label) + '</span>';
  }
  /// 统一 chip 原语：状态、徽标、分组计数都用它，节奏由 CSS 一处定义。
  function chip(label, tone, extra) {
    return '<span class="status-pill' + (tone ? " " + tone : "") + (extra ? " " + extra : "") + '">' + esc(label) + '</span>';
  }
  function countChip(value) {
    return '<span class="status-pill count">' + esc(String(value)) + '</span>';
  }
  function uploadTone(task) {
    return task.status === "failed" ? "error" : task.status === "completed" ? "success" : task.status === "cancelled" ? "" : "running";
  }
  function jobTone(job) {
    return job.status === "failed" ? "error" : job.status === "completed" ? "success" : job.status === "cancelled" ? "" : job.status === "paused" ? "" : "running";
  }
  function jobStatusPill(job) { return statusPillLabel(jobStatusLabel(job), jobTone(job)); }

  function statusPill(status) {
    const map = { running: ["running", "进行中"], queued: ["", "等待"], failed: ["error", "失败"], error: ["error", "异常"], completed: ["success", "已完成"], cancelled: ["", "已取消"], paused: ["", "已暂停"], online: ["success", "在线"] };
    const value = map[status] || ["", status];
    return '<span class="status-pill ' + value[0] + '">' + value[1] + '</span>';
  }

  function offlineNotice() {
    if (state.scenario !== "offline") return "";
    return '<div class="offline-banner">' + icon("server") + '<span><b>无法连接服务器</b><br>正在显示上次同步的数据。检查网络或服务器地址后重试。</span></div>';
  }

  function renderConnect() {
    const statusMap = {
      checking: ["warning", "正在检查服务", "验证地址与访问模式…", false],
      valid: ["success", "可以安全连接", "ImageFind 1.4.0 · 直连模式", true],
      gateway: ["success", "已识别飞牛网关", "将使用网关管理员会话登录", true],
      uninitialized: ["warning", "服务器尚未初始化", "继续后设置管理员密码", true],
      auth: ["success", "服务器需要登录", "ImageFind 1.4.0 · 直连模式", true],
      invalid: ["danger", "地址格式不正确", "请输入完整的 HTTP 或 HTTPS 地址", false],
      unreachable: ["danger", "无法连接服务器", "检查网络、证书或服务是否正在运行", false]
    };
    const serverState = statusMap[state.serverCheck] || statusMap.valid;
    const content = '<section class="form-screen"><div class="setup-logo">IF</div><h1>连接你的媒体库</h1>' +
      '<p>输入 ImageFind 服务地址。我们会自动识别直连或飞牛网关，并检查初始化状态。</p>' +
      '<div class="field"><label for="serverUrl">服务器地址</label><input id="serverUrl" value="' + esc(state.serverUrl) + '" placeholder="https://nas.example.com/imagefind" inputmode="url" aria-describedby="serverHelp"><small id="serverHelp">地址仅保存在当前设备，不会发送到其他服务。</small></div>' +
      '<div class="server-preview"><span class="list-icon ' + serverState[0] + '">' + icon(serverState[0] === "danger" ? "close" : serverState[0] === "warning" ? "clock" : "shield") + '</span><span class="list-copy"><b>' + serverState[1] + '</b><span>' + serverState[2] + '</span></span></div>' +
      '<div class="form-spacer"></div><button class="button primary wide" data-action="connect" type="button" ' + (serverState[3] ? '' : 'disabled') + '>继续</button></section>';
    app.innerHTML = shell(content, "", { hideNav: true });
  }

  function renderLogin() {
    const content = '<section class="form-screen"><button class="icon-button" data-route="connect" type="button" aria-label="返回">' + icon("back") + '</button><div class="form-spacer" style="min-height:72px;flex:0"></div>' +
      '<h1>欢迎回来</h1><p>登录 <b>imagefind.local</b>，继续管理你的私人媒体库。</p>' +
      '<div class="field"><label for="password">管理员密码</label><input id="password" type="password" value="prototype-password" autocomplete="current-password"></div>' +
      '<label class="list-item" style="border:0"><span class="list-copy"><b>记住此设备</b><span>30 天内保持登录</span></span><button class="switch on" data-action="noop" type="button" role="switch" aria-checked="true" aria-label="记住此设备"></button></label>' +
      '<div class="form-spacer"></div><button class="button primary wide" data-action="login" type="button">登录</button></section>';
    app.innerHTML = shell(content, "", { hideNav: true });
  }

  function renderHome() {
    if (state.scenario === "empty") return renderEmptyHome();
    const feed = D.videos.map(function (v) { return mediaCard(v, false); }).join("");
    const hero = D.videos[0];
    const content = '<section class="screen home-screen">' +
      '<header class="bili-topbar"><button class="mini-avatar" data-route="profile" type="button" aria-label="我的"><span>南</span></button><button class="bili-search" data-route="search" type="button" aria-label="搜索视频、字幕或画面">' + icon("search") + '<span>搜画面、字幕或人物</span></button><button class="top-icon library-health" data-route="activity" type="button" aria-label="资料库状态正常">' + icon("server") + '<span class="health-dot"></span></button></header>' +
      '<nav class="channel-tabs" role="tablist" aria-label="首页频道"><button class="active" role="tab" aria-selected="true" tabindex="0" type="button">推荐</button><button role="tab" aria-selected="false" tabindex="-1" type="button">最近</button><button role="tab" aria-selected="false" tabindex="-1" data-library-tab="collections" type="button">合集</button><button role="tab" aria-selected="false" tabindex="-1" data-library-tab="people" type="button">人物</button><button role="tab" aria-selected="false" tabindex="-1" data-library-tab="videos" type="button">待整理</button></nav>' +
      offlineNotice() +
      '<button class="feed-banner" data-player="v01" type="button" aria-label="继续观看 ' + esc(hero.title) + '，从 30:45 开始"><span class="banner-art"><span class="hero-art" style="' + artStyle(hero.art) + '"></span><span class="resume-time">30:45</span></span><span class="banner-copy"><small>继续观看</small><b>' + esc(hero.title) + '</b><span>列车即将驶出隧道</span></span><span class="banner-play">' + icon("play", "solid") + '</span></button>' +
      '<div class="feed-heading"><h1>最近加入</h1><button data-action="refresh" type="button" aria-label="刷新最近加入">' + icon("refresh") + '<span>刷新</span></button></div>' +
      '<div class="bili-feed">' + feed + '</div>' +
      '<button class="feed-more" data-route="library" type="button">查看全部资料 ' + icon("chevron") + '</button>' +
      '</section>';
    app.innerHTML = shell(content, "home");
  }

  function renderEmptyHome() {
    const content = '<section class="screen home-screen"><header class="bili-topbar"><button class="mini-avatar" data-route="profile" type="button" aria-label="我的"><span>南</span></button><button class="bili-search" data-route="search" type="button" aria-label="搜索视频、字幕或画面">' + icon("search") + '<span>搜画面、字幕或人物</span></button><button class="top-icon library-health" data-route="activity" type="button" aria-label="资料库状态">' + icon("server") + '</button></header>' +
      '<nav class="channel-tabs" role="tablist" aria-label="首页频道"><button class="active" role="tab" aria-selected="true" tabindex="0">推荐</button><button role="tab" aria-selected="false" tabindex="-1">最近</button><button role="tab" aria-selected="false" tabindex="-1">合集</button><button role="tab" aria-selected="false" tabindex="-1">人物</button><button role="tab" aria-selected="false" tabindex="-1">待整理</button></nav>' +
      '<div class="empty-state bili-empty"><div class="empty-visual">' + icon("library") + '</div><h2>资料库还是空的</h2><p>添加本地目录、WebDAV 或 AList，扫描完成后就能在这里浏览和搜索自己的影像。</p><button class="button primary" data-route="sources" type="button">添加第一个数据源</button></div>' +
      '<div class="notice info">' + icon("cpu") + '<span>画面语义、OCR 和人物模型可以稍后在工作台按需安装。</span></div></section>';
    app.innerHTML = shell(content, "home");
  }

  function renderSearch() {
    const missing = state.scenario === "model-missing";
    const searchVideos = D.searchHits.map(function(hit){return D.videos.find(function(video){return video.id===hit.video_id;});}).filter(function(video,index,items){return video && items.indexOf(video)===index;});
    const searchTabs = [["all","综合"],["videos","视频"],["moments","时刻"]];
    let results = "";
    let summary = "准备搜索";
    if (state.searchDone && state.searchResultType === "videos") {
      results = '<div class="search-video-grid">' + searchVideos.map(function(video){return mediaCard(video,false);}).join("") + '</div>';
      summary = '找到 ' + searchVideos.length + ' 个相关视频';
    } else if (state.searchDone && state.searchResultType === "moments") {
      results = '<div class="moment-list">' + D.searchHits.map(momentCard).join("") + '</div>';
      summary = '找到 ' + D.searchHits.length + ' 个相关时刻';
    } else if (state.searchDone) {
      results = '<div class="search-result-heading"><b>相关视频</b><span>' + searchVideos.length + ' 个</span></div><div class="search-video-grid compact">' + searchVideos.slice(0,2).map(function(video){return mediaCard(video,false);}).join("") + '</div><div class="search-result-heading"><b>相关时刻</b><span>' + D.searchHits.length + ' 个</span></div><div class="moment-list">' + D.searchHits.map(momentCard).join("") + '</div>';
      summary = '视频与时刻结果';
    }
    const notice = missing ? '<div class="notice danger">' + icon("cpu") + '<span><b>画面语义模型尚未安装。</b><br>文字元数据仍可搜索，安装模型后可使用以图搜图。</span></div>' : "";
    const content = '<section class="screen search-screen"><h1 class="visually-hidden">搜索</h1><header class="search-top"><button class="icon-button" data-route="home" type="button" aria-label="返回首页">' + icon("back") + '</button><div class="search-field">' + icon("search") + '<input id="searchInput" value="' + esc(state.query) + '" placeholder="搜视频、字幕或画面" aria-label="搜索内容"><button class="image-search-button" data-action="image-search" type="button" aria-label="以图搜图">' + icon("image") + '</button></div><button class="search-submit" data-action="search" type="button">搜索</button></header>' +
      '<nav class="search-type-tabs" role="tablist" aria-label="搜索结果类型">' + searchTabs.map(function(tab){const active=state.searchResultType===tab[0];return '<button class="'+(active?'active':'')+'" role="tab" aria-selected="'+active+'" tabindex="'+(active?'0':'-1')+'" data-search-type="'+tab[0]+'">'+tab[1]+'</button>';}).join("") + '</nav>' +
      notice + '<div class="search-summary"><h2>' + summary + '</h2><span>已检索 12 个视频</span></div>' +
      '<div class="search-workspace"><div class="search-results-pane">' + results + '</div>' +
      (state.searchDone && state.searchResultType !== 'videos' ? '<aside class="search-preview-pane"><div class="preview-frame" style="' + artStyle(D.searchHits[1].art) + '"><span class="moment-time">15:28</span></div><div class="preview-copy"><span class="private-label">仅你的资料库可见</span><h2>河谷观星指南</h2><p>“银河升起之前，先找到河谷北侧那棵独立的松树。”</p><button class="button primary wide" data-player="v04" data-time="928000" type="button">从 15:28 播放</button></div></aside>' : '') + '</div></section>';
    app.innerHTML = shell(content, "search");
  }

  function momentCard(hit) {
    const sourceLabels = { "字幕":"字幕文字", "画面语义":"相似画面", "人物":"人物线索", "OCR":"画面文字", "元数据":"资料信息" };
    const source = sourceLabels[hit.sources[0]] || "内容匹配";
    return '<button class="moment-card" data-player="' + hit.video_id + '" data-time="' + hit.timestamp_ms + '" type="button" aria-label="' + esc(hit.display_name) + '，' + hit.time + '，' + source + '"><div class="search-thumb" style="' + artStyle(hit.art) + '"><span class="moment-time">' + hit.time + '</span><span class="hit-play">' + icon("play", "solid") + '</span></div><div class="moment-body"><div class="moment-title-row"><b>' + esc(hit.display_name) + '</b></div><p class="evidence">“' + esc(hit.evidence) + '”</p><div class="moment-foot"><span class="match-badge active">' + source + '</span><span class="moment-source">从 ' + hit.time + ' 播放 ' + icon("chevron") + '</span></div></div></button>';
  }

  function renderLibrary() {
    const tabs = [["videos","视频"],["collections","合集"],["series","系列"],["people","人物"],["tags","标签"]];
    const segmented = '<div class="segmented" role="tablist" aria-label="资料库类型">' + tabs.map(function(t){const active=state.selectedLibraryTab === t[0];return '<button role="tab" aria-selected="' + active + '" tabindex="' + (active ? '0' : '-1') + '" class="' + (active ? "active" : "") + '" data-library-tab="' + t[0] + '" type="button">' + t[1] + '</button>';}).join("") + '</div>';
    let body = "";
    if (state.selectedLibraryTab === "videos") body = libraryVideos();
    if (state.selectedLibraryTab === "collections") body = libraryCollections();
    if (state.selectedLibraryTab === "series") body = librarySeries();
    if (state.selectedLibraryTab === "people") body = libraryPeople();
    if (state.selectedLibraryTab === "tags") body = libraryTags();
    const content = '<section class="screen library-screen">' + topbar("资料库", { action: '<button class="icon-button tonal" data-action="library-more" type="button" aria-label="资料库菜单">' + icon("more") + '</button>' }) + '<p class="library-lead">12 个视频，来自 3 个数据源</p>' + segmented + body + '</section>';
    app.innerHTML = shell(content, "library");
  }

  function libraryVideos() {
    const selected = state.selectedVideos;
    const videos = state.libraryFilter === "favorites" ? D.videos.filter(function(video){return state.favorites[video.id];}) : D.videos;
    const filterContext = state.libraryFilter === "favorites" ? '<div class="filter-context"><span>'+icon('star','solid')+' 我的收藏</span><button data-library-filter="all" type="button">查看全部</button></div>' : '';
    return filterContext + '<div class="toolbar"><span class="toolbar-label">'+videos.length+' 个视频</span><span class="spacer"></span><button class="button compact outline" data-action="library-filter" type="button">' + icon("filter") + '筛选</button><button class="button compact ' + (state.selectionMode ? "tonal" : "outline") + '" data-action="toggle-selection" type="button">' + (state.selectionMode ? "完成" : "选择") + '</button></div>' +
      '<div class="library-grid">' + videos.map(function(v){
        const card = mediaCard(v,false);
        return state.selectionMode ? '<div data-select-video="' + v.id + '" style="position:relative"><span class="poster-badge" style="top:8px;left:8px;background:' + (selected.indexOf(v.id)>=0?'var(--accent)':'rgba(0,0,0,.55)') + '">' + (selected.indexOf(v.id)>=0 ? icon("check") : "选择") + '</span>' + card + '</div>' : card;
      }).join("") + '</div>' +
      (state.selectionMode && selected.length ? '<div class="selection-bar"><b>已选择 ' + selected.length + ' 项</b><button class="icon-button" data-action="bulk-tag" type="button" aria-label="批量标签">' + icon("tag") + '</button><button class="icon-button" data-action="bulk-favorite" type="button" aria-label="批量收藏">' + icon("star") + '</button><button class="icon-button danger" data-action="bulk-delete" type="button" aria-label="批量删除">' + icon("trash") + '</button></div>' : "");
  }

  function libraryCollections() {
    return '<div class="toolbar"><span class="toolbar-label">4 个合集</span><span class="spacer"></span><button class="button compact primary" data-action="new-collection" type="button">新建合集</button></div><div class="list-detail-split"><div class="group-surface" style="margin:0">' + D.collections.map(function(c,index){
      const video = D.videos.find(function(v){return v.id===c.cover_video_id;});
      return '<button class="list-item" data-collection="' + c.id + '" type="button"><span class="list-icon" style="overflow:hidden;position:relative"><span class="poster-art" style="' + artStyle(video.art) + '"></span></span><span class="list-copy"><b>' + esc(c.name) + '</b><span>' + c.video_count + ' 个视频 · ' + esc(c.description) + '</span></span>' + icon("chevron") + '</button>';
    }).join("") + '</div>' + (isTablet() ? collectionDetailPanel(D.collections.find(function(c){return c.id===state.currentCollection;}) || D.collections[0]) : "") + '</div>';
  }

  function collectionDetailPanel(collection) {
    const items = D.videos.filter(function(v){return v.series===collection.name;});
    return '<section class="detail-panel"><div style="height:190px;position:relative;overflow:hidden"><div class="hero-art" style="' + artStyle((items[0]||D.videos[0]).art) + '"></div></div><div style="padding:22px"><h2 style="margin:0">' + esc(collection.name) + '</h2><p style="color:var(--text-2);font-size:13px;line-height:1.5">' + esc(collection.description) + '</p><div class="tabbar"><button class="active">内容</button><button>分组</button><button>标签</button></div>' + items.map(function(v){return '<button class="list-item" data-player="'+v.id+'"><span class="list-copy"><b>'+esc(v.title)+'</b><span>'+v.duration+' · '+v.source_name+'</span></span>'+icon('chevron')+'</button>';}).join("") + '</div></section>';
  }

  function librarySeries() {
    const grouped = {};
    D.videos.forEach(function(v){ grouped[v.series] = (grouped[v.series]||0)+1; });
    return '<div class="toolbar"><span class="toolbar-label">6 个系列</span><span class="spacer"></span><button class="button compact outline" data-action="merge-series" type="button">整理系列</button></div><div class="group-surface">' + Object.keys(grouped).map(function(name){return '<button class="list-item" data-action="series-detail" type="button"><span class="list-icon">'+icon('collection')+'</span><span class="list-copy"><b>'+esc(name)+'</b><span>'+grouped[name]+' 个视频</span></span>'+icon('chevron')+'</button>';}).join("") + '</div>';
  }

  function libraryPeople() {
    return '<div class="toolbar"><span class="toolbar-label">8 位人物 · 178 张人脸</span><span class="spacer"></span><button class="button compact outline" data-action="merge-people" type="button">合并</button></div><div class="library-grid">' + D.people.map(function(p){return '<button class="media-card" data-person="'+p.id+'" type="button" style="border:0;background:none;color:var(--text);text-align:left"><span class="poster" style="aspect-ratio:1;display:block"><span class="person-art" style="--coat:'+p.coat+';--skin:'+p.skin+';transform:scale(2.5);transform-origin:center top"></span></span><b class="media-title" style="display:block">'+esc(p.name)+'</b><span class="media-meta">'+p.face_count+' 张人脸</span></button>';}).join("") + '</div>';
  }

  function libraryTags() {
    return '<div class="toolbar"><span class="toolbar-label">4 个标签组</span><span class="spacer"></span><button class="button compact primary" data-action="new-tag" type="button">新建标签</button></div>' + D.tagGroups.map(function(group){return '<section class="group-surface"><div class="section-head" style="padding:16px 16px 5px;margin:0"><h2 style="font-size:15px">'+esc(group.name)+'</h2><button data-action="edit-tag-group">'+(group.selection_mode==='single'?'单选':'多选')+'</button></div><div style="padding:6px 14px 15px;display:flex;flex-wrap:wrap;gap:8px">'+group.tags.map(function(t){return '<button class="chip" data-action="tag-filter" type="button">'+esc(t.name)+' · '+t.video_count+'</button>';}).join("")+'</div></section>';}).join("") + '<div class="notice info">'+icon('cpu')+'<span>有 9 条 AI 标签建议等待审核。</span><button class="button compact tonal" data-route="tag-suggestions">审核</button></div>';
  }

  function renderWorkbench() {
    const workbenchNav = '<div class="workbench-master"><div class="workbench-status"><span class="health-orb">' + icon("check") + '</span><span><b>服务运行正常</b><small>刚刚完成同步</small></span></div><div class="list-section-title">媒体与文件</div><div class="group-surface"><button class="list-item active" data-route="transfers" type="button"><span class="list-icon">'+icon('upload')+'</span><span class="list-copy"><b>传输</b><span>2 项进行中</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="files" type="button"><span class="list-icon">'+icon('folder')+'</span><span class="list-copy"><b>文件</b><span>3 个数据源</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="sources" type="button"><span class="list-icon">'+icon('server')+'</span><span class="list-copy"><b>数据源</b><span>全部在线</span></span>'+icon('chevron')+'</button></div><div class="list-section-title">索引与系统</div><div class="group-surface"><button class="list-item" data-route="tasks" type="button"><span class="list-icon">'+icon('clock')+'</span><span class="list-copy"><b>任务中心</b><span>运行 '+laneRunningCount(ownedJobs())+' · 排队 '+laneQueuedCount(ownedJobs())+' · 失败 '+jobGroupCounts().failed+'</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="models" type="button"><span class="list-icon">'+icon('cpu')+'</span><span class="list-copy"><b>AI 模型</b><span>3 项可用</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="diagnostics" type="button"><span class="list-icon">'+icon('shield')+'</span><span class="list-copy"><b>系统诊断</b><span>没有严重问题</span></span>'+icon('chevron')+'</button></div></div>';
    const overview = '<section class="workbench-detail"><header><span><h2>服务概览</h2><p>管理数据源、索引任务和设备资源。</p></span><button class="button outline" data-action="refresh" type="button">'+icon('refresh')+'刷新状态</button></header><div class="service-summary"><div><b>3</b><span>数据源在线</span></div><div><b>2</b><span>任务进行中</span></div><div><b>12</b><span>视频已索引</span></div></div><div class="section-head"><h2>正在处理</h2><button data-route="tasks" type="button">查看全部</button></div><div class="group-surface">'+D.jobs.slice(0,4).map(function(j){return '<button class="list-item" data-route="tasks"><span class="list-icon '+(j.status==='completed'?'success':j.status==='failed'?'danger':'warning')+'">'+icon(j.status==='completed'?'check':j.status==='failed'?'close':'clock')+'</span><span class="list-copy"><b>'+esc(j.label)+'</b><span>'+esc(j.error||j.pause_reason||j.message)+'</span></span>'+jobStatusPill(j)+'</button>';}).join("")+'</div><div class="section-head"><h2>数据保护</h2></div><div class="group-surface"><button class="list-item" data-route="backups" type="button"><span class="list-icon">'+icon('download')+'</span><span class="list-copy"><b>备份与恢复</b><span>上次完整备份：昨天 03:20</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="trash" type="button"><span class="list-icon">'+icon('trash')+'</span><span class="list-copy"><b>回收站</b><span>3 个项目 · 18.4 GB</span></span>'+icon('chevron')+'</button></div></section>';
    const content = '<section class="screen workbench-screen">' + topbar("服务工作台", { back: true, inline: true, sticky: true, action: '<button class="icon-button" data-action="refresh" type="button" aria-label="刷新服务状态">' + icon("refresh") + '</button>' }) + offlineNotice() + '<div class="management-context"><span>' + icon("tools") + '</span><div><b>管理模式</b><small>日常浏览已暂停显示，离开工作台后恢复</small></div></div><div class="workbench-layout">' + workbenchNav + overview + '</div></section>';
    app.innerHTML = shell(content, "profile", { hideNav: true });
  }

  function dashboardTile(routeName, iconName, title, subtitle, status) {
    return '<button class="dashboard-tile" data-route="'+routeName+'" type="button"><span class="tile-top"><span class="tile-icon">'+icon(iconName)+'</span>'+(status?statusPill(status):'')+'</span><b>'+title+'</b><small>'+subtitle+'</small></button>';
  }

  function renderProfile() {
    const p = D.profile, pref = D.preferences;
    const historyCount = D.videos.filter(function(video){return video.progress_ms>0;}).length;
    const favoriteCount = D.videos.filter(function(video){return state.favorites[video.id];}).length;
    const content = '<section class="screen profile-screen">' +
      '<section class="private-summary"><span class="profile-avatar">南</span><div class="private-copy"><h2>'+esc(p.nickname)+'</h2><p>ImageFind 管理员 · 仅私人可见</p><span><i class="online-dot"></i> imagefind.local 已连接</span></div><button class="icon-button" data-action="theme-sheet" type="button" aria-label="外观设置">'+icon('settings')+'</button></section>' +
      '<div class="profile-shortcuts"><button data-route="history"><span>'+icon('clock')+'</span><b>观看历史</b><small>'+historyCount+' 条</small></button><button data-library-filter="favorites"><span>'+icon('star')+'</span><b>我的收藏</b><small>'+favoriteCount+' 项</small></button><button data-route="transfers"><span>'+icon('download')+'</span><b>离线内容</b><small>3 项</small></button></div>' +
      '<button class="creator-center" data-route="workbench" type="button"><span class="creator-icon">'+icon('tools')+'</span><span><b>服务工作台</b><small>数据源、传输、索引和系统维护</small></span><span class="creator-enter">管理 '+icon('chevron')+'</span></button>' +
      '<div class="list-section-title">播放与外观</div><div class="group-surface"><label class="list-item"><span class="list-icon">'+icon('play')+'</span><span class="list-copy"><b>自动连播</b><span>播完后继续推荐内容</span></span><button class="switch '+(pref.autoplay?'on':'')+'" data-pref="autoplay" type="button" role="switch" aria-checked="'+pref.autoplay+'" aria-label="自动连播"></button></label><label class="list-item"><span class="list-icon">'+icon('eye')+'</span><span class="list-copy"><b>隐私遮罩</b><span>浏览时模糊所有封面</span></span><button class="switch '+(state.privacy?'on':'')+'" data-pref="privacy" type="button" role="switch" aria-checked="'+state.privacy+'" aria-label="隐私遮罩"></button></label><button class="list-item" data-action="theme-sheet" type="button"><span class="list-icon">'+icon('settings')+'</span><span class="list-copy"><b>深色模式</b><span>跟随系统、亮色或暗色</span></span><span class="list-value">'+(state.theme==='dark'?'已开启':'未开启')+'</span>'+icon('chevron')+'</button></div>' +
      '<div class="list-section-title">账户与服务</div><div class="group-surface"><button class="list-item" data-route="tasks" type="button"><span class="list-icon">'+icon('clock')+'</span><span class="list-copy"><b>任务中心</b><span>后台任务、资源让行与失败重试</span></span><span class="list-value'+(jobGroupCounts().failed?' bad':'')+'">'+jobGroupCounts().failed+' 失败</span>'+icon('chevron')+'</button><button class="list-item" data-action="server-info" type="button"><span class="list-icon">'+icon('server')+'</span><span class="list-copy"><b>imagefind.local</b><span>ImageFind 1.4.0 · 直连模式</span></span><span class="list-value good">在线</span>'+icon('chevron')+'</button><button class="list-item" data-action="change-password" type="button"><span class="list-icon">'+icon('lock')+'</span><span class="list-copy"><b>安全与密码</b><span>更新管理员凭据</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="tokens" type="button"><span class="list-icon">'+icon('shield')+'</span><span class="list-copy"><b>API Token</b><span>管理外部访问凭证</span></span>'+icon('chevron')+'</button></div>' +
      '<div class="group-surface"><button class="list-item" data-action="logout" type="button"><span class="list-icon danger">'+icon('back')+'</span><span class="list-copy"><b style="color:var(--danger)">退出登录</b><span>断开当前设备会话</span></span></button></div></section>';
    app.innerHTML = shell(content, "profile");
  }

  function renderPlayer() {
    const video = D.videos.find(function(v){return v.id===state.currentVideo;}) || D.videos[0];
    if (state.playerTab === "suggestions") state.playerTab = "info";
    const currentTime = Math.min(state.currentTime || 0, video.duration_ms);
    const playerProgress = Math.max(0, Math.min(100, currentTime / video.duration_ms * 100));
    const tabs = [["markers","收藏时刻"],["info","详情"]];
    let tabBody = "";
    if (state.playerTab === "markers") tabBody = '<button class="button tonal wide" data-action="add-marker" type="button">'+icon('clock')+'添加当前时间点</button><div class="group-surface" style="margin:14px 0"><button class="list-item" data-action="seek"><span class="list-copy"><b>雾开始散开</b><span>30:45</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="seek"><span class="list-copy"><b>旧铁路石桥</b><span>31:15</span></span>'+icon('chevron')+'</button></div>';
    if (state.playerTab === "info") tabBody = '<div class="group-surface" style="margin:0"><button class="list-item" data-action="edit-metadata"><span class="list-copy"><b>标题</b><span>'+esc(video.title)+'</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="edit-metadata"><span class="list-copy"><b>系列</b><span>'+esc(video.series)+'</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="edit-metadata"><span class="list-copy"><b>来源</b><span>'+esc(video.source_name)+' · '+video.width+'×'+video.height+'</span></span></button><button class="list-item" data-action="edit-metadata"><span class="list-copy"><b>标签</b><span>'+video.tags.join(' · ')+'</span></span>'+icon('chevron')+'</button></div><button class="button danger wide" style="margin-top:16px" data-action="delete-video">从媒体库删除</button>';
    const player = '<div class="player-pane"><div class="player-wrap"><div class="player-art" style="'+artStyle(video.art)+'"></div><div class="player-scrim"></div><div class="player-top"><button class="icon-button" data-action="back" type="button" aria-label="返回">'+icon('back')+'</button><button class="icon-button" data-action="player-more" type="button" aria-label="更多播放选项">'+icon('more')+'</button></div><div class="player-center"><button class="play-big" data-action="toggle-play" type="button" aria-label="'+(state.playing?'暂停':'播放')+'">'+icon(state.playing?'pause':'play','solid')+'</button></div><div class="player-bottom"><input class="timeline-slider" id="timelineSlider" type="range" min="0" max="'+video.duration_ms+'" value="'+currentTime+'" style="--progress:'+playerProgress+'%" aria-label="播放进度" aria-valuetext="'+formatTime(currentTime)+' / '+video.duration+'"><div class="player-time"><span id="currentTimeLabel">'+formatTime(currentTime)+'</span><span>'+video.duration+'</span></div></div></div></div>';
    const recommendations = D.videos.filter(function(v){return v.id!==video.id;}).slice(0,4).map(function(v){return mediaCard(v,false);}).join("");
    const body = '<div class="detail-body">'+(currentTime===928000?'<button class="search-origin" data-route="search" type="button">'+icon('search')+'<span><b>来自搜索“'+esc(state.query)+'”</b><small>字幕 · '+formatTime(currentTime)+'</small></span>'+icon('chevron')+'</button>':'')+'<div class="video-content-summary"><b class="video-content-title">'+esc(video.title)+'</b><div class="video-content-meta"><button data-library-tab="series" type="button">'+esc(video.series)+' '+icon('chevron')+'</button><span>'+esc(video.source_name)+'</span><span>'+(video.width>=3840?'4K':'1080p')+'</span><span>'+video.duration+'</span></div></div><div class="detail-actions"><button class="detail-action '+(state.favorites[video.id]?'active':'')+'" data-action="toggle-favorite" data-video="'+video.id+'" aria-pressed="'+Boolean(state.favorites[video.id])+'">'+icon('star',state.favorites[video.id]?'solid':'')+'<b>收藏</b></button><button class="detail-action" data-action="add-marker">'+icon('clock')+'<b>记住此刻</b></button><button class="detail-action" data-action="player-more">'+icon('more')+'<b>更多</b></button></div><div class="privacy-note">'+icon('lock')+'<span>仅保存在你的 ImageFind 服务中</span></div><div class="tabbar" role="tablist" aria-label="视频详情">'+tabs.map(function(t){const active=state.playerTab===t[0];return '<button role="tab" aria-selected="'+active+'" tabindex="'+(active?'0':'-1')+'" class="'+(active?'active':'')+'" data-player-tab="'+t[0]+'">'+t[1]+'</button>';}).join("")+'</div>'+tabBody+'<div class="related-head"><b>同一资料库</b><span>继续浏览相关内容</span></div><div class="bili-feed player-related">'+recommendations+'</div></div>';
    app.innerHTML = shell('<section class="screen" style="padding:0"><div class="detail-layout">'+player+body+'</div></section>', "", { hideNav:true, immersive:true });
  }

  function renderSubroute(route) {
    const renderers = {
      activity: activityScreen, transfers: transfersScreen, files: filesScreen, trash: trashScreen, sources: sourcesScreen,
      tasks: tasksScreen, jobs: tasksScreen, models: modelsScreen, resources: resourcesScreen,
      diagnostics: diagnosticsScreen, backups: backupsScreen, tokens: tokensScreen, "tag-suggestions": suggestionsScreen,
      collection: collectionScreen, person: personScreen, history: historyScreen
    };
    const renderer = renderers[route];
    if (!renderer) { state.route = "home"; render(); return; }
    app.innerHTML = shell('<section class="screen subroute-screen">'+renderer()+'</section>', routeBelongs(route), { hideNav:true });
  }

  function routeBelongs(route) {
    return ["activity"].indexOf(route)>=0 ? "home" : (["collection","person","tag-suggestions"].indexOf(route)>=0 ? "library" : "profile");
  }

  function activityScreen() {
    return topbar("活动",{back:true,inline:true,sticky:true,action:'<button class="button compact tonal" data-action="mark-read">全部已读</button>'})+'<div class="list-section-title">今天</div><div class="group-surface">'+D.jobs.slice(0,4).map(function(j){return '<button class="list-item" data-route="tasks"><span class="list-icon '+(j.status==='failed'?'danger':j.status==='completed'?'success':'warning')+'">'+icon(j.status==='failed'?'close':j.status==='completed'?'check':'clock')+'</span><span class="list-copy"><b>'+esc(j.label)+'</b><span>'+esc(j.error||j.pause_reason||j.message)+'</span></span>'+jobStatusPill(j)+'</button>';}).join("")+'</div><div class="list-section-title">最近</div><div class="group-surface"><button class="list-item" data-route="tag-suggestions"><span class="list-icon">'+icon('tag')+'</span><span class="list-copy"><b>9 条标签建议等待审核</b><span>来自 4 个视频</span></span>'+icon('chevron')+'</button><button class="list-item" data-route="backups"><span class="list-icon success">'+icon('shield')+'</span><span class="list-copy"><b>完整备份已完成</b><span>昨天 03:20 · 246 MB</span></span>'+icon('chevron')+'</button></div>';
  }

  function historyScreen() {
    const history = D.videos.filter(function(video){return video.progress_ms>0;});
    return topbar("观看历史",{back:true,inline:true,sticky:true,action:'<button class="button compact outline" data-action="clear-history" type="button">清除记录</button>'})+'<div class="screen-inner history-intro">只记录在你的 ImageFind 服务中</div><div class="library-grid history-grid">'+history.map(function(video){return mediaCard(video,false);}).join("")+'</div>';
  }

  // ==========================================================================
  // 传输中心
  //
  // 信息层级：视图分段（上传记录 / 下载）→ 状态分段（全部 / 进行中 / 等待 / 失败 / 历史）
  // → 工具条（媒体库 / 搜索）→ 分组列表（失败置顶，历史默认收起）→ 分页。
  // 进度只对「接收中」与设备行显示真实字节百分比；其余阶段一律用阶段条，
  // 绝不出现 100% 的假进度（对应 Flutter 端 workbench_screens.dart:1278-1289 的问题）。
  // ==========================================================================

  const TRANSFER_GROUPS = ["failed", "active", "waiting", "done"];
  const UPLOAD_GROUP_ORDER = ["failed", "active", "waiting", "done"];
  const DOWNLOAD_GROUP_ORDER = ["failed", "active", "waiting", "paused", "done"];
  const JOB_GROUP_ORDER = ["failed", "active", "waiting", "done"];
  const OPEN_STATUS = "open";
  const DONE_STATUS = "done";
  const DOWNLOAD_KIND_LABELS = { http: "HTTP", magnet: "磁力", torrent: "种子" };
  let scaleUploadsCache = null;

  function uploadGroupOf(task) {
    if (task.status === "failed") return "failed";
    if (task.status === "queued" || task.status === "paused") return "waiting";
    if (task.status === "completed" || task.status === "cancelled") return "done";
    return "active";
  }
  function downloadBucketOf(task) {
    if (task.status === "failed" || task.status === "missing") return "failed";
    if (task.status === "paused") return "paused";
    if (task.status === "queued") return "waiting";
    if (task.status === "completed" || task.status === "cancelled") return "done";
    return "active";
  }
  function isDoneStatus(status) { return status === "completed" || status === "cancelled"; }
  function currentUploads() {
    if (state.scenario === "transfer-empty") return [];
    if (state.scenario === "transfer-scale") {
      if (!scaleUploadsCache) scaleUploadsCache = D.scaleUploads();
      return scaleUploadsCache;
    }
    return D.uploads;
  }
  function currentDownloads() { return state.scenario === "transfer-empty" ? [] : D.downloads; }
  function findUpload(id) { return currentUploads().filter(function (item) { return item.id === id; })[0]; }
  function findDownload(id) { return currentDownloads().filter(function (item) { return item.id === id; })[0]; }
  function taskName(task) { return task.title || task.filename || task.display_name || "任务"; }

  function filteredUploads() {
    const query = state.transferQuery.trim().toLowerCase();
    return currentUploads().filter(function (task) {
      if (state.transferLibrary !== "all" && task.source_id !== state.transferLibrary) return false;
      if (query && (task.filename + " " + task.title).toLowerCase().indexOf(query) < 0) return false;
      return true;
    });
  }
  function filteredDownloads() {
    const query = state.transferQuery.trim().toLowerCase();
    return currentDownloads().filter(function (task) {
      if (state.transferLibrary !== "all" && task.source_id !== state.transferLibrary) return false;
      if (query && task.display_name.toLowerCase().indexOf(query) < 0) return false;
      return true;
    });
  }
  function groupCounts(list, groupOf) {
    const counts = { failed: 0, active: 0, waiting: 0, paused: 0, done: 0, total: list.length };
    list.forEach(function (item) { counts[groupOf(item)] += 1; });
    counts.open = counts.failed + counts.active + counts.waiting + counts.paused;
    return counts;
  }
  function paginate(list, page) {
    const size = D.transferPageSize;
    const pages = Math.max(1, Math.ceil(list.length / size));
    const current = Math.min(Math.max(1, page), pages);
    return { items: list.slice((current - 1) * size, current * size), page: current, pages: pages, total: list.length };
  }

  /// 状态分段 → 显示哪些分组。open 是默认视图：只含未结束的任务，
  /// 已完成/已取消一律留在「已结束」里，不再混进默认视图。
  function groupsForStatus(order, status) {
    if (status === OPEN_STATUS) return order.filter(function (group) { return group !== DONE_STATUS; });
    if (status === DONE_STATUS) return [DONE_STATUS];
    return order.indexOf(status) >= 0 ? [status] : [DONE_STATUS];
  }
  /// 行序：分组优先（失败置顶），同组按创建时间倒序。
  function orderRows(list, groupOf, groups) {
    const rows = [];
    groups.forEach(function (group) {
      list.filter(function (item) { return groupOf(item) === group; })
        .sort(function (left, right) { return String(right.created_at).localeCompare(String(left.created_at)); })
        .forEach(function (item) { rows.push(item); });
    });
    return rows;
  }
  function statusSegmentItems(counts, doneLabel) {
    return [
      { id: OPEN_STATUS, label: "未结束", count: badgeCount(counts.open) },
      { id: "active", label: "进行中", count: badgeCount(counts.active) },
      { id: "waiting", label: "等待", count: badgeCount(counts.waiting) },
      { id: "failed", label: "失败", count: badgeCount(counts.failed) },
      { id: DONE_STATUS, label: doneLabel || "已结束", count: badgeCount(counts.done) }
    ];
  }

  /// 复用 .segmented 的 tablist 语义：每个 tablist 恰好一个 aria-selected 与一个 tabindex=0。
  function segmented(items, activeId, dataAttr, ariaLabel, extraClass) {
    return '<div class="segmented seg-counted' + (extraClass ? " " + extraClass : "") + '" role="tablist" aria-label="' + esc(ariaLabel) + '">' +
      items.map(function (item) {
        const active = item.id === activeId;
        return '<button role="tab" type="button" aria-selected="' + active + '" tabindex="' + (active ? "0" : "-1") +
          '" class="' + (active ? "active" : "") + '" ' + dataAttr + '="' + item.id + '">' +
          '<span class="seg-label">' + esc(item.label) + '</span>' +
          (item.count == null ? "" : '<span class="seg-count">' + esc(String(item.count)) + '</span>') +
          '</button>';
      }).join("") + '</div>';
  }
  /// 视图分段与状态分段并排一行：两个独立 tablist 才不会互相抢选中项。
  function surfaceBar(parts) { return '<div class="surface-bar">' + parts.join("") + '</div>'; }

  function activeStage(task) {
    const stages = task.stages || [];
    for (let index = 0; index < stages.length; index++) {
      if (stages[index].state === "active") return stages[index];
    }
    return null;
  }

  /// 状态列里的短标签：条形图旁边只放百分比或两三个字的状态词（列的宽度有限），
  /// 体积/速率/阶段名这类细节进副行——这样状态列不会撑破布局，也不会被截断。
  function uploadStatusNote(task) {
    if (task.status === "receiving" || task.status === "paused") return Math.round(task.progress * 100) + "%";
    if (task.status === "queued") return "等待通道";
    const index = stageIndexOfPhase(task.stage);
    const raw = stageProgressOf(task, index);
    const known = typeof raw === "number" && raw > 0 && raw < 1;
    if (index === 3) return "等待 AI";
    if (known) return Math.round(raw * 100) + "%";
    return task.status === "transferring" ? "进度未知" : "处理中";
  }
  /// 真进度：只有「接收中 / 已暂停」的设备行给字节百分比；其余阶段给阶段进度或不确定条，
  /// 绝不出现 100% 的假进度（对应 Flutter 端 workbench_screens.ts:1278-1289 的问题）。
  function uploadProgressBlock(task) {
    if (task.status === "failed" || task.status === "cancelled" || task.status === "completed") return "";
    const short = task.status === "receiving" || task.status === "paused";
    const index = stageIndexOfPhase(task.stage);
    const raw = stageProgressOf(task, index);
    const known = short ? true : (typeof raw === "number" && raw > 0 && raw < 1);
    const percent = short ? Math.round(task.progress * 100) : (known ? Math.round(raw * 100) : 38);
    const bar = known
      ? '<span class="row-bar"><span style="width:' + percent + '%"></span></span>'
      : '<span class="row-bar indeterminate"><span style="width:38%"></span></span>';
    return '<div class="row-progress">' + bar +
      '<span class="row-progress-label">' + esc(uploadStatusNote(task)) + '</span></div>';
  }

  function uploadBadges(task) {
    const badges = [];
    if (task.deduplicated) badges.push({ text: "SHA-256 安全秒传", tone: "" });
    if (task.resume_mode === "offset") badges.push({ text: "断点续传", tone: "" });
    if (task.recovery_state === "available") badges.push({ text: "恢复副本已保留", tone: "" });
    if (task.retry_count > 0) badges.push({ text: "自动重试 " + task.retry_count + " 次", tone: "warn" });
    if (task.requires_reupload) badges.push({ text: "源文件已丢失，需重新上传", tone: "danger" });
    if (!badges.length) return "";
    return '<div class="row-badges">' + badges.map(function (badge) {
      return '<span class="badge' + (badge.tone ? " " + badge.tone : "") + '">' + esc(badge.text) + '</span>';
    }).join("") + '</div>';
  }

  function stageStateText(stage) {
    if (stage.state === "completed") return "完成";
    if (stage.state === "active") return stage.progress > 0 && stage.progress < 1 ? Math.round(stage.progress * 100) + "%" : "进行中";
    if (stage.state === "failed") return "失败";
    if (stage.state === "cancelled") return "已取消";
    return "等待";
  }
  function stageList(task) {
    return '<ol class="stage-list">' + (task.stages || []).map(function (stage) {
      return '<li class="stage-item ' + stage.state + '"><span class="stage-dot" aria-hidden="true"></span>' +
        '<span class="stage-name">' + esc(stage.label) + '</span>' +
        '<span class="stage-value">' + esc(stageStateText(stage)) + '</span></li>';
    }).join("") + '</ol>';
  }

  // --------------------------------------------------------------------------
  // 行：只讲三件事（标题 · 状态 · 进度）。其余信息与全部操作都在详情弹层里。
  // 唯一的例外是失败行：多一行「为什么 + 下一步」说明与它的主操作按钮。
  // --------------------------------------------------------------------------

  // 一条记录 = 一行，列结构与 Web 端上传中心/任务中心一致：
  //   缩略图·通道 | 名称 + 副行 | 状态 | 目标 | 时间 | 体积·尝试 | 操作
  // 手机帧上是卡片形态（缩略图在左，名称/状态/元信息在右，操作在底部）；
  // 平板帧上同一份 DOM 变成真正的表格行（见 styles.css 的 @container (min-width: 880px)）。
  // 状态**只**出现在状态列：芯片 + 状态列内部的进度条；
  // 行背景、行阴影、缩略图占位块在所有状态下完全一致（见 audit 的 noStateStyling 断言）。
  // --------------------------------------------------------------------------

  const EMDASH = "—";
  /// 缺失值一律渲染破折号，不留空字符串。
  function dash(value) { return value == null || value === "" ? EMDASH : String(value); }

  function metaCell(label, value) {
    return '<div class="meta-cell"><span class="meta-label">' + esc(label) + '</span>' +
      '<span class="meta-value">' + esc(dash(value)) + '</span></div>';
  }
  function metaLine(cells) { return '<div class="row-meta">' + cells.join("") + '</div>'; }

  /// 中性占位块：所有状态同一个背景与前景，里面只放阶段序号或通道/类型字形。
  function placeholderBlock(glyph) {
    return '<span class="row-lead-block" aria-hidden="true"><span class="lead-glyph">' + esc(glyph) + '</span></span>';
  }
  /// 已入库的记录给影片封面（内容，不是状态着色）。
  function coverBlock(art) {
    return '<span class="row-lead-block has-cover"><span class="row-cover-art" style="' + artStyle(art) + '"></span></span>';
  }
  const STAGE_GLYPHS = ["①", "②", "③", "④"];
  function uploadLead(task) {
    if (task.cover_art) return coverBlock(task.cover_art);
    return placeholderBlock(STAGE_GLYPHS[Math.min(3, Math.max(0, stageIndexOfPhase(task.stage)))]);
  }
  function videoTitleFor(videoId) {
    const video = D.videos.filter(function (item) { return item.id === videoId; })[0];
    return video ? video.title : videoId;
  }

  /// 行的骨架：可点击的记录区（缩略图 + 名称/副行 + 状态 + 元信息）+ 操作列。
  /// 主操作按钮是 .row-tap 的兄弟节点，避免嵌套交互元素。
  function rowCard(task, group, opts) {
    const label = dash(opts.label);
    return '<article class="row-card" data-row="' + esc(task.id) + '" data-priority="' + group + '"' +
      (opts.lane ? ' data-lane="' + esc(opts.lane) + '"' : "") + '>' +
      '<div class="row-tap" role="button" tabindex="0" data-action="' + opts.detail + '" data-task="' + esc(task.id) +
        '" aria-label="' + esc(opts.ariaLabel || ("查看「" + label + "」详情")) + '">' +
        opts.lead +
        '<div class="row-main">' +
          '<div class="row-name"><b class="row-title">' + esc(label) + '</b></div>' +
          '<div class="row-status-cell">' + opts.status + '</div>' +
          opts.meta +
          (opts.sub ? '<p class="row-sub">' + esc(opts.sub) + '</p>' : "") +
        '</div>' +
      '</div>' +
      '<div class="row-actions">' +
        (opts.primary ? '<button class="button compact outline" data-action="' + opts.primary.action +
          '" data-task="' + esc(task.id) + '" data-op="' + opts.primary.op + '" type="button">' + esc(opts.primary.label) + '</button>' : "") +
        '<button class="icon-button" data-action="' + opts.detail + '" data-task="' + esc(task.id) +
          '" type="button" aria-label="更多操作：' + esc(label) + '">' + icon("more", "sm") + '</button>' +
      '</div>' +
      '</article>';
  }

  /// 表头行（只在宽到能当表格用时渲染；手机帧不渲染，与 Web 的卡片模式一致）。
  function rowHead(columns) {
    return '<div class="row-head" aria-hidden="true">' +
      '<span class="head-cell"></span>' +
      columns.map(function (label) { return '<span class="head-cell">' + esc(label) + '</span>'; }).join("") +
      '</div>';
  }
  const TRANSFER_COLUMNS = ["名称", "状态", "目标", "时间", "体积", "操作"];
  const JOB_COLUMNS = ["任务", "状态", "目标", "时间", "尝试", "操作"];

  /// 副行：失败行放「哪一步失败的 + 原因」，进行中行放体积/速率/阶段细节，其余行放服务端 message。
  function uploadSubLine(task) {
    const stages = task.stages || [];
    const index = stageIndexOfPhase(task.stage);
    const stage = stages[index];
    const stageName = stage ? stage.label : uploadPhaseLabel(task);
    if (task.status === "failed") {
      const raw = stageProgressOf(task, index);
      const pct = typeof raw === "number" && raw > 0 && raw < 1 ? " · " + Math.round(raw * 100) + "%" : "";
      const why = task.error || task.message || "";
      return "失败在「" + stageName + "」" + pct + (why ? " · " + why : "");
    }
    if (task.status === "cancelled") {
      return "已在「" + stageName + "」取消" + (task.message ? " · " + task.message : "");
    }
    if (task.status === "receiving" || task.status === "paused") {
      const transferred = formatSize(task.transferred_bytes) + " / " + formatSize(task.size_bytes);
      const speed = task.speed_bps > 0 ? " · " + formatSpeed(task.speed_bps) : "";
      return (task.status === "paused" ? "已暂停 · " : "") + transferred + speed;
    }
    if (task.status === "queued") return "尚未开始传输 · " + stageName;
    if (task.status === "completed") return task.message || stageName;
    return stageName + (task.status === "transferring" ? " · 进度由服务器返回" : index === 3 ? " · 等待 AI 队列" : "");
  }
  function uploadPrimaryAction(task) {
    if (task.requires_reupload) return { op: "reselect", label: "重新上传" };
    if (task.failure_stage === "catalog") return { op: "retry", label: "重新入库" };
    if (task.can_retry) return { op: "retry", label: "重试" };
    return null;
  }

  function uploadRow(task) {
    const failed = task.status === "failed";
    const done = isDoneStatus(task.status);
    const label = taskName(task);
    const primary = failed ? uploadPrimaryAction(task) : null;
    return rowCard(task, uploadGroupOf(task), {
      label: label,
      detail: "upload-detail",
      lead: uploadLead(task),
      status: statusPillLabel(uploadStatusLabel(task), uploadTone(task)) + (done || failed ? "" : uploadProgressBlock(task)),
      meta: metaLine([
        metaCell("目标", task.source),
        metaCell(done ? "完成" : "创建", relativeTime(done ? task.updated_at : task.created_at)),
        metaCell("体积", task.size_bytes > 0 ? formatSize(task.size_bytes) : "")
      ]),
      sub: uploadSubLine(task),
      primary: primary ? { action: "upload-task", op: primary.op, label: primary.label } : null
    });
  }

  function downloadProgressBlock(task) {
    const percent = Math.round((task.progress || 0) * 100);
    let bar;
    if (task.status === "downloading" || task.status === "paused") {
      bar = '<span class="row-bar"><span style="width:' + percent + '%"></span></span>';
    } else if (task.status === "queued") {
      bar = '<span class="row-bar indeterminate"><span style="width:38%"></span></span>';
    } else {
      return "";
    }
    // 状态列只放短标签，速率/剩余时间/文件数进副行。
    const short = task.status === "queued" ? "等待通道" : task.status === "paused" ? "已暂停" : percent + "%";
    return '<div class="row-progress">' + bar +
      '<span class="row-progress-label">' + esc(short) + '</span></div>';
  }
  function downloadSubLine(task) {
    const files = task.file_count ? task.file_count + " 个文件" : "";
    if (task.status === "failed" || task.status === "missing") return task.error || "下载失败，可重试";
    if (task.status === "downloading") {
      return [formatSpeed(task.speed_bps) + " · 剩余 " + formatEta(task.eta_seconds), files].filter(Boolean).join(" · ");
    }
    const note = task.status === "queued" ? "等待下载通道"
      : task.status === "paused" ? "已暂停，可继续"
      : task.status === "completed" ? "已写入媒体库"
      : "";
    return [note, files].filter(Boolean).join(" · ");
  }

  function downloadRow(task) {
    const failed = task.status === "failed" || task.status === "missing";
    const done = isDoneStatus(task.status);
    const tone = failed ? "error" : task.status === "completed" ? "success" : "running";
    return rowCard(task, downloadBucketOf(task), {
      label: task.display_name,
      detail: "download-detail",
      lead: placeholderBlock(DOWNLOAD_KIND_LABELS[task.kind] || task.kind || ""),
      status: statusPillLabel(downloadStatusLabel(task), tone) + (done || failed ? "" : downloadProgressBlock(task)),
      meta: metaLine([
        metaCell("目标", task.source),
        metaCell(done ? "完成" : "创建", relativeTime(done ? (task.updated_at || task.created_at) : task.created_at)),
        metaCell("体积", task.total_bytes > 0 ? formatSize(task.total_bytes) : "")
      ]),
      sub: downloadSubLine(task),
      primary: failed ? { action: "download-task", op: "retry", label: "重试下载" } : null
    });
  }

  /// 一条扁平列表，按状态优先级排序（失败 → 进行中 → 等待 → 已结束）。
  /// 表头只在宽帧上出现（手机帧用卡片形态，表头会变成重复信息）。
  function renderRowList(rows, rowFn, columns) {
    const head = columns && isTablet() ? rowHead(columns) : "";
    return '<section class="row-list">' + head + rows.map(rowFn).join("") + '</section>';
  }

  function transferPager(page, action) {
    // 页脚是解释差额的地方，所以这里给准确数字，不做 99+ 收口。
    const others = page.total - page.items.length;
    return '<nav class="transfer-pager" aria-label="任务分页">' +
      '<button class="button compact outline" data-action="' + action + '" data-page="' + (page.page - 1) + '" type="button"' + (page.page <= 1 ? " disabled" : "") + '>上一页</button>' +
      '<span class="pager-copy">第 ' + page.page + ' / ' + page.pages + ' 页<small>本页 ' + page.items.length + ' 条 · 共 ' + page.total + ' 条' +
        (others > 0 ? '（另有 ' + others + ' 条在其他页）' : '') + '</small></span>' +
      '<button class="button compact outline" data-action="' + action + '" data-page="' + (page.page + 1) + '" type="button"' + (page.page >= page.pages ? " disabled" : "") + '>下一页</button>' +
      '</nav>';
  }

  /// 一行工具条：媒体库 + 搜索 + 两个图标动作。压缩靠合并行，不靠缩小控件。
  function transferFilterBar() {
    const options = ['<option value="all"' + (state.transferLibrary === "all" ? " selected" : "") + '>全部媒体库</option>']
      .concat(D.libraries.map(function (library) {
        return '<option value="' + esc(library.id) + '"' + (state.transferLibrary === library.id ? " selected" : "") + '>' + esc(library.name) + '</option>';
      })).join("");
    return '<div class="filter-bar">' +
        '<span class="select-wrap"><select class="select-control" data-transfer-library aria-label="按媒体库筛选任务">' + options + '</select></span>' +
        '<span class="search-control">' + icon("search", "sm") + '<input type="search" data-transfer-query value="' + esc(state.transferQuery) + '" placeholder="文件名或标题" aria-label="搜索任务"></span>' +
        '<button class="icon-button" data-action="transfer-search" type="button" aria-label="应用筛选">' + icon("filter", "sm") + '</button>' +
        '<button class="icon-button" data-action="transfer-refresh" type="button" aria-label="刷新任务状态">' + icon("refresh", "sm") + '</button>' +
      '</div>';
  }

  function jobsFilterBar() {
    return '<div class="filter-bar">' +
        '<span class="search-control">' + icon("search", "sm") + '<input type="search" data-jobs-query value="' + esc(state.jobsQuery) + '" placeholder="任务名称、通道或错误" aria-label="搜索后台任务"></span>' +
        '<button class="icon-button" data-action="jobs-search" type="button" aria-label="应用筛选">' + icon("filter", "sm") + '</button>' +
        '<button class="icon-button" data-action="jobs-clear" type="button" aria-label="清除筛选条件">' + icon("close", "sm") + '</button>' +
      '</div>';
  }

  /// 传输中心 → 任务中心的唯一交叉入口，一行小字链接（触摸目标仍是 44/48）。
  /// 边界：任务中心只有 AI 识别与来源扫描，传输类任务就在本页。
  function pipelineLink() {
    return '<button class="inline-link" data-route="tasks" type="button">' + icon("clock", "xs") +
      '<span>AI 识别与来源扫描的进度在任务中心</span>' + icon("chevron", "xs") + '</button>';
  }

  /// 汇总不进可视区：计数已经在分段里，这里只留一个读屏用的实时区。
  function screenSummary(text) {
    return '<p class="visually-hidden" role="status">' + esc(text) + '</p>';
  }

  function transferPagerFor(page, action) {
    return page.pages > 1 ? transferPager(page, action) : (page.total > page.items.length ? transferPager(page, action) : "");
  }

  /// 屏幕上的每个计数都来自同一个列表：分段徽标、读屏汇总、分页总数都是这里算出来的。
  function viewCountsText(label, counts) {
    return label + "：未结束 " + counts.open + "，进行中 " + counts.active + "，等待 " + counts.waiting +
      "，失败 " + counts.failed + "，已结束 " + counts.done;
  }

  function transferEmptyState(filtered) {
    if (filtered) {
      return '<div class="empty-state compact"><div class="empty-visual">' + icon("filter", "lg") + '</div>' +
        '<h2>没有符合条件的任务</h2><p>当前筛选或搜索条件下没有任务记录。</p>' +
        '<button class="button primary" data-action="transfer-clear" type="button">清除筛选条件</button></div>';
    }
    return '<div class="empty-state"><div class="empty-visual">' + icon("upload", "lg") + '</div>' +
      '<h2>还没有传输任务</h2><p>从当前设备添加视频，或让 NAS 从链接后台下载；进度会在这里实时更新。</p>' +
      '<button class="button primary" data-action="new-transfer" type="button">添加视频</button></div>';
  }

  function transferNotices() {
    let html = "";
    if (state.scenario === "offline") {
      html += '<div class="notice warn">' + icon("server", "sm") + '<span><b>离线：仅显示上次同步的任务状态。</b><br>恢复连接后可以继续、重试或取消任务。</span></div>';
    }
    if (state.scenario === "transfer-error") {
      html += '<div class="notice danger">' + icon("close", "sm") + '<span><b>1 个上传任务校验失败。</b><br>原文件与恢复副本保持不变，可以安全重试；失败详情在任务行内。</span>' +
        '<button class="button compact outline" data-action="transfer-refresh" type="button">重试</button></div>';
    }
    return html;
  }

  function transfersScreen() {
    const isUploads = state.selectedTransferTab !== "download";
    const uploadList = filteredUploads();
    const downloadList = filteredDownloads();
    // 计数与列表同源：每个计数都是「这个控件选中时能触达的行数」。
    const uploads = groupCounts(uploadList, uploadGroupOf);
    const downloads = groupCounts(downloadList, downloadBucketOf);
    const uploadRows = orderRows(uploadList, uploadGroupOf, groupsForStatus(UPLOAD_GROUP_ORDER, state.transferStatus));
    const downloadRows = orderRows(downloadList, downloadBucketOf, groupsForStatus(DOWNLOAD_GROUP_ORDER, state.downloadStatus));
    const uploadPage = paginate(uploadRows, state.transferPage);
    const downloadPage = paginate(downloadRows, state.downloadPage);
    const viewTabs = segmented([
      { id: "upload", label: "上传", count: badgeCount(uploadRows.length) },
      { id: "download", label: "下载", count: badgeCount(downloadRows.length) }
    ], state.selectedTransferTab, "data-transfer-tab", "传输视图", "compact view");
    let statusTabs = "";
    let body = "";
    if (isUploads) {
      statusTabs = segmented(statusSegmentItems(uploads), state.transferStatus, "data-transfer-status", "上传任务状态", "compact scroll");
      body = transferFilterBar() +
        screenSummary(viewCountsText("上传任务", uploads)) +
        pipelineLink() +
        (uploadList.length
          ? renderRowList(uploadPage.items, uploadRow, TRANSFER_COLUMNS) + transferPagerFor(uploadPage, "transfer-page")
          : transferEmptyState(currentUploads().length > 0));
    } else {
      // 下载视图的分段与上传同形：未结束 / 进行中 / 等待 / 已暂停 / 失败 / 已结束。
      // （以前这里 slice(0,3) 把「失败」切掉了，失败的下载无法单独查看。）
      const downloadSegments = statusSegmentItems(downloads);
      statusTabs = segmented(
        downloadSegments.slice(0, 3)
          .concat([{ id: "paused", label: "已暂停", count: badgeCount(downloads.paused) }])
          .concat(downloadSegments.slice(3)),
        state.downloadStatus, "data-download-status", "下载任务状态", "compact scroll");
      body = transferFilterBar() +
        screenSummary(viewCountsText("下载任务", downloads)) +
        (downloadList.length && downloadPage.items.length
          ? renderRowList(downloadPage.items, downloadRow, TRANSFER_COLUMNS) + transferPagerFor(downloadPage, "download-page")
          : transferEmptyState(currentDownloads().length > 0));
    }
    return topbar("传输中心", { back: true, inline: true, sticky: true, action:
        '<button class="icon-button accent" data-action="new-transfer" type="button" aria-label="添加传输任务">' + icon("upload", "sm") + '</button>' }) +
      '<div class="pull-indicator" id="pullIndicator" aria-hidden="true">' + icon("refresh", "sm") + '<span>下拉刷新</span></div>' +
      surfaceBar([viewTabs, statusTabs]) + transferNotices() + body;
  }

  // --------------------------------------------------------------------------
  // 详情弹层：行上只留三件事，其余事实、徽标、阶段明细与全部操作都在这里。
  // 这里就是原来的 uploadActionSheet / jobActionSheet / downloadActionSheet，
  // 只是把「事实 + 阶段」补齐，没有新增另一种交互面。
  // --------------------------------------------------------------------------

  function factRow(label, value, tone) {
    return '<div class="fact-row"><span class="fact-label">' + esc(label) + '</span>' +
      '<span class="fact-value' + (tone ? " " + tone : "") + '">' + esc(value) + '</span></div>';
  }
  function factList(facts) {
    return '<div class="fact-list">' + facts.map(function (fact) {
      return factRow(fact[0], fact[1], fact[2]);
    }).join("") + '</div>';
  }
  function recoveryStateLabel(value) {
    const map = { available: "可用（可直接重试）", catalog: "已入库，可重建记录", missing: "已丢失，需重新选择文件", released: "已释放", receiving: "随任务保留" };
    return map[value] || value;
  }
  function sheetActions(scope, rows) {
    return '<div class="group-surface">' + rows.join("") + '</div>';
  }
  function sheetAction(scope, task, op, iconName, title, subtitle, danger) {
    return '<button class="list-item" data-action="' + scope + '-task" data-task="' + esc(task.id) + '" data-op="' + op + '" type="button">' +
      '<span class="list-icon' + (danger ? " danger" : "") + '">' + icon(iconName, "sm") + '</span>' +
      '<span class="list-copy"><b' + (danger ? ' class="danger-text"' : '') + '>' + esc(title) + '</b><span>' + esc(subtitle) + '</span></span>' +
      '</button>';
  }

  function uploadDetailSheet(task) {
    const rows = [];
    const push = function (op, iconName, title, subtitle, danger) { rows.push(sheetAction("upload", task, op, iconName, title, subtitle, danger)); };
    if (task.failure_stage === "catalog") push("retry", "refresh", "重新入库", "文件已在媒体来源中，只重新创建媒体库记录", false);
    else if (task.status === "failed") push("retry", "refresh", "重试", "从服务器已收到的分块继续处理", false);
    if (task.resume_mode === "offset" && task.status === "failed") push("resume_offset", "play", "从断点续传", "已收到的分块不会重传", false);
    if (task.requires_reupload) push("reselect", "upload", "重新上传", "本机暂存副本已丢失，需要重新选择同一个视频", false);
    if (task.device && task.status === "receiving") push("pause", "pause", "暂停上传", "保留本机副本与服务器已接收的分块", false);
    if (task.device && task.status === "paused") push("resume", "play", "继续上传", "跳过服务器已收到的分块", false);
    if (task.status === "completed") push("view", "library", "查看影片", "打开资料库中的这个视频", false);
    if (task.can_cancel) push("cancel", "close", "取消并清理", "删除服务器已接收的分块并释放暂存空间；已进入媒体库的文件不受影响", true);
    if (task.can_discard) push("discard", "trash", "删除任务与恢复副本", "永久删除任务记录与恢复副本，无法撤销", true);
    if (task.error) push("copy-error", "file", "复制失败详情", "复制完整错误信息，便于排查", false);

    const facts = uploadFacts(task);
    const note = task.error ? '<p class="sheet-note is-error">' + esc(task.error) + '</p>'
      : task.message ? '<p class="sheet-note">' + esc(task.message) + '</p>' : "";
    showSheet("上传任务详情",
      '<div class="sheet-row-head"><b>' + esc(taskName(task)) + '</b><span>' +
        esc(uploadStatusLabel(task) + " · " + formatSize(task.size_bytes)) + '</span></div>' +
      factList(facts) +
      uploadBadges(task) +
      note +
      '<div class="sheet-section-title">阶段明细</div>' + stageList(task) +
      sheetActions("upload", rows));
  }

  function uploadFacts(task) {
    const facts = [];
    facts.push(["体积", formatSize(task.size_bytes)]);
    if (task.status === "receiving" || task.status === "paused") {
      facts.push(["已传输", formatSize(task.transferred_bytes) + " / " + formatSize(task.size_bytes)]);
      facts.push(["速率", task.speed_bps > 0 ? formatSpeed(task.speed_bps) : "—"]);
    }
    facts.push(["相对时间", relativeTime(task.created_at) || "—"]);
    facts.push(["目标媒体库", (task.source || "—") + (task.relative_path ? " · " + task.relative_path : "")]);
    facts.push(["任务编号", task.id]);
    if (task.retry_count > 0) facts.push(["自动重试", task.retry_count + " 次"]);
    if (task.failure_stage) facts.push(["失败阶段", task.failure_stage === "catalog" ? "加入媒体库" : "转存"]);
    if (task.recovery_state) facts.push(["恢复副本", recoveryStateLabel(task.recovery_state)]);
    if (task.resume_mode === "offset") facts.push(["续传方式", "断点续传（已收到的分块不重传）"]);
    if (task.deduplicated) facts.push(["去重", "SHA-256 安全秒传，未重复传输"]);
    if (task.requires_reupload) facts.push(["需要处理", "源文件已丢失，需重新选择文件"], "warn");
    return facts;
  }

  function performUploadOp(id, op) {
    const task = findUpload(id);
    if (!task) { closeSheet(); return; }
    const name = taskName(task);
    if (op === "retry") {
      closeSheet();
      task.status = "queued";
      task.stage = "queued";
      task.stage_label = V.uploadPhase.queued;
      task.error = "";
      task.message = "已重新排队，等待上传通道";
      task.retry_count = (task.retry_count || 0) + 1;
      render();
      showToast("已重新排队「" + name + "」");
      return;
    }
    if (op === "pause") {
      closeSheet();
      task.status = "paused";
      task.can_cancel = true;
      render();
      showToast("已暂停「" + name + "」");
      return;
    }
    if (op === "resume") {
      closeSheet();
      task.status = "receiving";
      render();
      showToast("已继续上传「" + name + "」");
      return;
    }
    if (op === "reselect") {
      closeSheet();
      genericFormSheet("重新选择文件", [{ label: "文件", value: task.filename, help: "需要与原始文件一致的分块大小，才能复用服务器已收到的分块。" }], "开始续传");
      return;
    }
    if (op === "resume_offset") {
      closeSheet();
      task.status = "queued";
      task.stage = "queued";
      task.stage_label = V.uploadPhase.queued;
      task.error = "";
      task.message = "已从断点继续，等待上传通道";
      render();
      showToast("已从断点继续「" + name + "」");
      return;
    }
    if (op === "view") {
      closeSheet();
      navigate("library");
      showToast("已在资料库中打开对应影片");
      return;
    }
    if (op === "copy-error") {
      closeSheet();
      showToast("失败详情已复制");
      return;
    }
    if (op === "cancel") {
      confirmDanger("取消「" + name + "」", "服务器上已接收的分块会被删除并释放暂存空间，本机暂存副本也会清理；已进入媒体库的文件不受影响。", "取消并清理", function () {
        task.status = "cancelled";
        task.stage = "cancelled";
        task.stage_label = V.uploadPhase.cancelled;
        task.can_cancel = false;
        task.can_retry = false;
        task.message = "已取消，恢复副本已保留";
        task.recovery_state = "available";
        render();
        showToast("已取消并清理「" + name + "」");
      });
      return;
    }
    if (op === "discard") {
      confirmDanger("删除「" + name + "」及恢复副本", "这会永久删除任务记录与服务器上的恢复副本，无法撤销。已进入媒体库的文件不会被删除。", "永久删除", function () {
        task.status = "cancelled";
        task.stage = "cancelled";
        task.stage_label = V.uploadPhase.cancelled;
        task.can_cancel = false;
        task.can_retry = false;
        task.recovery_state = "released";
        task.message = "任务记录与恢复副本已删除";
        render();
        showToast("已删除任务记录与恢复副本");
      });
      return;
    }
    closeSheet();
  }

  function downloadFacts(task) {
    const facts = [];
    facts.push(["类型", DOWNLOAD_KIND_LABELS[task.kind] || task.kind]);
    facts.push(["体积", formatSize(task.total_bytes)]);
    if (task.status === "downloading" || task.status === "paused" || task.status === "failed") {
      facts.push(["已下载", formatSize(task.completed_bytes) + " / " + formatSize(task.total_bytes)]);
    }
    if (task.status === "downloading") {
      facts.push(["速率", formatSpeed(task.speed_bps)]);
      facts.push(["预计剩余", formatEta(task.eta_seconds)]);
    }
    facts.push(["文件数", task.file_count + " 个"]);
    facts.push(["相对时间", relativeTime(task.created_at) || "—"]);
    facts.push(["目标媒体库", (task.source || "—") + " · " + (task.relative_path || "/")]);
    facts.push(["任务编号", task.id]);
    return facts;
  }

  function downloadDetailSheet(task) {
    const rows = [];
    const push = function (op, iconName, title, subtitle, danger) { rows.push(sheetAction("download", task, op, iconName, title, subtitle, danger)); };
    if (task.status === "downloading") push("pause", "pause", "暂停下载", "已下载的部分会保留，可随时继续", false);
    if (task.status === "paused") push("resume", "play", "继续下载", "从已完成的偏移继续", false);
    if (task.status === "failed" || task.status === "missing") push("retry", "refresh", "重试下载", "保持同一目标媒体库与目录", false);
    if (task.status === "completed") push("play", "library", "查看影片", "打开资料库中的这个视频", false);
    push("delete", "trash", "删除任务", "未完成的暂存文件会一并删除；已写入媒体库的文件不受影响", true);
    showSheet("下载任务详情",
      '<div class="sheet-row-head"><b>' + esc(task.display_name) + '</b><span>' +
        esc(downloadStatusLabel(task) + " · " + formatSize(task.total_bytes)) + '</span></div>' +
      factList(downloadFacts(task)) +
      (task.error ? '<p class="sheet-note is-error">' + esc(task.error) + '</p>' : "") +
      sheetActions("download", rows));
  }

  function jobDetailSheet(job) {
    const rows = [];
    const push = function (op, iconName, title, subtitle, danger) { rows.push(sheetAction("job", job, op, iconName, title, subtitle, danger)); };
    if (job.status === "failed" || job.status === "cancelled") push("retry", "refresh", "重新排队", "按原有参数重新创建任务，不会重复处理已完成的项目", false);
    if (job.status === "running" || job.status === "queued" || job.status === "paused") push("cancel", "close", "取消任务", "任务会停止；已完成的处理结果会保留，可稍后重试", true);
    if (job.error) push("copy-error", "file", "复制失败详情", "复制完整错误信息，便于排查", false);
    const diagnostics = job.inference_diagnostics || {};
    const facts = [
      ["通道", jobLaneLabel(job.lane)],
      ["动作", jobKindLabel(job.kind)],
      ["状态", jobStatusLabel(job)],
      ["相对时间", relativeTime(job.created_at) || "—"],
      ["尝试次数", job.attempts + " 次"],
      ["进度", Math.round((job.progress || 0) * 100) + "%"]
    ];
    if (job.pause_reason) facts.push(["让行原因", job.pause_reason], "warn");
    if (diagnostics.actual_device) facts.push(["推理设备", diagnostics.actual_device]);
    if (diagnostics.fallback_reason) facts.push(["回退说明", diagnostics.fallback_reason], "warn");
    if (job.video_id) facts.push(["关联影片", job.video_id]);
    showSheet("任务详情",
      '<div class="sheet-row-head"><b>' + esc(job.label) + '</b><span>' +
        esc(jobLaneLabel(job.lane) + " · " + jobStatusLabel(job) + " · " + jobKindLabel(job.kind)) + '</span></div>' +
      factList(facts) +
      '<p class="sheet-note' + (job.error ? " is-error" : "") + '">' + esc(jobPrimaryLine(job)) + '</p>' +
      sheetActions("job", rows));
  }
  // 兼容旧调用名（审计与深链里可能出现）。
  function downloadActionSheet(task) { downloadDetailSheet(task); }
  function jobActionSheet(job) { jobDetailSheet(job); }

  function performDownloadOp(id, op) {
    const task = findDownload(id);
    if (!task) { closeSheet(); return; }
    const name = task.display_name;
    if (op === "pause") { closeSheet(); task.status = "paused"; task.speed_bps = 0; render(); showToast("已暂停「" + name + "」"); return; }
    if (op === "resume") { closeSheet(); task.status = "downloading"; task.speed_bps = 12582912; render(); showToast("已继续下载「" + name + "」"); return; }
    if (op === "retry") { closeSheet(); task.status = "queued"; task.error = ""; render(); showToast("已重新排队「" + name + "」"); return; }
    if (op === "play") { closeSheet(); navigate("library"); return; }
    if (op === "delete") {
      confirmDanger("删除「" + name + "」", "未完成的暂存文件会一并删除；已写入媒体库的文件不受影响。", "删除任务", function () {
        task.status = "cancelled";
        task.message = "任务记录已删除";
        render();
        showToast("已删除下载任务");
      });
      return;
    }
    closeSheet();
  }


  function filesScreen() {
    return topbar("文件",{back:true,inline:true,sticky:true,action:'<button class="icon-button" data-action="file-more" type="button" aria-label="文件操作">'+icon('more')+'</button>'})+'<div class="toolbar"><button class="button compact outline" data-action="source-picker">本地影库 '+icon('chevron')+'</button><span class="spacer"></span><button class="button compact primary" data-action="new-folder">新建文件夹</button></div><div class="path-hint">/ vol1 / media</div><div class="group-surface">'+D.files.map(function(f){return '<button class="list-item" data-action="'+(f.type==='directory'?'open-folder':'file-detail')+'"><span class="list-icon">'+icon(f.type==='directory'?'folder':'file')+'</span><span class="list-copy"><b>'+esc(f.name)+'</b><span>'+f.size+' · '+f.modified+'</span></span>'+icon('chevron')+'</button>';}).join("")+'</div>';
  }

  function trashScreen() {
    return topbar("回收站",{back:true,inline:true,sticky:true,action:'<button class="button compact danger" data-action="empty-trash">清空</button>'})+'<div class="notice info">'+icon('trash')+'<span>项目保留 30 天。恢复后会自动刷新对应数据源。</span></div><div class="group-surface">'+D.files.slice(3).map(function(f){return '<div class="list-item"><span class="list-icon">'+icon('file')+'</span><span class="list-copy"><b>'+esc(f.name)+'</b><span>'+f.size+' · 还剩 26 天</span></span><button class="button compact tonal" data-action="restore-file">恢复</button></div>';}).join("")+'</div>';
  }

  function sourcesScreen() {
    return topbar("数据源",{back:true,inline:true,sticky:true,action:'<button class="icon-button accent" data-action="new-source" aria-label="添加数据源">'+icon('server')+'</button>'})+'<div class="notice info">'+icon('check')+'<span>3 个数据源均在线。最近扫描：2 分钟前。</span></div><div class="group-surface">'+D.sources.map(function(s){return '<button class="list-item" data-action="source-detail"><span class="list-icon '+(s.writable?'success':'')+'">'+icon('server')+'</span><span class="list-copy"><b>'+esc(s.name)+'</b><span>'+s.kind.toUpperCase()+' · '+s.path+'</span><span class="progress-track" style="position:relative;left:auto;right:auto;bottom:auto;margin-top:8px"><span style="width:'+s.used+'%"></span></span></span><span class="list-value good">在线<br><small>'+s.available+' 可用</small></span>'+icon('chevron')+'</button>';}).join("")+'</div>';
  }

  // ==========================================================================
  // 任务中心
  //
  // 一行顶栏（通道分段 + 状态分段并排）→ 一行工具条 → 一条通道资源条
  // → 分组列表（失败置顶，不可折叠）→ 分页。首行以上的高度必须 ≤180px。
  // ==========================================================================


  function jobGroupOf(job) {
    if (job.status === "failed") return "failed";
    if (job.status === "queued") return "waiting";
    if (job.status === "completed" || job.status === "cancelled") return "done";
    return "active";
  }
  function findJob(id) { return D.jobs.filter(function (job) { return job.id === id; })[0]; }
  // --------------------------------------------------------------------------
  // 边界：任务中心 = 非传输类后台任务（AI 识别 + 来源扫描）。
  // 上传转存 / 后台下载属于上传中心；它们的任务数据保留在 D.jobs 里，
  // 作为「任务中心不得显示」的负例，只用来生成一条资源让行提示。
  // --------------------------------------------------------------------------
  const OWNED_JOB_LANES = ["ai", "scan"];
  const EXTERNAL_JOB_LANES = ["transfer", "download"];
  /// 任务中心拥有的任务（唯一的入口列表，所有计数都从它派生）。
  function ownedJobs() {
    if (state.scenario === "jobs-empty") return [];
    return D.jobs.filter(function (job) { return OWNED_JOB_LANES.indexOf(job.lane) >= 0; });
  }
  /// 关键字筛选（不含通道）：通道徽标与通道资源条必须与「当前选中的通道」无关，
  /// 否则选中某个通道后其它通道会显示 0/0。
  function jobsForQuery() {
    const pool = ownedJobs();
    const query = state.jobsQuery.trim().toLowerCase();
    if (!query) return pool;
    return pool.filter(function (job) {
      const haystack = [job.label, job.message, job.error, job.pause_reason, jobKindLabel(job.kind), jobLaneLabel(job.lane)]
        .filter(Boolean).join(" ").toLowerCase();
      return haystack.indexOf(query) >= 0;
    });
  }
  function filteredJobs() {
    const pool = jobsForQuery();
    return state.selectedJobLane === "all" ? pool : pool.filter(function (job) { return job.lane === state.selectedJobLane; });
  }
  function jobStatusBucket(job) { return jobGroupOf(job); }
  function laneMeta(id) {
    return D.jobLanes.filter(function (lane) { return lane.id === id; })[0] || D.jobLanes[0];
  }
  /// 通道计数也从任务列表算：屏幕上任何「几个任务」都来自同一份数据。
  /// 只有并发上限、让行原因、暂停标记这类资源事实来自 /system/resources（D.jobLaneStatus）。
  function laneCounts(list) {
    const counts = {};
    OWNED_JOB_LANES.forEach(function (id) {
      const lane = list.filter(function (job) { return job.lane === id; });
      counts[id] = {
        running: lane.filter(function (job) { return job.status === "running"; }).length,
        queued: lane.filter(function (job) { return job.status === "queued"; }).length,
        yielding: lane.some(function (job) { return job.status === "paused"; }) || Boolean((D.jobLaneStatus[id] || {}).pressure_reason)
      };
    });
    return counts;
  }
  function laneRunningCount(list) {
    const counts = laneCounts(list);
    return OWNED_JOB_LANES.reduce(function (sum, id) { return sum + counts[id].running; }, 0);
  }
  function laneQueuedCount(list) {
    const counts = laneCounts(list);
    return OWNED_JOB_LANES.reduce(function (sum, id) { return sum + counts[id].queued; }, 0);
  }
  function laneShortCount(counts, id) {
    return counts[id].running + "/" + counts[id].queued;
  }
  /// 非自有通道（上传转存 / 后台下载）是否正在占用资源——口径就是 /system/resources
  /// 的 jobLaneStatus（running / paused / pressure_reason），不用任务行去猜。
  /// 真则给出交叉提示；只报事实，不复制它们的任务。
  function externalLanePressure() {
    return EXTERNAL_JOB_LANES.map(function (id) {
      const status = D.jobLaneStatus[id] || {};
      return {
        id: id,
        label: jobLaneLabel(id),
        running: status.running || 0,
        paused: status.paused || 0,
        reason: status.pressure_reason || "",
        busy: (status.running || 0) > 0 || (status.paused || 0) > 0 || Boolean(status.pressure_reason)
      };
    }).filter(function (lane) { return lane.busy; });
  }
  function retryableFailedCount(list) {
    return list.filter(function (job) { return job.status === "failed" && job.retryable; }).length;
  }
  /// 工作台 / 我的页面上的任务计数同样从任务列表派生：mock 操作改状态后不会留下陈旧数字。
  /// 默认口径是任务中心自有的通道（AI 识别 + 来源扫描），与那个页面看到的一致。
  function jobGroupCounts(list) { return groupCounts(list || ownedJobs(), jobGroupOf); }

  /// 通道资源条：只画自有通道（AI 识别 / 来源扫描）两张卡，一行。
  /// 同一行右侧是边界链接：非自有通道正在占用资源时它变成「让行提示」（点名是哪条通道），
  /// 否则它就是常态的边界说明（上传与下载在上传中心）。
  /// 两者共用一个 44px 行，所以边界信息不额外占高度；链接是 .lane-strip 的兄弟节点，
  /// 不会嵌进 role=button 里。
  function laneStrip(list) {
    const counts = laneCounts(list);
    const cards = OWNED_JOB_LANES.map(function (id) {
      const yielding = counts[id].yielding;
      return '<article class="lane-card' + (yielding ? " is-paused" : "") + '">' +
        '<b>' + esc(jobLaneLabel(id)) + '</b>' +
        '<p>' + counts[id].running + '/' + counts[id].queued +
        (yielding ? ' <span class="lane-flag">让行</span>' : "") + '</p>' +
        '</article>';
    }).join("");
    const reasons = OWNED_JOB_LANES.map(function (id) {
      const status = D.jobLaneStatus[id] || {};
      return '<li><b>' + esc(jobLaneLabel(id)) + '</b> 并发 ' + status.limit +
        (status.pressure_reason ? " · " + esc(status.pressure_reason) : " · 资源充足，未触发让行") + '</li>';
    }).join("");
    const busy = externalLanePressure();
    const laneNames = busy.map(function (lane) { return lane.label; }).join("、");
    // 让行提示只在非自有通道确实忙的时候出现（进程/排队/暂停/压力原因任一成立）。
    const note = busy.length
      ? { text: laneNames + "占用资源", label: laneNames + "正在占用后台资源；去上传中心查看上传与下载进度" }
      : { text: "上传与下载在上传中心", label: "上传与下载的进度在上传中心" };
    return '<div class="lane-row">' +
        '<div class="lane-strip' + (state.laneStripOpen ? " open" : "") + '" role="button" tabindex="0" ' +
          'data-action="toggle-lane-strip" aria-expanded="' + Boolean(state.laneStripOpen) + '" aria-label="通道资源与让行详情">' +
          '<div class="lane-cards">' + cards + '</div>' +
          (state.laneStripOpen ? '<ul class="lane-reasons">' + reasons + '</ul>' +
            '<p class="lane-reasons-note">AI 识别与来源扫描各自单并发；前台访问优先，上传与下载的进度在上传中心。</p>' : "") +
        '</div>' +
        '<button class="lane-note' + (busy.length ? " is-busy" : "") + '" data-route="transfers" type="button" ' +
          'aria-label="' + esc(note.label) + '">' + (busy.length ? icon("server", "xs") : "") +
          '<span>' + esc(note.text) + '</span>' + icon("chevron", "xs") + '</button>' +
      '</div>';
  }

  function jobPrimaryLine(job) {
    return job.error || job.pause_reason || job.message || "等待更新";
  }
  function jobProgressBlock(job) {
    if (job.status === "completed" || job.status === "failed" || job.status === "cancelled") return "";
    const running = job.status === "running";
    // 状态列只放短标签（百分比或两三字状态词），说明文字进副行。
    const label = running ? Math.round((job.progress || 0) * 100) + "%" :
      job.status === "queued" ? "等待调度" : "让行中";
    return '<div class="row-progress"><span class="row-bar' + (running ? "" : " indeterminate") + '"><span style="width:' + (running ? Math.round((job.progress || 0) * 100) : 38) + '%"></span></span>' +
      '<span class="row-progress-label">' + esc(label) + '</span></div>';
  }
  /// 任务行：与传输中心同一套列（通道块 · 名称 · 状态 · 目标=关联影片 · 时间 · 尝试 · 操作）。
  /// 通道块编码的是「通道」这条轴，不是状态；状态只在状态列。
  const LANE_GLYPHS = { ai: "AI", transfer: "转存", download: "下载", scan: "扫描" };
  function jobRow(job) {
    const failed = job.status === "failed";
    const done = isDoneStatus(job.status);
    return rowCard(job, jobGroupOf(job), {
      label: job.label,
      detail: "job-detail",
      lane: job.lane,
      ariaLabel: "查看「" + job.label + "」详情（通道：" + jobLaneLabel(job.lane) + "）",
      lead: placeholderBlock(LANE_GLYPHS[job.lane] || ""),
      status: jobStatusPill(job) + (done || failed ? "" : jobProgressBlock(job)),
      meta: metaLine([
        metaCell("目标", job.video_id ? videoTitleFor(job.video_id) : ""),
        metaCell(done ? "完成" : "创建", relativeTime(done ? (job.updated_at || job.created_at) : job.created_at)),
        metaCell("尝试", job.attempts ? job.attempts + " 次" : "")
      ]),
      sub: job.error || job.pause_reason || job.message || "",
      primary: failed ? { action: "job-task", op: "retry", label: "重试" } : null
    });
  }

  function performJobOp(id, op) {
    const job = findJob(id);
    if (!job) { closeSheet(); return; }
    if (op === "retry") {
      closeSheet();
      job.status = "queued";
      job.progress = 0;
      job.error = "";
      job.message = "已重新排队，等待资源";
      render();
      showToast("已重新排队「" + job.label + "」");
      return;
    }
    if (op === "copy-error") { closeSheet(); showToast("失败详情已复制"); return; }
    if (op === "cancel") {
      confirmDanger("取消「" + job.label + "」", "任务会立即停止；已完成的处理结果会保留，之后可以重新排队。", "取消任务", function () {
        job.status = "cancelled";
        job.message = "用户已取消";
        job.pause_reason = null;
        render();
        showToast("已取消任务");
      });
      return;
    }
    closeSheet();
  }

  function retryAllFailed() {
    // 与按钮上显示的数字同源：当前通道 + 关键字筛选下可重试的失败行。
    const targets = filteredJobs().filter(function (job) { return job.status === "failed" && job.retryable; });
    const count = targets.length;
    if (!count) { showToast("当前筛选下没有仍需重试的失败任务"); return; }
    const scope = state.selectedJobLane === "all" ? "全部通道" : jobLaneLabel(state.selectedJobLane);
    const hint = state.jobsQuery.trim() ? "，关键字「" + state.jobsQuery.trim() + "」" : "";
    confirmDanger("重试全部失败任务", "范围：" + scope + hint + "。将重新排队 " + count +
      " 个尚未被后续任务取代的失败记录；正在运行、已完成或已被新任务接管的记录不会重复创建。", "重新排队 " + count + " 个任务", function () {
      targets.forEach(function (job) {
        job.status = "queued";
        job.progress = 0;
        job.error = "";
        job.message = "已重新排队，等待资源";
      });
      render();
      showToast("已重新排队 " + count + " 个失败任务");
    });
  }

  function tasksScreen() {
    const laneJobs = filteredJobs();
    const lanePool = jobsForQuery();
    // 计数与列表同源：状态徽标/pager/重试数量来自 laneJobs（通道已筛选），
    // 通道徽标与资源条来自 lanePool（只受关键字影响）。
    const counts = groupCounts(laneJobs, jobGroupOf);
    const rows = orderRows(laneJobs, jobGroupOf, groupsForStatus(JOB_GROUP_ORDER, state.jobsStatus));
    const page = paginate(rows, state.jobsPage);
    const lanes = laneCounts(lanePool);
    const retryCount = retryableFailedCount(laneJobs);
    const laneTabs = segmented(D.jobLanes.map(function (lane) {
      if (lane.id === "all") return { id: lane.id, label: lane.label, count: badgeCount(rowsForLaneAll(lanePool).length) };
      return { id: lane.id, label: lane.label, count: laneShortCount(lanes, lane.id) };
    }), state.selectedJobLane, "data-job-lane", "任务通道", "compact scroll");
    const statusTabs = segmented(statusSegmentItems(counts), state.jobsStatus, "data-jobs-status", "任务状态", "compact scroll");
    let list = "";
    if (!laneJobs.length) {
      // 区分「真的没有任务」与「被通道/关键字筛掉了」。
      const narrowed = state.scenario !== "jobs-empty" && (state.jobsQuery.trim() !== "" || state.selectedJobLane !== "all");
      list = narrowed
        ? '<div class="empty-state compact"><div class="empty-visual">' + icon("filter", "lg") + '</div><h2>没有符合条件的任务</h2>' +
          '<p>当前通道或关键字下没有后台任务。</p><button class="button primary" data-action="jobs-clear" type="button">清除筛选条件</button></div>'
        : '<div class="empty-state"><div class="empty-visual">' + icon("clock", "lg") + '</div><h2>没有后台任务</h2>' +
          '<p>AI 识别与来源扫描任务会在这里排队；上传与下载的进度在上传中心。</p>' +
          '<button class="button primary" data-route="sources" type="button">前往数据源</button></div>';
    } else if (!page.items.length) {
      list = '<div class="empty-state compact"><div class="empty-visual">' + icon("filter", "lg") + '</div><h2>没有符合条件的任务</h2>' +
        '<p>换个状态或通道继续查看。</p><button class="button primary" data-action="jobs-clear" type="button">查看全部</button></div>';
    } else {
      list = renderRowList(page.items, jobRow, JOB_COLUMNS) + transferPagerFor(page, "jobs-page");
    }
    return topbar("任务中心", { back: true, inline: true, sticky: true, action:
        '<button class="button compact outline" data-action="retry-all-failed" type="button"' + (retryCount ? "" : " disabled") + '>重试全部失败 (' + retryCount + ')</button>' +
        '<button class="icon-button" data-action="refresh" type="button" aria-label="刷新后台任务">' + icon("refresh", "sm") + '</button>' }) +
      '<div class="pull-indicator" id="pullIndicator" aria-hidden="true">' + icon("refresh", "sm") + '<span>下拉刷新</span></div>' +
      (state.scenario === "offline"
        ? '<div class="notice warn">' + icon("server", "sm") + '<span><b>离线：仅显示上次同步的任务状态。</b><br>恢复连接后可以重试或取消任务。</span></div>'
        : "") +
      surfaceBar([laneTabs, statusTabs]) + jobsFilterBar() + laneStrip(lanePool) +
      screenSummary(viewCountsText("后台任务", counts)) +
      list;
  }
  /// 「全部」通道徽标 = 当前状态段能触达的行数（与状态徽标同源）。
  function rowsForLaneAll(list) {
    return orderRows(list, jobGroupOf, groupsForStatus(JOB_GROUP_ORDER, state.jobsStatus));
  }

  function jobsScreen() { return tasksScreen(); }


  function modelsScreen() {
    const missing = state.scenario==='model-missing';
    return topbar("AI 模型与索引",{back:true,inline:true,sticky:true,action:'<button class="icon-button" data-action="model-config" aria-label="模型设置">'+icon('settings')+'</button>'})+(missing?'<div class="notice danger">'+icon('cpu')+'<span>画面语义模型不可用，以图搜图和自然语言画面检索已暂停。</span></div>':'')+'<div class="group-surface">'+D.models.map(function(m,index){const ready=missing&&index===0?false:m.ready;return '<div class="list-item"><span class="list-icon '+(ready?'success':'warning')+'">'+icon('cpu')+'</span><span class="list-copy"><b>'+esc(m.name)+'</b><span>'+esc(m.description)+' · '+m.size+'</span></span>'+(ready?'<span class="list-value good">'+m.version+'<br>可用</span>':'<button class="button compact primary" data-action="install-model">安装</button>')+'</div>';}).join("")+'</div><div class="group-surface"><button class="list-item" data-action="reconcile-index"><span class="list-icon">'+icon('refresh')+'</span><span class="list-copy"><b>检查并修复索引</b><span>重新排队缺失或过期的索引任务</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="upload-model"><span class="list-icon">'+icon('upload')+'</span><span class="list-copy"><b>离线模型包</b><span>上传 .tar.gz 或下载准备脚本</span></span>'+icon('chevron')+'</button></div>';
  }

  function resourcesScreen() {
    const r=D.resources;
    return topbar("资源控制",{back:true,inline:true,sticky:true,action:'<button class="icon-button" data-action="refresh" aria-label="刷新资源状态">'+icon('refresh')+'</button>'})+'<div class="workbench-hero"><div class="health-row"><span class="health-orb">'+icon('check')+'</span><span class="health-copy"><b>均衡模式</b><span>系统会在设备繁忙时自动让出资源</span></span><button class="switch '+(r.paused?'':'on')+'" data-action="pause-ai" role="switch" aria-checked="'+(!r.paused)+'" aria-label="AI 任务开关"></button></div><div class="metric-strip"><div class="metric"><b>'+r.cpu+'%</b><span>CPU</span></div><div class="metric"><b>'+r.memory+'%</b><span>内存</span></div><div class="metric"><b>'+r.gpu+'%</b><span>GPU</span></div></div></div><div class="list-section-title">性能档位</div><div class="segmented" role="tablist" aria-label="性能档位"><button role="tab" aria-selected="false" tabindex="-1" data-resource-profile="quiet">安静</button><button role="tab" aria-selected="true" tabindex="0" class="active" data-resource-profile="balanced">均衡</button><button role="tab" aria-selected="false" tabindex="-1" data-resource-profile="turbo">极速</button></div><div class="group-surface"><button class="list-item" data-action="resource-limits"><span class="list-copy"><b>暂停阈值</b><span>CPU 85% · 保留内存 2 GB</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="gpu-mode"><span class="list-copy"><b>GPU 策略</b><span>balanced · 2 条并行流</span></span>'+icon('chevron')+'</button></div><div class="list-section-title">缓存与后台服务</div><div class="group-surface"><button class="list-item" data-action="cleanup-cache"><span class="list-icon">'+icon('trash')+'</span><span class="list-copy"><b>清理远程缓存</b><span>'+r.remote_cache+' 可释放</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="reconcile-rclone"><span class="list-icon success">'+icon('server')+'</span><span class="list-copy"><b>Rclone 后台进程</b><span>'+r.rclone+' · 3 个挂载</span></span>'+icon('chevron')+'</button></div>';
  }

  function diagnosticsScreen() {
    return topbar("系统诊断",{back:true,inline:true,sticky:true,action:'<button class="button compact outline" data-action="copy-diagnostics">复制摘要</button>'})+'<div class="notice info">'+icon('shield')+'<span>未发现严重问题。诊断数据仅显示在本设备。</span></div><div class="list-section-title">核心服务</div><div class="group-surface">'+diagRow('数据库','PostgreSQL · 7 个活跃连接','good')+diagRow('推理服务','运行中 · 队列 2','good')+diagRow('事件流','3 个客户端 · 0 次丢失','good')+diagRow('远程缓存','28.6 GB · 命中率 74%','good')+'</div><div class="list-section-title">需要留意</div><div class="group-surface">'+diagRow('磁盘占用','72% · 建议保留至少 10%','warn')+diagRow('失败任务','过去 24 小时 1 项','bad')+'</div>';
  }

  function diagRow(name,value,status){return '<div class="list-item"><span class="list-icon '+(status==='good'?'success':status==='bad'?'danger':'warning')+'">'+icon(status==='good'?'check':status==='bad'?'close':'clock')+'</span><span class="list-copy"><b>'+name+'</b><span>'+value+'</span></span><span class="list-value '+status+'">'+(status==='good'?'正常':status==='bad'?'异常':'注意')+'</span></div>';}

  function backupsScreen() {
    return topbar("备份与恢复",{back:true,inline:true,sticky:true,action:'<button class="icon-button accent" data-action="new-backup" aria-label="新建备份">'+icon('download')+'</button>'})+'<div class="workbench-hero"><div class="health-row"><span class="health-orb">'+icon('shield')+'</span><span class="health-copy"><b>备份状态良好</b><span>上次完整备份：昨天 03:20</span></span></div></div><div class="group-surface"><div class="list-item"><span class="list-icon success">'+icon('file')+'</span><span class="list-copy"><b>imagefind-full-0816.ifbackup</b><span>完整备份 · 246 MB · 昨天 03:20</span></span><button class="icon-button" data-action="download-backup">'+icon('download')+'</button></div><div class="list-item"><span class="list-icon success">'+icon('file')+'</span><span class="list-copy"><b>imagefind-keys-0809.ifbackup</b><span>密钥备份 · 18 KB · 8月9日</span></span><button class="icon-button" data-action="download-backup">'+icon('download')+'</button></div></div><div class="group-surface"><button class="list-item" data-action="restore-backup"><span class="list-icon warning">'+icon('upload')+'</span><span class="list-copy"><b>从备份恢复</b><span>选择 .ifbackup 文件并验证密码</span></span>'+icon('chevron')+'</button></div>';
  }

  function tokensScreen() {
    return topbar("API Token",{back:true,inline:true,sticky:true,action:'<button class="icon-button accent" data-action="new-token" aria-label="创建 Token">'+icon('shield')+'</button>'})+'<div class="notice info">'+icon('lock')+'<span>新 Token 只显示一次。请存放在安全的密码管理器中。</span></div><div class="group-surface"><div class="list-item"><span class="list-icon">'+icon('shield')+'</span><span class="list-copy"><b>播放器电视端</b><span>media:read · 上次使用 2 小时前</span></span><button class="icon-button danger" data-action="revoke-token">'+icon('trash')+'</button></div><div class="list-item"><span class="list-icon">'+icon('shield')+'</span><span class="list-copy"><b>自动化脚本</b><span>admin · 上次使用 3 天前</span></span><button class="icon-button danger" data-action="revoke-token">'+icon('trash')+'</button></div></div>';
  }

  function suggestionsScreen() {
    return topbar("标签建议",{back:true,inline:true,sticky:true,action:'<button class="button compact outline" data-action="analyze-tags">重新分析</button>'})+'<div class="segmented" role="tablist" aria-label="标签建议状态"><button role="tab" aria-selected="true" tabindex="0" class="active">待处理 9</button><button role="tab" aria-selected="false" tabindex="-1">已接受</button><button role="tab" aria-selected="false" tabindex="-1">已拒绝</button></div><div class="moment-list">'+D.searchHits.slice(0,3).map(function(h,index){return '<article class="moment-card"><div class="search-thumb" style="'+artStyle(h.art)+'"><span class="moment-time">'+h.time+'</span></div><div class="moment-body"><b>'+esc(h.display_name)+'</b><p class="evidence">建议标签：'+(['自然 / 山谷','氛围 / 安静','题材 / 旅行'][index])+'</p><div style="display:flex;gap:8px"><button class="button compact tonal" data-action="accept-suggestion">接受</button><button class="button compact outline" data-action="reject-suggestion">拒绝</button></div></div></article>';}).join("")+'</div>';
  }

  function collectionScreen(){const c=D.collections.find(function(x){return x.id===state.currentCollection;})||D.collections[0];return topbar(c.name,{back:true,inline:true,sticky:true,action:'<button class="icon-button" data-action="collection-more" aria-label="合集更多操作">'+icon('more')+'</button>'})+'<div class="screen-inner"><p style="color:var(--text-2);line-height:1.55">'+esc(c.description)+'</p></div>'+collectionDetailPanel(c);}
  function personScreen(){const p=D.people.find(function(x){return x.id===state.currentPerson;})||D.people[0];return topbar(p.name,{back:true,inline:true,sticky:true,action:'<button class="icon-button" data-action="person-more">'+icon('more')+'</button>'})+'<div class="profile-head"><span class="avatar" style="width:70px;height:70px"><span class="person-art" style="--coat:'+p.coat+';--skin:'+p.skin+'"></span></span><span class="profile-copy"><b>'+esc(p.name)+'</b><span>'+p.face_count+' 张人脸 · '+(p.is_named?'已命名':'待命名')+'</span></span><button class="button compact tonal" data-action="rename-person">编辑</button></div><div class="toolbar"><span class="toolbar-label">出现于 5 个视频</span><span class="spacer"></span><button class="button compact outline" data-action="split-person">拆分人脸</button></div><div class="library-grid">'+D.videos.slice(0,5).map(function(v){return mediaCard(v,false);}).join("")+'</div>';}

  function render() {
    setDevice();
    if (state.route === "connect") renderConnect();
    else if (state.route === "login") renderLogin();
    else if (state.route === "home") renderHome();
    else if (state.route === "search") renderSearch();
    else if (state.route === "library") renderLibrary();
    else if (state.route === "workbench") renderWorkbench();
    else if (state.route === "profile") renderProfile();
    else if (state.route === "player") renderPlayer();
    else renderSubroute(state.route);
    persist();
  }

  function navigate(route) {
    state.route = route;
    render();
  }

  function showToast(message) {
    const toast = document.createElement("div");
    toast.className = "toast";
    toast.textContent = message;
    toastRegion.appendChild(toast);
    setTimeout(function(){ toast.remove(); }, 2300);
  }

  function closeSheet() {
    sheetLayer.className = "sheet-layer";
    sheetLayer.innerHTML = "";
    if (sheetReturnFocus && typeof sheetReturnFocus.focus === "function") sheetReturnFocus.focus();
    sheetReturnFocus = null;
  }

  function showSheet(title, body, actions) {
    sheetReturnFocus = document.activeElement;
    sheetLayer.className = "sheet-layer open";
    sheetLayer.innerHTML = '<div class="sheet-scrim" data-action="close-sheet"></div><section class="sheet" role="dialog" aria-modal="true" aria-label="'+esc(title)+'"><div class="sheet-handle"></div><div class="sheet-head"><h2>'+esc(title)+'</h2><button class="icon-button" data-action="close-sheet" aria-label="关闭">'+icon('close')+'</button></div>'+body+(actions||'')+'</section>';
    requestAnimationFrame(function(){ const first=sheetLayer.querySelector('button,input,select,textarea,[tabindex]'); if(first)first.focus(); });
  }

  /// 破坏性操作的统一二次确认：说明后果，再执行。
  function confirmDanger(title, consequence, confirmText, run) {
    pendingConfirm = run;
    showSheet(title, '<div class="notice danger" style="margin:0 0 14px">' + icon("close") + '<span>' + esc(consequence) + '</span></div>',
      '<button class="button danger wide" data-action="confirm-pending" type="button">' + esc(confirmText) + '</button>');
  }

  function genericFormSheet(title, fields, confirmText) {    const body = fields.map(function(field){return '<div class="field"><label>'+esc(field.label)+'</label>'+(field.type==='textarea'?'<textarea>'+esc(field.value||'')+'</textarea>':'<input type="'+(field.type||'text')+'" value="'+esc(field.value||'')+'" placeholder="'+esc(field.placeholder||'')+'">')+(field.help?'<small>'+esc(field.help)+'</small>':'')+'</div>';}).join('');
    showSheet(title, body, '<button class="button primary wide" data-action="confirm-sheet">'+(confirmText||'保存')+'</button>');
  }

  function handleAction(action, target) {
    const videoId = target.dataset.video || state.currentVideo;
    const simpleSuccess = {
      refresh:"已刷新最新状态", "mark-read":"已将活动全部标记为已读",
      "restore-file":"项目已恢复，正在刷新数据源", "download-backup":"已开始下载备份", "download-video":"已加入设备下载",
      "accept-suggestion":"标签建议已接受", "reject-suggestion":"标签建议已拒绝", "analyze-tags":"分析任务已加入队列",
      "reconcile-index":"索引检查任务已加入队列", "install-model":"模型安装已加入队列",
      "reconcile-rclone":"已检查 Rclone 后台进程", "copy-diagnostics":"诊断摘要已复制", "pause-ai":"AI 任务状态已更新",
      "seek":"已跳转到对应时刻", "add-marker":"已在 30:45 添加时间点", "bulk-favorite":"已收藏所选视频"
    };
    if (simpleSuccess[action]) { showToast(simpleSuccess[action]); if(action==='accept-suggestion'||action==='reject-suggestion') target.closest('.moment-card,.list-item')?.remove(); return; }    if (action === "back") { const parent=routeBelongs(state.route); navigate(state.route==='player'?'home':parent); return; }
    if (action === "connect") { navigate("login"); return; }
    if (action === "login") { navigate("home"); showToast("已安全连接 imagefind.local"); return; }
    if (action === "search") { state.query=(document.getElementById('searchInput')||{}).value||state.query; state.searchDone=true; render(); showToast("已检索画面、字幕与元数据"); return; }
    if (action === "toggle-play") { state.playing=!state.playing; render(); return; }
    if (action === "toggle-like") { state.liked[videoId]=!state.liked[videoId]; render(); showToast(state.liked[videoId]?"已标记喜欢":"已取消喜欢"); return; }
    if (action === "toggle-favorite") { state.favorites[videoId]=!state.favorites[videoId]; render(); showToast(state.favorites[videoId]?"已加入收藏":"已移出收藏"); return; }
    if (action === "toggle-selection") { state.selectionMode=!state.selectionMode; if(!state.selectionMode)state.selectedVideos=[]; render(); return; }
    if (action === "search-filters" || action === "library-filter") {
      showSheet("筛选", '<div class="field"><label>数据源</label><select><option>全部数据源</option><option>本地影库</option><option>WebDAV 归档</option></select></div><div class="field"><label>最短时长</label><select><option>不限</option><option>10 分钟</option><option>30 分钟</option><option>60 分钟</option></select></div><div class="field"><label>清晰度</label><select><option>不限</option><option>4K</option><option>1080p 及以上</option></select></div><label class="list-item"><span class="list-copy"><b>包含人物</b><span>仅显示已识别人脸或演员的视频</span></span><button class="switch '+(state.filterPeople?'on':'')+'" data-filter-people type="button" role="switch" aria-checked="'+state.filterPeople+'" aria-label="包含人物"></button></label>', '<button class="button primary wide" data-action="confirm-sheet">应用筛选</button>'); return;
    }
    if (action === "image-search") { genericFormSheet("以图搜图",[{label:"查询图片",value:"山谷晨雾.jpg",help:"支持 JPEG、PNG、WebP、GIF 或 BMP；图片将在 1 小时后删除。"}],"上传并搜索"); return; }
    if (action === "new-transfer") { showSheet("添加到资料库",'<p class="sheet-intro">选择内容所在的位置。添加后会自动读取资料并建立搜索索引。</p><div class="add-primary-options"><button class="add-option" data-action="upload-file"><span class="list-icon">'+icon('upload')+'</span><span><b>从当前设备添加</b><small>选择照片或视频文件</small></span>'+icon('chevron')+'</button><button class="add-option" data-action="new-source"><span class="list-icon">'+icon('server')+'</span><span><b>连接媒体数据源</b><small>本地目录、WebDAV 或 AList</small></span>'+icon('chevron')+'</button></div><button class="other-add" data-action="other-add" type="button">其他添加方式 '+icon('chevron')+'</button>'); return; }
    if (action === "other-add") { showSheet("其他添加方式",'<p class="sheet-intro">这些方式适合已知下载地址或任务文件的高级用户。</p><button class="list-item" data-action="url-download"><span class="list-icon">'+icon('download')+'</span><span class="list-copy"><b>从 URL 或磁力链接添加</b><span>HTTP、HTTPS 或 Magnet</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="torrent-download"><span class="list-icon">'+icon('file')+'</span><span class="list-copy"><b>添加种子文件</b><span>最大 100 MB</span></span>'+icon('chevron')+'</button>'); return; }
    if (action === "upload-file") { genericFormSheet("上传视频",[{label:"文件",value:"林间慢行.mov"},{label:"目标数据源",value:"家庭媒体"},{label:"目标目录",value:"/旅行/待整理"},{label:"冲突处理",value:"自动重命名"}],"开始上传"); return; }
    if (action === "url-download") { genericFormSheet("URL 下载",[{label:"下载地址",placeholder:"https://example.com/video.mp4"},{label:"目标数据源",value:"家庭媒体"},{label:"目标目录",value:"/下载"}],"开始下载"); return; }
    if (action === "torrent-download") { genericFormSheet("种子下载",[{label:"种子文件",value:"field-recording-07.torrent"},{label:"目标数据源",value:"WebDAV 归档"}],"添加任务"); return; }
    if (action === "new-source") { showSheet("添加数据源",'<button class="list-item" data-action="source-local"><span class="list-icon">'+icon('folder')+'</span><span class="list-copy"><b>本地目录</b><span>NAS 或服务器上的本地路径</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="source-webdav"><span class="list-icon">'+icon('server')+'</span><span class="list-copy"><b>WebDAV</b><span>标准 WebDAV 服务</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="source-alist"><span class="list-icon">'+icon('shield')+'</span><span class="list-copy"><b>AList / OpenList</b><span>支持直连与加密模式</span></span>'+icon('chevron')+'</button>'); return; }
    if (action.indexOf("source-")===0 || action === "source-detail") { genericFormSheet(action==='source-detail'?"数据源详情":"连接数据源",[{label:"名称",value:"新的媒体库"},{label:"地址或路径",value:action==='source-local'?"/vol1/media":"https://nas.local/dav"},{label:"用户名",value:"imagefind"},{label:"密码",type:"password",value:"password"}],action==='source-detail'?"保存并测试":"连接并扫描"); return; }
    if (action === "new-collection") { genericFormSheet("新建合集",[{label:"名称",placeholder:"例如：周末片单"},{label:"简介",type:"textarea",placeholder:"介绍这个合集"}],"创建合集"); return; }
    if (action === "new-tag") { genericFormSheet("新建标签",[{label:"标签组",value:"题材"},{label:"名称",placeholder:"例如：山地"},{label:"AI 描述",type:"textarea",placeholder:"描述这个标签应匹配的画面或文本"}],"创建标签"); return; }
    if (action === "new-folder") { genericFormSheet("新建文件夹",[{label:"名称",placeholder:"文件夹名称"}],"创建"); return; }
    if (action === "edit-profile") { genericFormSheet("编辑个人资料",[{label:"昵称",value:D.profile.nickname}],"保存"); return; }
    if (action === "change-password") { genericFormSheet("修改密码",[{label:"当前密码",type:"password"},{label:"新密码",type:"password",help:"至少 10 个字符"},{label:"确认新密码",type:"password"}],"更新并重新登录"); return; }
    if (action === "new-token") { genericFormSheet("创建 API Token",[{label:"名称",value:"新的设备"},{label:"权限",value:"media:read"}],"创建 Token"); return; }
    if (action === "theme-sheet") { showSheet("选择主题",'<button class="list-item" data-set-theme="light"><span class="list-copy"><b>亮色</b><span>明亮环境下使用</span></span>'+(state.theme==='light'?icon('check'):'')+'</button><button class="list-item" data-set-theme="dark"><span class="list-copy"><b>暗色</b><span>观影与低光环境</span></span>'+(state.theme==='dark'?icon('check'):'')+'</button>'); return; }
    if (action === "server-info") { showSheet("服务器",'<div class="server-preview"><span class="list-icon success">'+icon('server')+'</span><span class="list-copy"><b>imagefind.local</b><span>1.4.0 · 直连模式 · HTTPS</span></span></div><button class="button outline wide" data-route="connect">切换服务器</button>'); return; }
    if (action === "player-more" || action === "collection-more" || action === "person-more" || action === "library-more") { showSheet("更多操作",'<button class="list-item" data-action="edit-metadata"><span class="list-icon">'+icon('settings')+'</span><span class="list-copy"><b>编辑资料</b><span>标题、系列、标签与人物</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="share-link"><span class="list-icon">'+icon('file')+'</span><span class="list-copy"><b>复制媒体信息</b><span>不包含访问凭据</span></span>'+icon('chevron')+'</button><button class="list-item" data-action="delete-video"><span class="list-icon danger">'+icon('trash')+'</span><span class="list-copy"><b style="color:var(--danger)">删除</b><span>需要再次确认</span></span>'+icon('chevron')+'</button>'); return; }
    if (["edit-metadata","rename-person","split-person","merge-people","merge-series","resource-limits","gpu-mode","model-config","upload-model","new-backup","restore-backup","add-marker"].indexOf(action)>=0) { genericFormSheet("编辑设置",[{label:"名称或选项",value:"演示配置"},{label:"说明",type:"textarea",value:"此操作使用与后端接口一致的 Mock 契约。"}],"确认"); return; }
    if (["delete-video","bulk-delete","empty-trash","revoke-token","logout"].indexOf(action)>=0) { showSheet("确认操作",'<div class="notice danger" style="margin:0 0 18px">'+icon('trash')+'<span>这是高风险操作。原型不会真实删除任何文件或会话。</span></div>', '<button class="button danger wide" data-action="confirm-danger">确认执行</button>'); return; }
    if (action === "confirm-sheet") { closeSheet(); showToast("设置已保存（演示）"); render(); return; }
    if (action === "confirm-danger") { closeSheet(); showToast("操作已完成（演示）"); return; }
    if (action === "confirm-pending") { const run = pendingConfirm; pendingConfirm = null; closeSheet(); if (typeof run === "function") run(); return; }
    if (action === "close-sheet") { closeSheet(); return; }
    if (action === "cleanup-cache") { showToast("已释放 28.6 GB 远程缓存"); return; }
    // ---- 传输中心与任务中心 ------------------------------------------------
    if (action === "upload-detail" || action === "transfer-more") { const task = findUpload(target.dataset.task); if (task) uploadDetailSheet(task); return; }
    if (action === "upload-task") { performUploadOp(target.dataset.task, target.dataset.op); return; }
    if (action === "download-detail" || action === "download-more") { const task = findDownload(target.dataset.task); if (task) downloadDetailSheet(task); return; }
    if (action === "download-task") { performDownloadOp(target.dataset.task, target.dataset.op); return; }
    if (action === "job-detail" || action === "job-more") { const job = findJob(target.dataset.task); if (job) jobDetailSheet(job); return; }
    if (action === "job-task") { performJobOp(target.dataset.task, target.dataset.op); return; }
    if (action === "toggle-lane-strip") { state.laneStripOpen = !state.laneStripOpen; render(); return; }
    if (action === "transfer-status") { state.transferStatus = target.dataset.status; state.transferPage = 1; render(); return; }
    if (action === "jobs-status") { state.jobsStatus = target.dataset.status; state.jobsPage = 1; render(); return; }
    if (action === "jobs-search") {
      const field = document.querySelector("[data-jobs-query]");
      state.jobsQuery = field ? field.value.trim() : "";
      state.jobsPage = 1;
      render();
      showToast(state.jobsQuery ? "已按“" + state.jobsQuery + "”筛选任务" : "已清除任务搜索");
      return;
    }
    if (action === "jobs-clear") { state.jobsStatus = OPEN_STATUS; state.jobsQuery = ""; state.jobsPage = 1; render(); return; }
    if (action === "transfer-page" || action === "download-page" || action === "jobs-page") {
      const page = Number(target.dataset.page || 1);
      if (action === "transfer-page") state.transferPage = page;
      if (action === "download-page") state.downloadPage = page;
      if (action === "jobs-page") state.jobsPage = page;
      render();
      const head = document.querySelector(".row-list");
      if (head) head.scrollIntoView({ block: "start", behavior: window.matchMedia("(prefers-reduced-motion: reduce)").matches ? "auto" : "smooth" });
      return;
    }
    if (action === "transfer-search") {
      const field = document.querySelector("[data-transfer-query]");
      state.transferQuery = field ? field.value.trim() : "";
      state.transferPage = 1;
      state.downloadPage = 1;
      render();
      showToast(state.transferQuery ? "已按“" + state.transferQuery + "”筛选" : "已清除搜索条件");
      return;
    }
    if (action === "transfer-clear") {
      state.transferQuery = "";
      state.transferLibrary = "all";
      state.transferStatus = OPEN_STATUS;
      state.transferPage = 1;
      state.downloadStatus = OPEN_STATUS;
      state.downloadPage = 1;
      render();
      showToast("已清除筛选条件");
      return;
    }
    if (action === "transfer-refresh") { render(); showToast("已刷新任务状态"); return; }
    if (action === "retry-all-failed" || action === "retry-failed") { retryAllFailed(); return; }
    if (action === "file-more") { showSheet("可用操作",'<button class="list-item" data-action="confirm-sheet"><span class="list-copy"><b>重试 / 继续</b><span>从可恢复位置继续处理</span></span></button><button class="list-item" data-action="confirm-danger"><span class="list-copy"><b style="color:var(--danger)">取消任务</b><span>不会删除已完成的数据</span></span></button>'); return; }
    if (action === "logout") { navigate("login"); return; }
    showToast("操作已记录（演示）");
  }

  app.addEventListener("click", function (event) {
    const route = event.target.closest("[data-route]");
    if (route) { closeSheet(); navigate(route.dataset.route); return; }
    const player = event.target.closest("[data-player]");
    if (player && !state.selectionMode) {
      state.currentVideo=player.dataset.player;
      const selectedVideo=D.videos.find(function(v){return v.id===state.currentVideo;}) || D.videos[0];
      state.currentTime=Number(player.dataset.time || selectedVideo.progress_ms || 0);
      state.route="player";
      state.playing=false;
      render();
      return;
    }
    const libTab = event.target.closest("[data-library-tab]");
    if (libTab) { state.selectedLibraryTab=libTab.dataset.libraryTab; state.route="library"; render(); return; }
    const libraryFilter = event.target.closest("[data-library-filter]");
    if (libraryFilter) { state.libraryFilter=libraryFilter.dataset.libraryFilter; state.selectedLibraryTab="videos"; state.route="library"; render(); return; }
    const collection = event.target.closest("[data-collection]");
    if (collection) { state.currentCollection=collection.dataset.collection; if(isTablet()) render(); else navigate("collection"); return; }
    const person = event.target.closest("[data-person]");
    if (person) { state.currentPerson=person.dataset.person; navigate("person"); return; }
    const seekTarget = event.target.closest("[data-seek-time]");
    if (seekTarget) { state.currentTime=Number(seekTarget.dataset.seekTime||0); render(); showToast("已跳转到 "+formatTime(state.currentTime)); return; }
    const playerTab = event.target.closest("[data-player-tab]");
    if (playerTab) { state.playerTab=playerTab.dataset.playerTab; render(); return; }
    const searchType = event.target.closest("[data-search-type]");
    if (searchType) { state.searchResultType=searchType.dataset.searchType; render(); return; }
    const filter = event.target.closest("[data-search-filter]");
    if (filter) { const key=filter.dataset.searchFilter, index=state.searchFilters.indexOf(key); if(index>=0)state.searchFilters.splice(index,1); else state.searchFilters.push(key); render(); return; }
    const selectVideo = event.target.closest("[data-select-video]");
    if (selectVideo && state.selectionMode) { const id=selectVideo.dataset.selectVideo, idx=state.selectedVideos.indexOf(id); if(idx>=0)state.selectedVideos.splice(idx,1); else state.selectedVideos.push(id); render(); return; }
    const transferTab = event.target.closest("[data-transfer-tab]");
    if (transferTab) { state.selectedTransferTab=transferTab.dataset.transferTab; state.transferPage=1; state.downloadPage=1; render(); return; }
    const transferStatus = event.target.closest("[data-transfer-status]");
    if (transferStatus) { state.transferStatus=transferStatus.dataset.transferStatus; state.transferPage=1; render(); return; }
    const downloadStatus = event.target.closest("[data-download-status]");
    if (downloadStatus) { state.downloadStatus=downloadStatus.dataset.downloadStatus; state.downloadPage=1; render(); return; }
    const jobLane = event.target.closest("[data-job-lane]");
    if (jobLane) { state.selectedJobLane=jobLane.dataset.jobLane; state.jobsPage=1; render(); return; }
    const jobsStatus = event.target.closest("[data-jobs-status]");
    if (jobsStatus) { state.jobsStatus=jobsStatus.dataset.jobsStatus; state.jobsPage=1; render(); return; }
    const setTheme = event.target.closest("[data-set-theme]");
    if (setTheme) { state.theme=setTheme.dataset.setTheme; controls.theme.value=state.theme; closeSheet(); render(); return; }
    const pref = event.target.closest("[data-pref]");
    if (pref) { if(pref.dataset.pref==='privacy')state.privacy=!state.privacy; else D.preferences.autoplay=!D.preferences.autoplay; render(); return; }
    const tab = event.target.closest('[role="tab"]');
    if (tab) {
      const tablist = tab.closest('[role="tablist"]');
      if (tablist) tablist.querySelectorAll('[role="tab"]').forEach(function(item){ item.classList.toggle('active', item===tab); item.setAttribute('aria-selected', String(item===tab)); item.tabIndex=item===tab?0:-1; });
      return;
    }
    const action = event.target.closest("[data-action]");
    if (action) handleAction(action.dataset.action,action);
  });

  app.addEventListener("keydown", function(event){
    // 行本身是 role=button 的 div（行内主操作按钮是它的兄弟节点，避免嵌套交互元素）。
    if((event.key==="Enter"||event.key===" ") && event.target.matches('[role="button"][data-action]')) {
      event.preventDefault();
      event.target.click();
      return;
    }
    if((event.key==="Enter"||event.key===" ") && event.target.matches('[data-player][role="button"]')) event.target.click();
    if(event.target.matches('[role="tab"]') && ["ArrowLeft","ArrowRight","Home","End"].indexOf(event.key)>=0) {
      const tabs=Array.from(event.target.closest('[role="tablist"]').querySelectorAll('[role="tab"]'));
      const current=tabs.indexOf(event.target);
      let next=current;
      if(event.key==="ArrowRight") next=(current+1)%tabs.length;
      if(event.key==="ArrowLeft") next=(current-1+tabs.length)%tabs.length;
      if(event.key==="Home") next=0;
      if(event.key==="End") next=tabs.length-1;
      event.preventDefault();
      tabs[next].focus();
      tabs[next].click();
    }
  });

  app.addEventListener("input", function(event){
    if (event.target.id === "timelineSlider") {
      state.currentTime = Number(event.target.value);
      event.target.style.setProperty("--progress", Math.min(100, state.currentTime / Number(event.target.max) * 100) + "%");
      const currentVideo=D.videos.find(function(v){return v.id===state.currentVideo;}) || D.videos[0];
      event.target.setAttribute("aria-valuetext", formatTime(state.currentTime) + " / " + currentVideo.duration);
      const label=document.getElementById("currentTimeLabel"); if(label)label.textContent=formatTime(state.currentTime);
      persist();
    }
    if (event.target.id === "serverUrl") {
      state.serverUrl=event.target.value;
      state.serverCheck="checking";
      const preview=document.querySelector('.server-preview .list-copy');
      if(preview)preview.innerHTML='<b>正在检查服务</b><span>验证地址与访问模式…</span>';
      clearTimeout(serverCheckTimer);
      serverCheckTimer=setTimeout(function(){
        let status="valid";
        try {
          const url=new URL(state.serverUrl);
          if(url.protocol!=="http:"&&url.protocol!=="https:") status="invalid";
          else if(state.serverUrl.includes("offline")) status="unreachable";
          else if(state.serverUrl.includes("gateway")) status="gateway";
          else if(state.serverUrl.includes("new")) status="uninitialized";
          else if(state.serverUrl.includes("login")) status="auth";
        } catch(error) { status="invalid"; }
        state.serverCheck=status;
        render();
      },450);
    }
  });

  app.addEventListener("change", function(event){
    const library = event.target.closest("[data-transfer-library]");
    if (library) { state.transferLibrary = library.value; state.transferPage = 1; state.downloadPage = 1; render(); }
  });

  // 下拉刷新（触摸手势；桌面与键盘用户走工具条里的刷新按钮）。
  let pullStart = null;
  app.addEventListener("touchstart", function(event){
    const screen = event.target.closest(".screen");
    if (!screen || screen.scrollTop > 0 || event.touches.length !== 1) { pullStart = null; return; }
    pullStart = { y: event.touches[0].clientY, screen: screen };
  }, { passive: true });
  app.addEventListener("touchmove", function(event){
    if (!pullStart) return;
    const indicator = pullStart.screen.querySelector(".pull-indicator");
    if (!indicator) return;
    const distance = Math.max(0, Math.min(96, event.touches[0].clientY - pullStart.y));
    indicator.style.setProperty("--pull", distance + "px");
    indicator.classList.toggle("ready", distance > 56);
  }, { passive: true });
  app.addEventListener("touchend", function(){
    if (!pullStart) return;
    const indicator = pullStart.screen.querySelector(".pull-indicator");
    const ready = indicator ? indicator.classList.contains("ready") : false;
    if (indicator) { indicator.style.removeProperty("--pull"); indicator.classList.remove("ready"); }
    pullStart = null;
    if (ready) { render(); showToast("已刷新最新任务状态"); }
  });

  sheetLayer.addEventListener("click", function(event){
    const route=event.target.closest('[data-route]'); if(route){closeSheet();navigate(route.dataset.route);return;}
    const people=event.target.closest('[data-filter-people]'); if(people){state.filterPeople=!state.filterPeople;people.classList.toggle('on',state.filterPeople);people.setAttribute('aria-checked',String(state.filterPeople));persist();return;}
    const action=event.target.closest('[data-action]'); if(action)handleAction(action.dataset.action,action);
    const theme=event.target.closest('[data-set-theme]'); if(theme){state.theme=theme.dataset.setTheme;closeSheet();render();}
  });

  document.addEventListener("keydown", function(event){
    if(event.key==="Escape" && sheetLayer.classList.contains("open")) { event.preventDefault(); closeSheet(); }
    if(event.key==="Tab" && sheetLayer.classList.contains("open")) {
      const focusable=Array.from(sheetLayer.querySelectorAll('button:not(:disabled),input:not(:disabled),select:not(:disabled),textarea:not(:disabled),[tabindex]:not([tabindex="-1"])'));
      if(!focusable.length)return;
      const first=focusable[0], last=focusable[focusable.length-1];
      if(event.shiftKey&&document.activeElement===first){event.preventDefault();last.focus();}
      else if(!event.shiftKey&&document.activeElement===last){event.preventDefault();first.focus();}
    }
  });

  controls.device.addEventListener("change", function(){ state.device=this.value; state.platform=deviceSpecs[state.device].platform; render(); });
  controls.platform.addEventListener("change", function(){ state.platform=this.value; render(); });
  controls.theme.addEventListener("change", function(){ state.theme=this.value; render(); });
  controls.scenario.addEventListener("change", function(){ state.scenario=this.value; state.privacy=this.value==='privacy'; render(); });
  document.getElementById("resetButton").addEventListener("click", function(){ sessionStorage.removeItem("if-prototype-state"); location.search=""; });

  render();
}());
