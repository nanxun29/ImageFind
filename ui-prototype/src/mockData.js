export const videos = [
  { id: "v1", title: "海风抵达之前", duration: "18:42", year: "2026", quality: "4K", scene: "coast", tags: ["旅行", "海边"], progress: 0, collection: "沿海公路日记", description: "从清晨的港口出发，沿着海岸线记录风、光线和路上的片刻。" },
  { id: "v2", title: "城市醒来时", duration: "12:16", year: "2026", quality: "4K", scene: "city", tags: ["城市", "延时"], progress: 0.32, collection: "城市切片", description: "清晨六点到九点的街道声音与城市光影。" },
  { id: "v3", title: "山谷里的夏天", duration: "26:08", year: "2025", quality: "1080P", scene: "valley", tags: ["自然", "露营"], progress: 0, collection: "周末出走", description: "雨后的山谷、营地和一场迟到的日落。" },
  { id: "v4", title: "咖啡店的下午三点", duration: "09:48", year: "2026", quality: "4K", scene: "cafe", tags: ["生活", "人物"], progress: 0.68, collection: "生活记录", description: "窗边的谈话、咖啡机和午后斜着落下来的光。" },
  { id: "v5", title: "穿过北方的雪", duration: "31:25", year: "2025", quality: "4K HDR", scene: "snow", tags: ["旅行", "雪景"], progress: 0, collection: "冬季路线", description: "一段穿过北方森林与雪原的自驾记录。" },
  { id: "v6", title: "岛屿慢慢靠近", duration: "15:36", year: "2026", quality: "4K", scene: "island", tags: ["航拍", "海岛"], progress: 0, collection: "沿海公路日记", description: "从渡轮甲板到岛屿上空，记录靠岸的完整过程。" },
  { id: "v7", title: "厨房里的第一场雨", duration: "08:57", year: "2026", quality: "1080P", scene: "kitchen", tags: ["生活", "雨天"], progress: 0, collection: "生活记录", description: "雨滴、蒸汽和一顿慢慢完成的晚餐。" },
  { id: "v8", title: "夜行列车 0719", duration: "22:03", year: "2025", quality: "4K", scene: "train", tags: ["铁路", "夜景"], progress: 0.11, collection: "在路上", description: "从站台到清晨，夜行列车上的光和声音。" },
  { id: "v9", title: "给六月留一段蓝色", duration: "13:20", year: "2026", quality: "4K", scene: "blue", tags: ["随拍", "夏天"], progress: 0, collection: "城市切片", description: "六月的天空、玻璃幕墙和一些没有计划的镜头。" },
  { id: "v10", title: "旧相机与新街区", duration: "17:54", year: "2025", quality: "1080P", scene: "film", tags: ["街拍", "胶片"], progress: 0, collection: "城市切片", description: "带着旧相机重新走过正在改变的街区。" },
  { id: "v11", title: "森林边缘的声音", duration: "29:11", year: "2026", quality: "4K", scene: "forest", tags: ["自然", "环境音"], progress: 0, collection: "周末出走", description: "风吹过林缘、溪水和远处鸟鸣组成的声音记录。" },
  { id: "v12", title: "灯熄灭以后", duration: "11:06", year: "2025", quality: "4K", scene: "night", tags: ["城市", "夜景"], progress: 0, collection: "城市切片", description: "商店打烊之后，街道留下来的微光。" }
];

export const searchResults = [
  { id: "s1", videoId: "v1", at: "08:24", range: "08:21–08:31", type: "画面语义", score: "96%", text: "海边公路、橙色日落与移动中的车辆", scene: "coast" },
  { id: "s2", videoId: "v6", at: "04:16", range: "04:10–04:24", type: "OCR 文字", score: "91%", text: "画面识别到：下一站 · 蓝湾码头", scene: "island" },
  { id: "s4", videoId: "v9", at: "02:52", range: "02:49–03:02", type: "人物识别", score: "86%", text: "检测到人物：南熏", scene: "blue" }
];

export const collections = [
  { id: "c1", name: "沿海公路日记", count: 8, duration: "2 小时 48 分", scene: "coast", description: "沿海路线、岛屿与港口的连续记录。", chapters: ["出发前", "沿海公路", "岛屿与码头"] },
  { id: "c2", name: "城市切片", count: 12, duration: "3 小时 06 分", scene: "city", description: "不同时间、天气与街区里的城市片段。", chapters: ["清晨", "午后", "夜间"] },
  { id: "c3", name: "周末出走", count: 6, duration: "1 小时 55 分", scene: "valley", description: "短途露营、山谷与森林中的环境记录。", chapters: ["抵达", "营地", "返程"] },
  { id: "c4", name: "生活记录", count: 15, duration: "2 小时 31 分", scene: "cafe", description: "不用整理得很正式，也值得留下来的日常。", chapters: ["家", "朋友", "下雨天"] }
];

