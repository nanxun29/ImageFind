/*
 * 页面设计文案（design chrome）
 *
 * 这里的每一条都**逐字取自**已确认的设计原型 `prototype/web-redesign/app.js`，
 * 是「设计」而不是「数据」：标题、副标题、区块名、按钮文案、分组标签、占位符。
 *
 * 业务数据（影片名、合集名、数量、时间、来源名、存储字节）一律**不放在这里**，
 * 由页面从真实接口取。原型里的演示数组（media/collections/jobs）绝不进入生产代码。
 *
 * 原型中属于演示脚手架、不迁移的内容：
 *   - 顶栏「交互设计预览」标签、`demoController` 面板
 *   - 侧栏存储条里的「演示存储 · 1.68 TB / 4 TB」（改为真实 /storage/usage）
 *   - 页脚「独立 UI 原型 · 所有媒体与状态均为演示」（改为仅保留品牌语）
 *   - 登录页「进入演示空间」「演示登录：demo / imagefind」
 *
 * 来源标注：app.js L84(pageHead) L89(shell) L104(home) L105(library) L106(search)
 *           L108/L109(collections) L111(tasks/uploads) L112(tags) L113(people)
 *           L114(profile) L118(settings) L119(login)
 */

/** 侧栏分组与导航项。原型 navItems 前三组：前 4 项无标签、我的内容、管理。 */
export const NAV_GROUPS = {
  ungrouped: ["首页", "搜索", "资料库", "合集"],
  mine: { label: "我的内容", items: ["分类标签", "人物"] },
  manage: { label: "管理", items: ["上传中心", "任务中心", "设置"] },
} as const;

export const BRAND = {
  name: "ImageFind",
  subtitle: "私人媒体空间",
} as const;

export const TOPBAR = {
  searchPlaceholder: "搜索视频、画面，或某一个瞬间…",
  searchShortcut: "Ctrl K",
  searchLabel: "搜索媒体",
} as const;

export const SIDEBAR = {
  /** 账户卡小字（真实昵称在上方，由数据提供）。 */
  accountHint: "个人媒体库",
  storageLabel: (used: string, total: string) => `${used} / ${total}`,
  storageNotice: "媒体仅在本地保存",
} as const;

export const FOOTER = {
  brand: "你的影像，安心珍藏。",
} as const;

/** 每页的 pageHead：标题 + 副标题。 */
export const PAGE_HEAD = {
  home: { title: "每一帧，都值得珍藏。", subtitle: "欢迎回来，接着看你的世界。" },
  library: { title: "资料库", subtitle: "所有喜欢的影像，都在这里。" },
  search: { title: "找到你记得的那一刻", subtitle: "描述一个画面、一句字幕，或上传一张图片。" },
  collections: { title: "我的合集", subtitle: "为一段旅程，一个主题，留一个专属空间。" },
  collection: { title: "合集详情", subtitle: "" },
  tags: { title: "分类与标签", subtitle: "用熟悉的方式，整理你的影像。" },
  people: { title: "影像中的人", subtitle: "把熟悉的面孔，和相关的记忆连在一起。" },
  // 原型 taskPage(true)：pageHead('上传中心','每一次传输，都有清晰的去向。')
  // 注意：「上传与后台下载集中管理。」是原型任务中心里那条指路链接的文案
  // （`<a href="#/uploads">上传与后台下载的进度在上传中心</a>` 一带），不是本页副标题。
  uploads: { title: "上传中心", subtitle: "每一次传输，都有清晰的去向。" },
  tasks: { title: "任务中心", subtitle: "让整理在后台发生，把时间留给观看。" },
  settings: { title: "设置", subtitle: "把复杂的事安顿好，安心享受影像。" },
  profile: { subtitle: "一个人，一座属于自己的影像馆。" },
  login: { title: "欢迎回家", subtitle: "登录，继续探索你的影像世界。" },
} as const;

/** 页头操作按钮文案。 */
export const PAGE_ACTIONS = {
  mediaSources: "媒体来源",
  addVideo: "添加视频",
  newCollection: "新建合集",
  newTag: "新建标签",
  retryFailed: "重试失败任务",
  newDownload: "新建下载",
  uploadVideo: "上传视频",
  editProfile: "编辑资料",
  manageSources: "管理来源",
  browseLibrary: "浏览资料库",
} as const;

/** 区块标题（h2）与其右侧链接。 */
export const SECTIONS = {
  continueWatching: { title: "继续观看", sub: "从上次停下的地方开始", link: "观看记录" },
  recent: { title: "最近添加", sub: "为记忆留一个位置" },
  myCollections: { title: "我的合集", sub: "让喜欢的片刻，相聚在一起" },
  recentlyAdded: { title: "最近收录" },
  categoryBrowse: { title: "分类浏览" },
  myTags: { title: "我的标签" },
  pendingSuggestions: { title: "待确认的 AI 建议" },
  peopleNotice: { title: "人物识别说明" },
  videoChapters: { title: "视频章节" },
} as const;

