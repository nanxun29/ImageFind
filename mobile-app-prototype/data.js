(function () {
  "use strict";

  const arts = [
    { bg: "linear-gradient(145deg,#223453,#090d18)", a: "#e5b875", b: "#4e6b91", c: "#142642", x: "72%", y: "25%" },
    { bg: "linear-gradient(150deg,#59352f,#160e10)", a: "#f1cf99", b: "#a64e3d", c: "#47201f", x: "62%", y: "29%" },
    { bg: "linear-gradient(140deg,#2d615a,#071817)", a: "#d0d99a", b: "#4e9b81", c: "#17443d", x: "30%", y: "21%" },
    { bg: "linear-gradient(150deg,#4c3f6d,#130e20)", a: "#f3b9d2", b: "#7e65a9", c: "#312450", x: "66%", y: "32%" },
    { bg: "linear-gradient(135deg,#805f2f,#1c1408)", a: "#f4e2a7", b: "#c08e42", c: "#604315", x: "74%", y: "22%" },
    { bg: "linear-gradient(150deg,#325b76,#09151d)", a: "#b9e1e5", b: "#4d8ead", c: "#1b445a", x: "35%", y: "28%" },
    { bg: "linear-gradient(145deg,#653347,#160a10)", a: "#f5bdc8", b: "#ae526b", c: "#4e1c31", x: "68%", y: "20%" },
    { bg: "linear-gradient(145deg,#5f6340,#141608)", a: "#e8e3a4", b: "#889153", c: "#3e4720", x: "25%", y: "30%" },
    { bg: "linear-gradient(145deg,#304e68,#08111b)", a: "#bad7eb", b: "#527fa3", c: "#1c354c", x: "77%", y: "31%" },
    { bg: "linear-gradient(145deg,#6a4d3f,#180f0b)", a: "#edd1b6", b: "#986a51", c: "#4a2f25", x: "65%", y: "18%" },
    { bg: "linear-gradient(145deg,#445b4d,#0d1711)", a: "#d2dcb6", b: "#6d9177", c: "#283f31", x: "32%", y: "23%" },
    { bg: "linear-gradient(145deg,#524666,#100c18)", a: "#ddd0ed", b: "#776696", c: "#322744", x: "70%", y: "29%" }
  ];

  const rawVideos = [
    ["v01", "雾岭列车", "旅行影像 · 第一季", "01:42:18", 6138000, 1845000, ["旅行", "自然"], ["林夏"], "本地影库", 0],
    ["v02", "沿海公路的蓝色时刻", "公路日记", "00:48:32", 2912000, 0, ["旅行", "海岸"], ["周野"], "家庭媒体", 1],
    ["v03", "深夜面包房", "城市微光", "01:16:04", 4564000, 0, ["城市", "美食"], ["苏晴"], "家庭媒体", 2],
    ["v04", "河谷观星指南", "自然笔记", "00:56:27", 3387000, 928000, ["自然", "夜景"], ["顾川"], "WebDAV 归档", 3],
    ["v05", "旧城雨季", "城市微光", "01:27:39", 5259000, 0, ["城市", "雨天"], ["林夏", "苏晴"], "本地影库", 4],
    ["v06", "岛屿植物志", "自然笔记", "00:39:55", 2395000, 0, ["自然", "纪录"], ["顾川"], "WebDAV 归档", 5],
    ["v07", "凌晨四点的电台", "声音档案", "01:05:11", 3911000, 0, ["城市", "声音"], ["陈默"], "本地影库", 6],
    ["v08", "山间手作课", "生活实验", "00:44:08", 2648000, 0, ["手作", "生活"], ["周野", "苏晴"], "家庭媒体", 7],
    ["v09", "北方候鸟", "自然笔记", "00:52:46", 3166000, 0, ["自然", "动物"], ["顾川"], "WebDAV 归档", 8],
    ["v10", "纸张与墨的十二道工序", "手艺人", "01:11:29", 4289000, 0, ["手作", "纪录"], ["沈岚"], "本地影库", 9],
    ["v11", "小城夏日放映会", "公路日记", "00:58:17", 3497000, 0, ["旅行", "人物"], ["林夏", "周野"], "家庭媒体", 10],
    ["v12", "雪线之上", "自然笔记", "01:24:36", 5076000, 0, ["自然", "旅行"], ["顾川", "沈岚"], "WebDAV 归档", 11]
  ];

  const videos = rawVideos.map(function (v, index) {
    return {
      id: v[0], title: v[1], display_name: v[1] + ".mp4", series: v[2], duration: v[3], duration_ms: v[4],
      progress_ms: v[5], tags: v[6], actors: v[7], source_name: v[8], art: arts[v[9]],
      thumbnail_url: null, playback_url: "/api/v1/videos/" + v[0] + "/stream", download_url: "/api/v1/videos/" + v[0] + "/download",
      width: index % 3 === 0 ? 3840 : 1920, height: index % 3 === 0 ? 2160 : 1080,
      liked: index === 0 || index === 4, favorited: index === 0 || index === 3 || index === 8,
      completed: false, last_played_at: v[5] ? "2026-08-17T19:26:00+08:00" : null,
      source_mode: index > 7 ? "direct" : "local", created_at: "2026-08-" + String(17 - index).padStart(2, "0") + "T10:00:00+08:00",
      index_state: { basic: "ready", visual: "ready", ocr: "ready", faces: index === 6 ? "pending" : "ready" }
    };
  });

  const people = [
    ["p1", "林夏", 42, "#4e668f", "#c79678"], ["p2", "顾川", 36, "#355f58", "#bd8d6b"],
    ["p3", "周野", 29, "#745145", "#d4a47e"], ["p4", "苏晴", 23, "#624c72", "#deb08e"],
    ["p5", "沈岚", 18, "#746d42", "#d2a987"], ["p6", "陈默", 15, "#3f6077", "#bc8a70"],
    ["p7", "未命名 7A2", 9, "#555d68", "#c89c7b"], ["p8", "未命名 2F8", 6, "#5d4d54", "#c69277"]
  ].map(function (p) { return { id: p[0], name: p[1], face_count: p[2], coat: p[3], skin: p[4], hidden: false, is_named: !p[1].startsWith("未命名") }; });

  const collections = [
    { id: "c1", name: "自然笔记", description: "山川、植物与动物的个人影像记录。", video_count: 4, duration_ms: 14024000, cover_video_id: "v04" },
    { id: "c2", name: "城市微光", description: "夜晚、街道和仍然亮着的窗。", video_count: 2, duration_ms: 9823000, cover_video_id: "v03" },
    { id: "c3", name: "公路日记", description: "从海岸到小城的移动片段。", video_count: 2, duration_ms: 6409000, cover_video_id: "v02" },
    { id: "c4", name: "手艺人", description: "关于材料、时间和手的故事。", video_count: 2, duration_ms: 6937000, cover_video_id: "v10" }
  ];

  const tagGroups = [
    { id: "tg1", name: "题材", selection_mode: "multi", tags: [{ id: "t1", name: "自然", video_count: 5 }, { id: "t2", name: "旅行", video_count: 4 }, { id: "t3", name: "城市", video_count: 3 }, { id: "t4", name: "手作", video_count: 2 }] },
    { id: "tg2", name: "氛围", selection_mode: "multi", tags: [{ id: "t5", name: "夜景", video_count: 3 }, { id: "t6", name: "雨天", video_count: 1 }, { id: "t7", name: "安静", video_count: 6 }] },
    { id: "tg3", name: "来源", selection_mode: "single", tags: [{ id: "t8", name: "原创", video_count: 8 }, { id: "t9", name: "归档", video_count: 4 }] },
    { id: "tg4", name: "状态", selection_mode: "multi", tags: [{ id: "t10", name: "待整理", video_count: 2 }, { id: "t11", name: "精选", video_count: 5 }] }
  ];

  const searchHits = [
    { id: "h1", video_id: "v01", frame_id: "f101", timestamp_ms: 1845000, time: "30:45", display_name: "雾岭列车", score: .93, sources: ["画面语义"], evidence: "列车刚刚穿过最后一段隧道，窗外的雾开始散开。", art: arts[0] },
    { id: "h2", video_id: "v04", frame_id: "f204", timestamp_ms: 928000, time: "15:28", display_name: "河谷观星指南", score: .89, sources: ["字幕", "OCR"], evidence: "银河升起之前，先找到河谷北侧那棵独立的松树。", art: arts[3] },
    { id: "h3", video_id: "v12", frame_id: "f812", timestamp_ms: 2420000, time: "40:20", display_name: "雪线之上", score: .86, sources: ["画面语义", "人物"], evidence: "风雪短暂减弱，远处的山脊在蓝色晨光中显现。", art: arts[11] },
    { id: "h4", video_id: "v09", frame_id: "f609", timestamp_ms: 1160000, time: "19:20", display_name: "北方候鸟", score: .81, sources: ["元数据"], evidence: "候鸟沿着浅滩转向，镜头捕捉到水面上的第一束光。", art: arts[8] }
  ];

  // ==========================================================================
  // 传输中心与任务中心
  //
  // 词汇与字段只依据后端接口：
  //   上传阶段名        backend/imagefind/uploads.py:147-172（4 个阶段）
  //   上传阶段文案      backend/imagefind/uploads.py:26-38（UPLOAD_PHASE_LABELS）
  //   上传可操作能力    backend/imagefind/uploads.py:174-177（can_cancel / can_retry / can_discard）
  //   任务通道          backend/imagefind/jobs.py:19-33（ai / transfer / download / scan）
  //   任务字段          backend/imagefind/jobs.py:164-189 + 152-162（lane / inference_diagnostics）
  //   通道资源          backend/imagefind/resources.py:528-590（limit / running / queued / paused / pressure_reason）
  // ==========================================================================

  const NOW = "2026-08-17T20:12:00+08:00";

  /// 后端 uploads.py:26-38 的 UPLOAD_PHASE_LABELS，客户端唯一一份。
  // 状态词只有这一组（与 Web 生产端 UPLOAD_STATUS_TEXT 一致）；阶段名在 STAGE_LABELS。
   const UPLOAD_PHASE_LABELS = {
    receiving: "上传中",
    queued: "待上传",
   paused: "待上传",
    encrypting: "正在本地加密",
    local_processing: "上传中",
    external_copying: "上传中",
    external_verifying: "上传中",
    cataloging: "上传中",
    ai_queued: "上传中",
    completed: "上传完成",
    failed: "上传失败",
    cancelled: "已取消"
  };

  /// 后端 uploads.py:147-172 的四个阶段名（顺序即用户看到的阶段明细顺序）。
  const STAGE_LABELS = {
    receiving: "上传至 ImageFind",
    local_processing: "本地校验与处理",
    remote: "云盘复制与校验",
    remote_local: "写入媒体来源",
    cataloging: "加入媒体库并排队 AI"
  };

  /// 任务状态词（后端 jobs.status 与 resources.py 的让行语义）。
  const JOB_STATUS_LABELS = {
    queued: "等待",
    running: "进行中",
    paused: "让行",
    resource_wait: "资源等待",
    completed: "已完成",
    failed: "失败",
    cancelled: "已取消"
  };

  /// 设备端（本机上传引擎）独有状态：服务端没有对应 status，
  /// 对应 Flutter 端 upload_engine.dart 的 paused / received。
  const DEVICE_PHASE_LABELS = { paused: "已暂停", received: "等待上传通道" };

  const JOB_LANE_LABELS = { ai: "AI 识别", transfer: "上传转存", download: "后台下载", scan: "来源扫描" };

  /// 后端 jobs.py:19-28 的 kind → 用户可读动作名。
  const JOB_KIND_LABELS = {
    index_video: "索引视频",
    suggest_tags: "生成标签建议",
    install_models: "安装模型",
    prepare_ai_runtime: "准备 AI 运行环境",
    transfer_upload: "上传转存",
    refresh_path: "刷新文件路径",
    aria2_download: "后台下载",
    scan_source: "扫描来源"
  };

  /// 媒体库筛选用的数据源（与 uploads.source_id 对应）。
  const libraries = [
    { id: "s1", name: "本地影库" },
    { id: "s2", name: "家庭媒体" },
    { id: "s3", name: "WebDAV 归档" }
  ];

  function stageState(terminal, done, active) {
    if (terminal) return terminal;
    return done ? "completed" : active ? "active" : "pending";
  }

  /// 与 uploads.py:142-172 的 step_state / stages 构造保持一致。
  function buildStages(row) {
    const phase = row.phase || row.status;
    const terminal = row.status === "failed" ? "failed" : row.status === "cancelled" ? "cancelled" : null;
    const receiveDone = phase !== "receiving";
    const localDone = ["receiving", "queued", "encrypting", "local_processing"].indexOf(phase) < 0;
    const remoteRequired = Boolean(row.remoteRequired);
    const remoteDone = !remoteRequired || ["cataloging", "ai_queued", "completed"].indexOf(phase) >= 0 || row.status === "completed";
    const catalogDone = phase === "ai_queued" || phase === "completed";
    return [
      { key: "receiving", label: STAGE_LABELS.receiving, state: stageState(terminal, receiveDone, phase === "receiving"), progress: receiveDone ? 1 : (row.progress || 0) },
      { key: "local_processing", label: STAGE_LABELS.local_processing, state: stageState(terminal, localDone, ["queued", "encrypting", "local_processing"].indexOf(phase) >= 0), progress: localDone ? 1 : (row.localProgress || 0) },
      { key: "remote", label: remoteRequired ? STAGE_LABELS.remote : STAGE_LABELS.remote_local, state: stageState(terminal, remoteDone, phase === "external_copying" || phase === "external_verifying"), progress: remoteDone ? 1 : (row.remoteProgress == null ? 0 : row.remoteProgress) },
      { key: "cataloging", label: STAGE_LABELS.cataloging, state: stageState(terminal, catalogDone, phase === "cataloging"), progress: catalogDone ? 1 : 0 }
    ];
  }

  function normalizeUpload(row) {
    const phase = row.phase || row.status;
    const size = row.sizeBytes || 0;
    const received = Math.min(row.bytesReceived || 0, size);
    const progress = size > 0 ? received / size : 0;
    const recoveryState = row.recoveryState ||
      (row.status === "failed" ? "missing" :
        (row.status === "completed" || row.status === "cancelled") ? "released" : "receiving");
    // 已入库的任务可以给出影片封面（列结构里的「缩略图」列）；未入库/进行中用中性占位块。
    const video = row.videoId ? videos.filter(function (item) { return item.id === row.videoId; })[0] : null;
    return {
      id: row.id,
      type: "upload",
      filename: row.filename,
      title: row.title || "",
      display_name: row.title || row.filename,
      status: row.status,
      stage: phase,
      stage_label: UPLOAD_PHASE_LABELS[phase] || "上传处理中",
      size_bytes: size,
      bytes_received: received,
      transferred_bytes: row.status === "receiving" ? received : size,
      progress: progress,
      local_progress: row.localProgress == null ? 1 : row.localProgress,
      remote_progress: row.remoteProgress == null ? null : row.remoteProgress,
      remote_required: Boolean(row.remoteRequired),
      source_id: row.sourceId,
      source: row.source,
      relative_path: row.relativePath || "",
      created_at: row.createdAt,
      updated_at: row.updatedAt || row.createdAt,
      video_id: row.videoId || null,
      cover_art: video ? video.art : null,
      speed_bps: row.status === "receiving" ? (row.speedBps || 0) : 0,
      device: Boolean(row.device),
      deduplicated: Boolean(row.deduplicated),
      resume_mode: row.resumeMode || "restart",
      recovery_state: recoveryState,
      recovery_mode: row.recoveryMode || (recoveryState === "available" ? "original" : null),
      retry_count: row.retryCount || 0,
      next_retry_at: row.nextRetryAt || null,
      failure_stage: row.failureStage || null,
      requires_reupload: row.status === "failed" && recoveryState === "missing",
      can_cancel: row.canCancel != null ? row.canCancel : (["receiving", "queued", "transferring"].indexOf(row.status) >= 0 && row.failureStage !== "commit"),
      can_retry: row.status === "failed" && ["available", "catalog"].indexOf(recoveryState) >= 0,
      can_discard: ["failed", "cancelled", "completed"].indexOf(row.status) >= 0,
      message: row.message || "",
      error: row.error || "",
      stages: buildStages(row)
    };
  }

  // 传输中心默认场景：23 条上传任务（3 页，每页 10 条），覆盖全部状态。
  const rawUploads = [
    // 失败：可续传 / 需重新上传 / 重新入库 / 长文件名与长错误
    { id: "u101", filename: "林间慢行-补拍-最终版.mov", title: "", status: "failed", phase: "external_verifying", sourceId: "s2", source: "家庭媒体", relativePath: "/旅行/待整理", sizeBytes: 8412000000, bytesReceived: 8412000000, remoteRequired: true, remoteProgress: .46, createdAt: "2026-08-17T19:41:00+08:00", resumeMode: "offset", recoveryState: "available", failureStage: "transfer", error: "云盘校验失败：第 12 个分块 SHA-256 与本地摘要不一致，已保留恢复副本。" },
    { id: "u102", filename: "港口晨雾.mp4", title: "港口晨雾（第二版）", status: "failed", phase: "receiving", sourceId: "s1", source: "本地影库", relativePath: "/城市微光", sizeBytes: 3120000000, bytesReceived: 1123000000, createdAt: "2026-08-17T19:22:00+08:00", recoveryState: "missing", failureStage: "transfer", error: "本机暂存副本已丢失，需要重新选择文件后继续。" },
    { id: "u103", filename: "深夜面包房-4K.mp4", title: "", status: "failed", phase: "cataloging", sourceId: "s2", source: "家庭媒体", relativePath: "/城市微光", sizeBytes: 4564000000, bytesReceived: 4564000000, createdAt: "2026-08-17T19:57:00+08:00", failureStage: "catalog", recoveryState: "catalog", error: "文件已写入媒体来源，但媒体库记录失败：数据库事务冲突。" },
    { id: "u104", filename: "2026-08-17-家庭聚会-客厅-手持稳定器-第三机位-高码率-原始素材-未剪辑-备份.mov", title: "", status: "failed", phase: "local_processing", sourceId: "s1", source: "本地影库", relativePath: "/待整理/2026 夏", sizeBytes: 15980000000, bytesReceived: 15980000000, localProgress: .31, createdAt: "2026-08-17T19:05:00+08:00", recoveryState: "available", failureStage: "transfer", error: "本机读写失败：设备上没有空间（写入 /vol1/media/.imagefind-staging/u104 时失败），请释放空间后重试；已保留恢复副本与全部分块。" },
    // 历史：已取消（恢复副本已保留）、完成（秒传）、完成（普通）
    { id: "u105", filename: "旧城雨季.mov", title: "", status: "cancelled", phase: "local_processing", sourceId: "s1", source: "本地影库", relativePath: "/城市微光", sizeBytes: 5259000000, bytesReceived: 5259000000, localProgress: .58, createdAt: "2026-08-17T18:55:00+08:00", updatedAt: "2026-08-17T18:57:00+08:00", recoveryState: "available", message: "已取消，恢复副本已保留", canCancel: false },
    { id: "u106", filename: "北方候鸟.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 3166000000, bytesReceived: 3166000000, deduplicated: true, createdAt: "2026-08-17T18:30:00+08:00", videoId: "v09", updatedAt: "2026-08-17T18:36:00+08:00", message: "服务器已存在相同内容，未重复传输", recoveryState: "released" },
    { id: "u107", filename: "雪线之上.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 5076000000, bytesReceived: 5076000000, createdAt: "2026-08-17T18:02:00+08:00", videoId: "v12", updatedAt: "2026-08-17T18:09:00+08:00", message: "已加入媒体库，AI 识别已排队", recoveryState: "released" },
    { id: "u108", filename: "山间手作课.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s2", source: "家庭媒体", relativePath: "/生活实验", sizeBytes: 2648000000, bytesReceived: 2648000000, createdAt: "2026-08-17T17:44:00+08:00", videoId: "v08", updatedAt: "2026-08-17T17:52:00+08:00", recoveryState: "released" },
    // 进行中：设备上传（真实字节百分比）、服务端接收、本地处理、云盘复制（进度不可见）、云盘校验、入库排队
    { id: "u109", filename: "沿海公路的蓝色时刻.mov", title: "", status: "receiving", phase: "receiving", sourceId: "s2", source: "家庭媒体", relativePath: "/公路日记", sizeBytes: 8412000000, bytesReceived: 6218000000, speedBps: 44040192, device: true, createdAt: "2026-08-17T20:04:00+08:00" },
    { id: "u110", filename: "小城夏日放映会.mp4", title: "", status: "receiving", phase: "receiving", sourceId: "s1", source: "本地影库", relativePath: "/公路日记", sizeBytes: 3497000000, bytesReceived: 1011000000, speedBps: 12582912, createdAt: "2026-08-17T20:07:00+08:00" },
    { id: "u111", filename: "纸张与墨的十二道工序.mp4", title: "", status: "transferring", phase: "local_processing", sourceId: "s1", source: "本地影库", relativePath: "/手艺人", sizeBytes: 4289000000, bytesReceived: 4289000000, localProgress: .62, createdAt: "2026-08-17T19:58:00+08:00" },
    { id: "u112", filename: "岛屿植物志.mp4", title: "", status: "transferring", phase: "external_copying", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 2395000000, bytesReceived: 2395000000, remoteRequired: true, remoteProgress: null, createdAt: "2026-08-17T19:52:00+08:00", message: "云盘任务已提交，进度由云盘返回前保持未知" },
    { id: "u113", filename: "凌晨四点的电台.mp4", title: "", status: "transferring", phase: "external_verifying", sourceId: "s3", source: "WebDAV 归档", relativePath: "/声音档案", sizeBytes: 3911000000, bytesReceived: 3911000000, remoteRequired: true, remoteProgress: .78, createdAt: "2026-08-17T19:48:00+08:00" },
    { id: "u114", filename: "河谷观星指南.mp4", title: "", status: "indexing", phase: "cataloging", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 3387000000, bytesReceived: 3387000000, remoteRequired: true, remoteProgress: 1, createdAt: "2026-08-17T19:38:00+08:00" },
    // 等待：等待通道、云盘目标排队、自动重试中
    { id: "u115", filename: "雾岭列车-导演剪辑.mov", title: "", status: "queued", phase: "queued", sourceId: "s2", source: "家庭媒体", relativePath: "/旅行影像", sizeBytes: 12290000000, bytesReceived: 0, createdAt: "2026-08-17T20:09:00+08:00" },
    { id: "u116", filename: "候鸟迁徙-补充素材.mp4", title: "", status: "queued", phase: "queued", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 2147000000, bytesReceived: 0, remoteRequired: true, createdAt: "2026-08-17T20:06:00+08:00" },
    { id: "u117", filename: "夏日放映会-幕后.mov", title: "", status: "queued", phase: "queued", sourceId: "s1", source: "本地影库", relativePath: "/公路日记", sizeBytes: 5838000000, bytesReceived: 0, retryCount: 3, nextRetryAt: "2026-08-17T20:14:00+08:00", createdAt: "2026-08-17T19:12:00+08:00", message: "第 3 次重试：上游暂时不可用" },
    // 历史补充（保持 23 条 = 3 页）
    { id: "u118", filename: "纸张与墨-花絮.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s1", source: "本地影库", relativePath: "/手艺人", sizeBytes: 1284000000, bytesReceived: 1284000000, createdAt: "2026-08-17T16:20:00+08:00", videoId: "v10", updatedAt: "2026-08-17T16:26:00+08:00", recoveryState: "released" },
    { id: "u119", filename: "深夜面包房-花絮.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s2", source: "家庭媒体", relativePath: "/城市微光", sizeBytes: 986000000, bytesReceived: 986000000, createdAt: "2026-08-17T15:41:00+08:00", videoId: "v03", updatedAt: "2026-08-17T15:47:00+08:00", recoveryState: "released" },
    { id: "u120", filename: "旧城雨季-调色版.mov", title: "", status: "completed", phase: "ai_queued", sourceId: "s1", source: "本地影库", relativePath: "/城市微光", sizeBytes: 5482000000, bytesReceived: 5482000000, createdAt: "2026-08-17T14:12:00+08:00", videoId: "v05", updatedAt: "2026-08-17T14:20:00+08:00", deduplicated: true, recoveryState: "released" },
    { id: "u121", filename: "岛屿植物志-第二季素材.mp4", title: "", status: "cancelled", phase: "queued", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 7620000000, bytesReceived: 0, createdAt: "2026-08-17T13:05:00+08:00", videoId: "v06", updatedAt: "2026-08-17T13:09:00+08:00", recoveryState: "released", canCancel: false },
    { id: "u122", filename: "北方候鸟-慢动作.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s3", source: "WebDAV 归档", relativePath: "/自然笔记", sizeBytes: 1832000000, bytesReceived: 1832000000, createdAt: "2026-08-17T11:48:00+08:00", videoId: "v09", updatedAt: "2026-08-17T11:55:00+08:00", recoveryState: "released" },
    { id: "u123", filename: "山间手作课-第二机位.mp4", title: "", status: "completed", phase: "ai_queued", sourceId: "s2", source: "家庭媒体", relativePath: "/生活实验", sizeBytes: 2418000000, bytesReceived: 2418000000, createdAt: "2026-08-16T21:30:00+08:00", videoId: "v08", updatedAt: "2026-08-16T21:38:00+08:00", recoveryState: "released" }
  ];

  const uploads = rawUploads.map(normalizeUpload);

  // 「大量历史与失败」场景：演示 99+ 徽标与多页分页（105 条失败）。
  function scaleUploads() {
    const list = uploads.slice();
    for (let index = 0; index < 105; index++) {
      list.push(normalizeUpload({
        id: "ux" + String(index + 1).padStart(3, "0"),
        filename: "归档素材-" + String(index + 1).padStart(3, "0") + ".mp4",
        title: "",
        status: "failed",
        phase: "external_verifying",
        sourceId: index % 2 === 0 ? "s3" : "s1",
        source: index % 2 === 0 ? "WebDAV 归档" : "本地影库",
        relativePath: "/归档/2026-08",
        sizeBytes: 524288000 + index * 1048576,
        bytesReceived: 524288000 + index * 1048576,
        remoteRequired: true,
        remoteProgress: .2,
        recoveryState: "available",
        failureStage: "transfer",
        createdAt: "2026-08-1" + (index % 7) + "T0" + (index % 9) + ":12:00+08:00",
        error: "云盘校验失败：对象大小与本地不一致，已保留恢复副本。"
      }));
    }
    return list;
  }

  // 下载任务（aria2 后台下载 + 本机离线缓存），kind 对应 downloads.py 的 http / magnet / torrent。
  const downloads = [
    { id: "d201", kind: "torrent", display_name: "field-recording-07.torrent", status: "downloading", progress: .58, total_bytes: 13743895347, completed_bytes: 7972090341, speed_bps: 18874368, eta_seconds: 306, file_count: 12, source_id: "s3", source: "WebDAV 归档", relative_path: "/归档/田野录音", created_at: "2026-08-17T19:20:00+08:00", error: "" },
    { id: "d202", kind: "magnet", display_name: "summer-screening-2026.mp4", status: "downloading", progress: .23, total_bytes: 5153960755, completed_bytes: 1185510973, speed_bps: 8388608, eta_seconds: 473, file_count: 1, source_id: "s2", source: "家庭媒体", relative_path: "/公路日记", created_at: "2026-08-17T19:52:00+08:00", error: "" },
    { id: "d203", kind: "http", display_name: "winter-road-master.mov", status: "queued", progress: 0, total_bytes: 9019431321, completed_bytes: 0, speed_bps: 0, eta_seconds: null, file_count: 1, source_id: "s1", source: "本地影库", relative_path: "/待整理/2026 冬", created_at: "2026-08-17T20:05:00+08:00", error: "" },
    { id: "d204", kind: "http", display_name: "档案馆-口述历史-第 04 卷-原始录音-未压缩-含字幕轨.wav", status: "paused", progress: .41, total_bytes: 34359738368, completed_bytes: 14087492731, speed_bps: 0, eta_seconds: null, file_count: 3, source_id: "s3", source: "WebDAV 归档", relative_path: "/归档/口述历史", created_at: "2026-08-17T18:11:00+08:00", error: "" },
    { id: "d205", kind: "magnet", display_name: "coastal-highway-raw.mkv", status: "failed", progress: .07, total_bytes: 25769803776, completed_bytes: 1803886264, speed_bps: 0, eta_seconds: null, file_count: 24, source_id: "s2", source: "家庭媒体", relative_path: "/公路日记/原始", created_at: "2026-08-17T17:02:00+08:00", error: "aria2 报告错误：找不到可用的 peer，已暂停任务；恢复连接后可重试。" },
    { id: "d206", kind: "http", display_name: "summer-screening.mp4", status: "completed", progress: 1, total_bytes: 2791728742, completed_bytes: 2791728742, speed_bps: 0, eta_seconds: 0, file_count: 1, source_id: "s2", source: "家庭媒体", relative_path: "/公路日记", created_at: "2026-08-16T22:40:00+08:00", error: "" },
    { id: "d207", kind: "torrent", display_name: "night-bakery-archive.torrent", status: "completed", progress: 1, total_bytes: 6442450944, completed_bytes: 6442450944, speed_bps: 0, eta_seconds: 0, file_count: 8, source_id: "s1", source: "本地影库", relative_path: "/城市微光", created_at: "2026-08-16T20:12:00+08:00", error: "" },
    // 文件丢失：来源已被移除，体积与文件数都未知 —— 列结构里必须显示破折号而不是空白。
    { id: "d208", kind: "magnet", display_name: "archive-reel-1998.mkv", status: "missing", progress: 0, total_bytes: 0, completed_bytes: 0, speed_bps: 0, eta_seconds: null, file_count: 0, source_id: "s3", source: "WebDAV 归档", relative_path: "/归档/1998", created_at: "2026-08-15T09:12:00+08:00", error: "源文件已从下载客户端移除，只能重新添加任务。" }
  ].map(function (row) {
    return Object.assign({}, row, {
      type: "download",
      display_name: row.display_name,
      speed: row.status === "downloading" ? row.speed_bps : 0,
      error: row.error || ""
    });
  });

  // 后台任务数据覆盖四条通道：ai / scan 是任务中心自有的，
  // transfer / download 是**边界负例**——上传中心拥有它们，任务中心不得显示。
  const rawJobs = [
    ["j101", "index_video", "索引「雾岭列车」画面与字幕", "ai", "running", .42, "已处理 18 分钟素材", "", null, 1, "2026-08-17T20:05:00+08:00", "CPU", "GPU 不可用，已回退到 CPU", "v01"],
    ["j102", "install_models", "安装 OCR 模型", "ai", "queued", 0, "等待资源", "", "可用内存不足，等待系统恢复", 1, "2026-08-17T19:58:00+08:00", null, null, null],
    ["j103", "suggest_tags", "生成标签建议", "ai", "queued", .31, "已生成 42 条建议", "", "管理员已暂停后台任务", 2, "2026-08-17T19:44:00+08:00", "CPU", null, null],
    ["j104", "index_video", "索引「旧城雨季」人物", "ai", "failed", .12, "已处理 3 分钟素材", "人脸模型推理失败：显存不足；已回退到 CPU 后仍然失败，可在资源控制中降低并发后重试。", null, 3, "2026-08-17T18:20:00+08:00", "CPU", "GPU 显存不足，已回退到 CPU", "v05"],
    ["j105", "index_visual", "更新画面语义索引", "ai", "completed", 1, "完成 12 个视频", "", null, 1, "2026-08-17T17:20:00+08:00", "GPU", null, null],
    ["j106", "suggest_tags", "重新分析标签建议", "ai", "cancelled", .08, "用户已取消", "", null, 1, "2026-08-17T16:40:00+08:00", null, null, null],
    ["j107", "transfer_upload", "转存「林间慢行-补拍-最终版.mov」", "transfer", "running", .62, "正在复制到云盘", "", null, 1, "2026-08-17T20:03:00+08:00", null, null, null],
    ["j108", "refresh_path", "刷新文件路径", "transfer", "queued", 0, "等待资源", "", "应用数据盘剩余空间不足", 1, "2026-08-17T19:50:00+08:00", null, null, null],
    ["j109", "transfer_upload", "转存「港口晨雾.mp4」", "transfer", "failed", .46, "已上传全部分块", "云盘校验失败：对象大小与本地不一致；恢复副本已保留，可直接重试。", null, 2, "2026-08-17T19:10:00+08:00", null, null, null],
    ["j110", "refresh_path", "刷新「家庭媒体」路径", "transfer", "completed", 1, "家庭媒体 / 旅行", "", null, 1, "2026-08-17T18:44:00+08:00", null, null, null],
    ["j111", "transfer_upload", "转存「深夜面包房-4K.mp4」", "transfer", "cancelled", .2, "用户已取消", "", null, 1, "2026-08-17T17:30:00+08:00", null, null, null],
    ["j112", "aria2_download", "下载 summer-screening-2026.mp4", "download", "running", .23, "18 MB/s · 还剩 8 分钟", "", null, 1, "2026-08-17T19:52:00+08:00", null, null, null],
    ["j113", "aria2_download", "下载 winter-road-master.mov", "download", "queued", 0, "等待下载通道", "", null, 1, "2026-08-17T20:05:00+08:00", null, null, null],
    ["j114", "aria2_download", "下载「档案馆-口述历史-第 04 卷」", "download", "paused", .41, "已暂停 · 可继续", "", null, 1, "2026-08-17T18:11:00+08:00", null, null, null],
    ["j115", "aria2_download", "下载 coastal-highway-raw.mkv", "download", "failed", .07, "找不到可用的 peer", "aria2 报告错误：没有可用 peer；种子已失效，请更换来源后重试。", null, 4, "2026-08-17T17:02:00+08:00", null, null, null],
    ["j116", "aria2_download", "下载 summer-screening.mp4", "download", "completed", 1, "已完成并写入媒体库", "", null, 1, "2026-08-16T22:40:00+08:00", null, null, null],
    ["j117", "aria2_download", "下载 night-bakery-archive.torrent", "download", "cancelled", .12, "用户已取消", "", null, 1, "2026-08-16T20:30:00+08:00", null, null, null],
    ["j118", "scan_source", "扫描 WebDAV 归档", "scan", "running", .68, "已发现 1,248 个文件", "", null, 1, "2026-08-17T20:06:00+08:00", null, null, null],
    ["j119", "scan_source", "扫描本地影库", "scan", "queued", 0, "等待资源", "", "CPU 持续繁忙，后台任务已让出资源", 1, "2026-08-17T20:00:00+08:00", null, null, null],
    ["j120", "scan_source", "扫描「家庭媒体」", "scan", "failed", .34, "已发现 402 个文件", "连接 WebDAV 失败：证书校验不通过；请在数据源中确认证书或改用直连模式后重试。", null, 2, "2026-08-17T18:05:00+08:00", null, null, null],
    ["j121", "scan_source", "扫描「本地影库」", "scan", "completed", 1, "已索引 12 个视频", "", null, 1, "2026-08-17T16:20:00+08:00", null, null, null],
    ["j122", "scan_source", "扫描「WebDAV 归档」", "scan", "cancelled", .05, "用户已取消", "", null, 1, "2026-08-17T15:10:00+08:00", null, null, null],
    ["j123", "prepare_ai_runtime", "准备 AI 运行环境", "ai", "completed", 1, "3 个组件已就绪", "", null, 1, "2026-08-17T14:02:00+08:00", null, null, null],
    ["j124", "scan_source", "扫描「自然笔记」目录", "scan", "completed", 1, "已索引 4 个视频", "", null, 1, "2026-08-17T13:40:00+08:00", null, null, null],
    ["j125", "aria2_download", "下载 field-recording-07.torrent", "download", "running", .58, "18 MB/s · 还剩 5 分钟", "", null, 1, "2026-08-17T19:20:00+08:00", null, null, null],
    ["j126", "index_video", "索引「北方候鸟」字幕", "ai", "completed", 1, "完成 52 分钟素材", "", null, 1, "2026-08-17T12:20:00+08:00", "GPU", null, "v09"],
    ["j127", "scan_source", "扫描「城市微光」目录", "scan", "completed", 1, "已索引 2 个视频", "", null, 1, "2026-08-17T11:05:00+08:00", null, null, null],
    ["j128", "refresh_path", "刷新「WebDAV 归档」路径", "transfer", "completed", 1, "WebDAV 归档 / 自然笔记", "", null, 1, "2026-08-17T10:12:00+08:00", null, null, null]
  ];

  const jobs = rawJobs.map(function (row) {
    const retryable = row[4] === "failed";
    return {
      id: row[0], kind: row[1], label: row[2], lane: row[3], status: row[4], progress: row[5],
      message: row[6], error: row[7], pause_reason: row[8], attempts: row[9], created_at: row[10],
      video_id: row[13] || null,
      // 排队 + 资源让行原因 = 资源等待（后端只在资源治理器压住任务时写 pause_reason）。
      resource_wait: row[4] === "queued" && Boolean(row[8]),
      retryable: retryable,
      inference_diagnostics: row[11] || row[12]
        ? { actual_device: row[11], fallback_reason: row[12] }
        : null
    };
  });

  /// resources.py:528-590 的 lanes 结构：limit / running / queued / paused / pressure_reason。
  /// 注意：这个对象是 /system/resources 的镜像，四条通道都在（含 transfer / download），
  /// 因为任务中心要用它来判断「非自有通道是否正在占用资源」，从而给出交叉提示。
  const laneStatus = {
    ai: { limit: 1, running: 1, queued: 1, paused: 0, pressure_reason: "可用内存不足，等待系统恢复" },
    transfer: { limit: 2, running: 1, queued: 1, paused: 0, pressure_reason: null },
    download: { limit: 2, running: 2, queued: 1, paused: 1, pressure_reason: null },
    scan: { limit: 1, running: 1, queued: 1, paused: 0, pressure_reason: "CPU 持续繁忙，后台任务已让出资源" }
  };

  /// 任务中心只拥有「非传输类后台任务」：AI 识别 + 来源扫描。
  /// 上传转存 / 后台下载属于上传中心（见 uploadedLanes 的负例数据）。
  const jobLanes = [
    { id: "all", label: "全部", resource: null },
    { id: "ai", label: "AI 识别", resource: "ai" },
    { id: "scan", label: "来源扫描", resource: "scan" }
  ];

  const sources = [
    { id: "s1", name: "本地影库", kind: "local", mode: "local", path: "/vol1/media", writable: true, status: "online", used: 63, capacity: "8.0 TB", available: "3.0 TB" },
    { id: "s2", name: "家庭媒体", kind: "webdav", mode: "direct", path: "https://nas.local/dav/media", writable: true, status: "online", used: 48, capacity: "4.0 TB", available: "2.1 TB" },
    { id: "s3", name: "WebDAV 归档", kind: "alist", mode: "encrypted", path: "https://archive.example/dav", writable: false, status: "online", used: 78, capacity: "12.0 TB", available: "2.6 TB" }
  ];

  const files = [
    { id: "fd1", name: "自然笔记", type: "directory", size: "—", modified: "今天 19:42" },
    { id: "fd2", name: "城市微光", type: "directory", size: "—", modified: "昨天 23:08" },
    { id: "fd3", name: "待整理", type: "directory", size: "—", modified: "8月15日" },
    { id: "fl1", name: "雾岭列车.mp4", type: "file", size: "5.8 GB", modified: "今天 18:26" },
    { id: "fl2", name: "沿海公路的蓝色时刻.mov", type: "file", size: "8.4 GB", modified: "8月16日" },
    { id: "fl3", name: "深夜面包房.mp4", type: "file", size: "3.2 GB", modified: "8月14日" }
  ];

  const models = [
    { id: "visual", name: "画面语义", description: "以图搜图与自然语言画面检索", ready: true, version: "v4.2", size: "2.8 GB" },
    { id: "ocr", name: "画面文字 OCR", description: "识别画面中的标题、路牌和字幕", ready: true, version: "v3.1", size: "1.4 GB" },
    { id: "faces", name: "人物识别", description: "聚合同一人物并支持命名", ready: true, version: "v2.7", size: "980 MB" }
  ];

  const PAGE_SIZE = 10;

  // 状态分流（哪个状态属于「失败/进行中/等待/已结束」）只由 app.js 定义一次：
  // 这里如果再留一份 uploadGroup/downloadGroup/jobGroup，就会出现第二套分桶语义。

  // 注意：这里**不导出任何预计算的计数**（原来的 uploadCounts / downloadCounts /
  // jobCounts / retryableFailedCount / scaleUploadCounts 已删除）。
  // 屏幕上的每个数字都由 app.js 从正在渲染的那个列表现算，
  // 否则「分段写 2、列表里有 3 条」这类自相矛盾就会出现。

  window.IFData = {
    arts: arts,
    videos: videos,
    people: people,
    collections: collections,
    tagGroups: tagGroups,
    searchHits: searchHits,
    jobs: jobs,
    transfers: uploads.concat(downloads),
    uploads: uploads,
    scaleUploads: scaleUploads,
    downloads: downloads,
    sources: sources,
    files: files,
    models: models,
    vocabulary: {
      uploadPhase: UPLOAD_PHASE_LABELS,
      devicePhase: DEVICE_PHASE_LABELS,
      stageLabels: STAGE_LABELS,
      jobStatus: JOB_STATUS_LABELS,
      jobLane: JOB_LANE_LABELS,
      jobKind: JOB_KIND_LABELS
    },
    transferPageSize: PAGE_SIZE,
    jobPageSize: PAGE_SIZE,
    libraries: libraries,
    jobLaneStatus: laneStatus,
    jobLanes: jobLanes,
    now: NOW,
    profile: { nickname: "南风", role: "administrator", created_at: "2026-05-12", counts: { favorites: 8, likes: 13, history: 24, continue_watching: 3 } },
    preferences: { autoplay: true, mask_covers: false, theme: "system", home_video_columns: 2 },
    server: { configured: true, version: "1.4.0", access_mode: "direct", url: "https://imagefind.local" },
    resources: { cpu: 36, memory: 58, disk: 72, gpu: 41, profile: "balanced", paused: false, remote_cache: "28.6 GB", rclone: "健康" }
  };
}());