// ---------------------------------------------------------------------------
// 传输与任务中心 · 数据矩阵
//
// 字段刻意对齐后端真实载荷，原型里出现的每个状态都必须能在
// backend/imagefind/uploads.py:26-38 的 UPLOAD_PHASE_LABELS 或
// :147-172 的四阶段里找到出处，不允许新造近义词。
//
// group   : active | waiting | failed | history   —— 状态分段筛选走这个字段
// phase   : 后端 stage 值（receiving/queued/local_processing/external_copying/cataloging/…）
// progressKind:
//   bytes         真实字节百分比（receiving / 设备端上传）
//   stage         后端给出阶段百分比（本地处理、云盘复制）
//   indeterminate 无法给出百分比（排队、OpenList 后台复制进度不可见）
//   none          完成或取消，不画进度
// needsBackend: 该行用于演示「需要后端支持」的能力，界面上以标注呈现
// ---------------------------------------------------------------------------

const STAGES = [
  { key: "receiving", label: "上传至 ImageFind" },
  { key: "local_processing", label: "本地校验与处理" },
  { key: "remote", label: "云盘复制与校验" },
  { key: "cataloging", label: "加入媒体库并排队 AI" }
];

// 把 stages 的 state 覆盖在四阶段骨架上，未给出的保持 pending。
function stages(states) {
  return STAGES.map((stage, index) => ({
    ...stage,
    state: states[index]?.state || "pending",
    progress: states[index]?.progress ?? 0
  }));
}