/** 工具条：分段、排序、视图、批量。 */
export const TOOLBAR = {
  libraryCategories: ["全部", "自然", "旅行", "城市"],
  sortLatest: "最近添加",
  sortName: "名称排序",
  sortDuration: "时长最长",
  viewGrid: "网格",
  viewList: "单列",
  batchSelect: "批量选择",
  batchDone: "完成",
  selectedCount: (n: number) => `已选择 ${n} 部视频`,
  selectAll: "全选",
  batchSave: "加入收藏",
  searchTypes: ["全部", "画面", "字幕", "人物"],
  searchHintLabel: "试着搜",
  searchPlaceholder: "例如：有雪山和湖泊的画面",
  searchInputLabel: "描述你想找的画面",
  searchSubmit: "搜索",
  imageSearchLabel: "以图搜视频",
} as const;

/** 任务与上传中心的表头（列名属于设计，不属于数据）。 */
export const TASK_TABLE = {
  uploadHeaders: ["文件名称", "状态 / 进度", "来源 / 目标", "创建时间", "操作"],
  jobHeaders: ["任务名称", "状态 / 进度", "来源 / 目标", "创建时间", "操作"],
  uploadTypes: ["全部", "上传", "下载"],
  jobTypes: ["全部", "AI 识别", "来源扫描"],
  statusFilters: ["活动", "全部", "进行中", "等待中", "失败", "已完成"],
} as const;

/** 个人中心分段。 */
export const PROFILE_TABS = ["收藏", "喜欢", "观看记录"] as const;

/**
 * 设置分类。
 *
 * 原型是「外观 / AI 识别 / 网络」三类（app.js L118，由 state.settingsTab 切换）。
 * 正式版必须承载原型没有的真实能力，因此在这三类之外增加两个分区 —— 这是**有意的偏离**，
 * 已在 docs/redesign/verification.md 记录：
 *   - 「存储」：磁盘占用与媒体来源容量（原型没有容量概念）
 *   - 「备份与安全」：备份恢复、REST API Token、WebDAV 后台上传
 *   - 「资源」：后台任务并发、GPU 模式与 IO 让行（原型没有后台资源面板）
 * 原型的「播放与隐私」并入「外观」——同为个人偏好。
 */
export const SETTINGS_SECTIONS = [
  { key: "appearance", label: "外观" },
  { key: "ai", label: "AI 识别" },
  { key: "network", label: "网络" },
  { key: "storage", label: "存储" },
  { key: "backup", label: "备份与安全" },
  { key: "resources", label: "资源" },
] as const;

export const SETTINGS_ROWS = {
  appearance: { heading: "让空间，合你心意", hint: "选择适合此刻的观看氛围。" },
  ai: { heading: "AI 识别", hint: "识别视频中的画面、文字与人物。" },
  network: { heading: "网络与来源", hint: "连接你的媒体来源。" },
  themeOptions: [
    ["light", "浅色"],
    ["dark", "深色"],
    ["system", "跟随系统"],
  ] as const,
  comfortable: { title: "舒适浏览", desc: "默认保留充分留白，便于浏览封面和阅读文字。" },
  reduceMotion: { title: "减少动态效果", desc: "关闭页面进入和封面缩放效果。" },
  scene: { title: "画面语义识别", desc: "为视频片段生成可搜索的场景信息。" },
  ocr: { title: "字幕与画面文字", desc: "识别字幕及画面中的文字内容。" },
  face: { title: "人物识别", desc: "将相似面孔整理到人物页面，由你确认。" },
} as const;

/** 登录与网关。 */
export const AUTH = {
  loginHeroTitle: "世界很大。喜欢的片刻，留在这里。",
  loginHeroCaption: "ImageFind · 属于你的私人媒体空间",
  usernamePlaceholder: "请输入用户名",
  passwordPlaceholder: "请输入密码",
  usernameLabel: "用户名",
  passwordLabel: "密码",
  passwordToggle: "显示或隐藏密码",
  submit: "登录媒体库",
  backHome: "返回首页",
  gatewayTitle: "需要飞牛管理员身份",
} as const;

/**
 * 人物页的说明文案。
 *
 * 原型（app.js L113）写的是「人物信息仅为演示，图形头像不代表真实人脸识别结果。」
 * —— 那是演示免责声明，正式版没有人脸识别、头像来自本地聚类，因此改为陈述真实行为：
 * 命名、合并、拆分都在本地完成，不上传人脸。区块标题沿用原型的「人物识别说明」。
 */
export const PEOPLE_NOTE = "人物信息由本地聚类生成；命名、合并与拆分都在本机完成，不会上传人脸。";

/**
 * 空状态文案。
 *
 * 原型（app.js L120/L121）的空状态是演示脚手架的一部分，措辞针对演示数据
 * （「添加第一部视频，让这个空间成为你的影像收藏。」）。正式版的空状态必须
 * 指向真实可用的下一步操作，因此这里只保留与正式版语义一致的一条；
 * 其余空状态沿用各页原本更具体的文案，不强行套用原型。
 */
export const EMPTY = {
  libraryEmpty: { title: "媒体库还是空的", desc: "添加本地目录或网盘媒体库，然后上传或扫描视频。", action: "添加资料库" },
} as const;