export const uploadTasks = [
  {
    id: "u1", title: "岛屿航拍素材-02", filename: "岛屿航拍素材-02.mp4", size: "3.8 GB",
    group: "active", phase: "external_copying", phaseLabel: "上传中",
    progress: 0.63, progressKind: "stage",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "active", progress: 0.63 }, {}]),
    badges: [], autoRetry: 0, target: "家庭 WebDAV", path: "cloud/沿海公路日记",
    time: "3 分钟前创建", transferred: "2.4 GB / 3.8 GB", speed: "38.6 MB/s",
    detail: "上传可在后台继续，关闭弹窗不会中断。", collection: "沿海公路日记",
    primary: "取消", needsBackend: []
  },
  {
    id: "u2", title: "城市延时-清晨", filename: "城市延时-清晨.mp4", size: "1.2 GB",
    group: "active", phase: "receiving", phaseLabel: "上传中",
    progress: 0.41, progressKind: "bytes",
    stages: stages([{ state: "active", progress: 0.41 }, {}, {}, {}]),
    badges: [], autoRetry: 0, target: "本地媒体库", path: "incoming/城市切片",
    time: "8 分钟前创建", transferred: "492 MB / 1.2 GB", speed: "12.1 MB/s",
    detail: "分块校验中，中断后可从小块继续。", collection: "城市切片",
    primary: "取消", needsBackend: []
  },
  {
    id: "u3", title: "旧相机测试片段", filename: "旧相机测试片段.mov", size: "684 MB",
    group: "failed", phase: "external_copying", phaseLabel: "上传失败",
    progress: 0.46, progressKind: "stage",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "failed", progress: 0.46 }, {}]),
    badges: ["resume"], autoRetry: 3, target: "家庭 WebDAV", path: "cloud/城市切片",
    time: "25 分钟前失败", transferred: "312 MB / 684 MB",
    error: "云盘连接中断，已保留恢复副本",
    consequence: "可从 312 MB 继续，不会重新上传已传分块。",
    collection: "城市切片", primary: "续传", needsBackend: []
  },
  {
    id: "u4", title: "北方雪原-完整片", filename: "北方雪原-完整片.mp4", size: "5.1 GB",
    group: "ended", phase: "completed", phaseLabel: "上传完成",
    progress: 1, progressKind: "none", stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }]),
    badges: ["dedup"], autoRetry: 0, target: "本地媒体库", path: "library/冬季路线",
    time: "昨天 23:16", videoId: "v5", collection: "冬季路线",
    detail: "已加入媒体库，AI 识别已排队", needsBackend: []
  },
  {
    id: "u5", title: "厨房里的第一场雨", filename: "厨房里的第一场雨.mp4", size: "826 MB",
    group: "ended", phase: "completed", phaseLabel: "上传完成",
    progress: 1, progressKind: "none", stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }]),
    badges: [], autoRetry: 0, target: "本地媒体库", path: "library/生活记录",
    time: "今天 00:48", videoId: "v7", collection: "生活记录",
    detail: "已加入媒体库，AI 识别已排队", needsBackend: []
  },
  {
    id: "u6", title: "凌晨四点的电台", filename: "凌晨四点的电台.mp4", size: "2.2 GB",
    group: "waiting", phase: "queued", phaseLabel: "待上传",
    progress: 0, progressKind: "indeterminate",
    stages: stages([{ state: "completed", progress: 1 }, {}, {}, {}]),
    badges: [], autoRetry: 0, target: "AList 加密库", path: "vault/在路上",
    time: "12 分钟前创建", queuePosition: "排队第 2 位",
    detail: "上传已完成，正在等待转存通道。", collection: "在路上", primary: "取消", needsBackend: []
  },
  {
    id: "u7", title: "森林边缘的声音", filename: "森林边缘的声音.mp4", size: "4.4 GB",
    group: "waiting", phase: "cataloging", phaseLabel: "上传中",
    progress: 0.82, progressKind: "stage",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "active", progress: 0.82 }]),
    badges: [], autoRetry: 0, target: "本地媒体库", path: "library/周末出走",
    time: "14 分钟前创建", detail: "入库完成后会自动排队 AI 识别。", collection: "周末出走",
    primary: "取消", needsBackend: []
  },
  {
    id: "u8", title: "灯熄灭以后", filename: "灯熄灭以后.mp4", size: "1.6 GB",
    group: "failed", phase: "failed", phaseLabel: "上传失败",
    progress: 0, progressKind: "none", stages: stages([{ state: "failed", progress: 0 }, {}, {}, {}]),
    badges: ["reupload"], autoRetry: 0, target: "家庭 WebDAV", path: "cloud/城市切片",
    time: "1 小时前失败",
    error: "暂存副本已过期，源文件已从设备移除",
    consequence: "需要重新选择文件后从 0 开始上传。",
    collection: "城市切片", primary: "重传", needsBackend: []
  },
  {
    id: "u9", title: "给六月留一段蓝色", filename: "给六月留一段蓝色.mp4", size: "980 MB",
    group: "failed", phase: "cataloging", phaseLabel: "上传失败",
    progress: 1, progressKind: "none",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "failed", progress: 1 }]),
    badges: ["recovery"], autoRetry: 0, target: "本地媒体库", path: "library/城市切片",
    time: "2 小时前失败", error: "数据库事务冲突，入库未完成",
    consequence: "文件已在媒体库目录，只需重新入库，不会重复占用空间。",
    collection: "城市切片", primary: "重试", needsBackend: []
  },
  {
    id: "u10", title: "夜行列车 0719", filename: "夜行列车 0719.mp4", size: "6.3 GB",
    group: "ended", phase: "cancelled", phaseLabel: "已取消",
    progress: 0, progressKind: "none", stages: stages([{ state: "cancelled", progress: 0 }, {}, {}, {}]),
    badges: ["cancelled", "recovery"], autoRetry: 0, target: "家庭 WebDAV", path: "cloud/在路上",
    time: "今天 01:20 取消", detail: "已停止，恢复副本保留 30 天。", collection: "在路上",
    primary: "继续上传", needsBackend: []
  },
  {
    id: "u11", title: "岛屿慢慢靠近", filename: "岛屿慢慢靠近.mp4", size: "2.9 GB",
    group: "active", phase: "external_copying", phaseLabel: "上传中",
    progress: 0, progressKind: "indeterminate",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "active", progress: 0 }, {}]),
    badges: [], autoRetry: 0, target: "OpenList 原生云盘", path: "openlist/沿海公路日记",
    time: "6 分钟前创建", detail: "云盘侧正在后台复制，进度由云盘返回。",
    collection: "沿海公路日记", primary: "取消", needsBackend: ["external_progress"]
  },
  {
    id: "u12", title: "咖啡店的下午三点", filename: "咖啡店的下午三点.mp4", size: "1.1 GB",
    group: "ended", phase: "completed", phaseLabel: "上传完成",
    progress: 1, progressKind: "none", stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }]),
    badges: [], autoRetry: 0, target: "本地媒体库", path: "library/生活记录",
    time: "昨天 21:02", videoId: "v4", collection: "生活记录",
    detail: "已加入媒体库，AI 识别已排队", needsBackend: []
  }
];

// 补齐到 23 条：分页与「另有 N 条不在本页」需要真实的数据量。
// 关键约束：界面上所有计数都必须来自这份数据本身，
// 不能再另写一份汇总对象 —— 否则会出现「顶部分段写 2、下面分组写 3」这种自相矛盾。
function endedTask(id, title, size, collection, videoId, time, dedup) {
  return {
    id, title, filename: `${title}.mp4`, size,
    group: "ended", phase: "completed", phaseLabel: "上传完成",
    progress: 1, progressKind: "none",
    stages: stages([{ state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }, { state: "completed", progress: 1 }]),
    badges: dedup ? ["dedup"] : [], autoRetry: 0,
    target: "本地媒体库", path: `library/${collection}`,
    time, videoId, collection, detail: "已加入媒体库，AI 识别已排队", needsBackend: []
  };
}

uploadTasks.push(
  endedTask("u13", "穿过北方的雪", "5.1 GB", "冬季路线", "v5", "昨天 22:40", true),
  endedTask("u14", "山谷里的夏天", "4.2 GB", "周末出走", "v3", "昨天 21:18", false),
  endedTask("u15", "海岸线延时 04", "1.8 GB", "沿海公路日记", "v1", "昨天 20:02", true),
  endedTask("u16", "旧相机与新街区", "2.4 GB", "城市切片", "v10", "昨天 18:35", false),
  endedTask("u17", "雨后的车站", "1.3 GB", "在路上", "v2", "昨天 17:20", false),
  endedTask("u18", "屋顶上的风", "960 MB", "城市切片", "v9", "昨天 16:04", true),
  endedTask("u19", "凌晨的便利店", "1.1 GB", "城市切片", "v4", "昨天 14:48", false),
  endedTask("u20", "蓝色时刻", "3.6 GB", "沿海公路日记", "v6", "昨天 12:30", false),
  endedTask("u21", "半山腰的云", "2.7 GB", "周末出走", "v7", "昨天 10:12", true),
  endedTask("u22", "港口最后一班船", "1.9 GB", "沿海公路日记", "v8", "昨天 08:56", false),
  endedTask("u23", "雪后的街道", "2.1 GB", "冬季路线", "v11", "昨天 07:30", false),
  endedTask("u24", "十六毫米的夏天", "3.3 GB", "生活记录", "v12", "前天 23:12", false)
);

// 只保留真正属于"界面元数据"的字段；计数一律从 uploadTasks 派生
export const uploadSummary = { pageSize: 10, updatedSecondsAgo: 2 };

export const downloadTasks = [
  {
    id: "d1", kind: "torrent", kindLabel: "种子", name: "field-recording-07", size: "12.8 GB",
    status: "downloading", statusLabel: "下载中", progress: 0.58, speed: "18 MB/s", eta: "约 9 分钟",
    files: 24, target: "家庭媒体", path: "archive/环境音", time: "今天 00:31", error: ""
  },
  {
    id: "d2", kind: "magnet", kindLabel: "磁力", name: "summer-screening.mp4", size: "2.6 GB",
    status: "queued", statusLabel: "等待通道", progress: 0, speed: "", eta: "",
    files: 1, target: "WebDAV 归档", path: "archive/放映", time: "今天 00:12", error: ""
  },
  {
    id: "d3", kind: "url", kindLabel: "HTTP", name: "winter-road.mp4", size: "6.7 GB",
    status: "failed", statusLabel: "失败", progress: 0.18, speed: "", eta: "",
    files: 1, target: "家庭媒体", path: "archive/冬季", time: "昨天 22:40",
    error: "远端返回 503，已保留已下载分片", consequence: "可以重试，已下载部分不会丢失。"
  },
  {
    id: "d4", kind: "url", kindLabel: "HTTP", name: "coastline-b-roll.mov", size: "3.4 GB",
    status: "completed", statusLabel: "已完成", progress: 1, speed: "", eta: "",
    files: 1, target: "家庭媒体", path: "archive/沿海", time: "昨天 19:08", error: ""
  }
];

// ---------------------------------------------------------------------------
// 任务中心：四条通道 × 全状态
// inference_diagnostics 后端已经返回，这里如实展示设备与回退原因。
// ---------------------------------------------------------------------------
export const laneSummary = [
  { lane: "ai", label: "AI 识别", running: 1, queued: 2, limit: 1, note: "" },
  { lane: "transfer", label: "上传转存", running: 0, queued: 1, limit: 1, note: "磁盘 I/O 持续繁忙，后台任务已让出资源" },
  { lane: "download", label: "后台下载", running: 1, queued: 0, limit: 1, note: "" },
  { lane: "scan", label: "来源扫描", running: 0, queued: 0, limit: 1, note: "" }
];

export const jobTasks = [
  {
    id: "j1", kind: "index_video", lane: "ai", title: "解析视频资料", status: "running", statusLabel: "进行中",
    progress: 0.42, progressKind: "bytes", message: "已解析 12 个关键帧，正在做画面语义分析",
    time: "2 分钟前开始", attempts: 1, device: "Intel GPU", video: "海风抵达之前",
    needsBackend: []
  },
  {
    id: "j2", kind: "index_video", lane: "ai", title: "解析视频资料", status: "queued", statusLabel: "等待",
    progress: 0, progressKind: "indeterminate", message: "等待 AI 识别通道空闲",
    time: "3 分钟前排队", attempts: 1, device: "", video: "城市醒来时",
    needsBackend: []
  },
  {
    id: "j3", kind: "suggest_tags", lane: "ai", title: "生成标签建议", status: "failed", statusLabel: "失败",
    progress: 0.31, progressKind: "bytes", error: "可用内存不足，模型无法加载",
    consequence: "释放资源后会自动重试，不会重复解析视频。",
    time: "18 分钟前失败", attempts: 3, device: "CPU 回退", video: "山谷里的夏天",
    needsBackend: []
  },
  {
    id: "j4", kind: "index_video", lane: "ai", title: "解析视频资料", status: "completed", statusLabel: "已完成",
    progress: 1, progressKind: "none", message: "已完成画面语义、OCR 与人物分析",
    time: "今天 00:52", attempts: 1, device: "Intel GPU", video: "咖啡店的下午三点",
    needsBackend: []
  },
  {
    id: "j5", kind: "transfer_upload", lane: "transfer", title: "传输上传文件", status: "queued", statusLabel: "资源等待",
    progress: 0, progressKind: "indeterminate",
    error: "磁盘 I/O 持续繁忙，后台任务已让出资源",
    consequence: "资源恢复后会自动继续，不会标记失败。",
    time: "9 分钟前让行", attempts: 1, device: "", video: "岛屿航拍素材-02",
    needsBackend: []
  },
  {
    id: "j6", kind: "refresh_path", lane: "transfer", title: "刷新上传文件", status: "running", statusLabel: "进行中",
    progress: 0.7, progressKind: "bytes", message: "正在核验远端对象 7/10",
    time: "1 分钟前开始", attempts: 1, device: "", video: "北方雪原-完整片",
    needsBackend: []
  },
  {
    id: "j7", kind: "aria2_download", lane: "download", title: "后台下载", status: "running", statusLabel: "进行中",
    progress: 0.58, progressKind: "bytes", message: "field-recording-07 · 18 MB/s",
    time: "今天 00:31 开始", attempts: 1, device: "", video: "",
    needsBackend: []
  },
  {
    id: "j8", kind: "aria2_download", lane: "download", title: "后台下载", status: "failed", statusLabel: "失败",
    progress: 0.18, progressKind: "bytes", error: "远端返回 503 Service Unavailable",
    consequence: "已下载分片保留，重试会从断点继续。",
    time: "昨天 22:40 失败", attempts: 2, device: "", video: "",
    needsBackend: []
  },
  {
    id: "j9", kind: "scan_source", lane: "scan", title: "扫描媒体库", status: "completed", statusLabel: "已完成",
    progress: 1, progressKind: "none", message: "扫描完成，新增 3 部影片",
    time: "今天 00:05", attempts: 1, device: "", video: "",
    needsBackend: []
  },
  {
    id: "j10", kind: "scan_source", lane: "scan", title: "扫描媒体库", status: "cancelled", statusLabel: "已取消",
    progress: 0.24, progressKind: "none", message: "已按用户请求停止",
    time: "昨天 20:16", attempts: 1, device: "", video: "",
    needsBackend: []
  }
];

// 任务中心的计数同样从 jobTasks 派生，避免与列表行数不一致
export const jobSummary = { pageSize: 10 };

export const people = [
  { id: "p1", name: "南熏", count: 18, scene: "portrait1", role: "已命名" },
  { id: "p2", name: "小林", count: 9, scene: "portrait2", role: "已命名" },
  { id: "p3", name: "未命名人物 03", count: 6, scene: "portrait3", role: "待确认" },
  { id: "p4", name: "未命名人物 04", count: 4, scene: "portrait4", role: "待确认" }
];

export const tagGroups = [
  { name: "内容类型", selection: "单选", tags: [["旅行", 16], ["生活", 12], ["素材", 9], ["纪录", 7]] },
  { name: "场景", selection: "多选", tags: [["海边", 8], ["城市", 14], ["自然", 11], ["室内", 6], ["夜景", 5]] },
  { name: "画质", selection: "单选", tags: [["4K", 22], ["1080P", 19], ["HDR", 6]] }
];
