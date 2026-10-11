# ImageFind 0.5.49 线上 Web 前端验收测试文档

**测试类型**：UI 测试 · 交互测试 · 适用性测试 · 布局测试 · 响应式测试 · 产品合理性评审
**测试对象**：`http://192.168.5.100:8765`（fnOS 侧载部署，`access_mode = direct`）
**被测版本**：`0.5.49`
**文档状态**：执行基线（执行中如有偏差，在报告 §偏差 中记录并说明）
**范围**：仅 Web 前端（桌面 / 平板 / 手机浏览器视口）。不含 Flutter 移动端（`mobile/`）与两个高保真原型（`ui-prototype/`、`mobile-app-prototype/`）。

---

## 0. 红线：隐私遮罩保护

> **本节的优先级高于本文档其余全部内容。任何与本节冲突的用例、步骤或脚本行为，一律以本节为准。**

线上 `mask_covers = true`（已核实，见 §2）。该偏好**持久化在服务端**，全站有 5 处可修改它，其中 3 处会 `PATCH /api/v1/preferences` 直接改写隐私设置：

| 入口 | 代码位置 | 后果 |
|---|---|---|
| 概览外观弹层「遮罩媒体封面」 | [App.tsx:1875](../../frontend/src/App.tsx#L1875) | **持久化**，直接关闭遮罩 |
| 个人中心 → 个人资料「默认遮罩封面」 | [App.tsx:1112](../../frontend/src/App.tsx#L1112) | **持久化** |
| 设置 → 播放与资源「默认遮罩封面」 | [App.tsx:1444](../../frontend/src/App.tsx#L1444) | **持久化** |
| 播放器「显示画面」按钮 | [App.tsx:605](../../frontend/src/App.tsx#L605) | 仅本地 `setMasked(false)` |
| 播放器「遮罩」开关 | [App.tsx:614](../../frontend/src/App.tsx#L614) | 仅本地 |

状态流：`loadPreferences` 在加载偏好时执行 `setMasked(value.mask_covers)`（[App.tsx:1722](../../frontend/src/App.tsx#L1722)）；`updatePreferences` 在 `mask_covers` 被改动时同步本地并落库（[App.tsx:1832](../../frontend/src/App.tsx#L1832)）。

### 0.1 禁止清单（脚本层硬编码，不依赖执行者自觉）

| 编号 | 禁止项 | 实现方式 |
|---|---|---|
| M-1 | 点击上述 5 个控件 | 选择器黑名单 + 点击前拦截断言；外观弹层只测「打开 / 边界 / Esc 关闭」，不触任何 switch |
| M-2 | 请求未遮罩原始画面 | 不导航、不 `fetch` `/api/v1/frames/*/thumbnail`、`/api/v1/videos/*/stream`、`/api/v1/videos/*/download`、`/api/v1/previews/*`。封面只经页面 DOM 截图 |
| M-3 | 标题含「遮罩」「显示画面」「默认遮罩封面」的任意元素被点击 | 文本匹配二次拦截 |
| M-4 | 点击合集管理「设为封面」 | [App.tsx:1179](../../frontend/src/App.tsx#L1179)，会改变代表画面 |
| M-5 | 修改 `mask_covers` 与 `autoplay` 偏好 | 偏好白名单只允许 `home_video_columns`、`theme`；`autoplay` 线上原值 `false` |
| M-6 | 对线上地址运行 `frontend/tests/ui.spec.ts` | 该套件 appearance 用例会 `PATCH {mask_covers:true}`，只能跑本地 Vite |

### 0.2 强制校验

| 编号 | 校验 | 时机 | 失败处理 |
|---|---|---|---|
| G-1 | `GET /api/v1/preferences` → `mask_covers === true` | 开跑前 | **中止**并先上报 |
| G-2 | 同上 | 每批次结束 | 中止 |
| G-3 | 含封面截图后校验遮罩生效（`.covers-masked` 类名 + `filter: blur(22px)`） | 每次截图后 | 删除该图并记为流程违规 |
| G-4 | 运行结束终检 `mask_covers === true` | P7 | 中止并上报 |

### 0.3 事故处置

若 `mask_covers` 变为 `false`：

1. 立即 `PATCH /api/v1/preferences {"mask_covers": true}` 恢复。
2. 删除本次运行中所有未遮罩截图。
3. 在报告中记为 **P0**，附发生时机与触发操作。

---

## 1. 测试目的

1. 找出 Web 前端在**真实数据、真实部署**下的 UI 异常（视觉不一致、token 漂移、字号与对比度不达标）。
2. 找出**布局异常**（横向溢出、断点跳变、裁切、遮挡、固定元素偏移）。
3. 找出**交互异常**（键盘不可达、焦点丢失、浮层关闭语义不一致、状态与结果集错配、无响应承诺）。
4. 验证**适用性**（触摸目标、缩放、减少动效、主题跟随、错误与断网降级、无障碍名称与语义）。
5. 验证**响应式**（320 → 2560px、横屏、平板中间断点、200% 缩放）。
6. 给出**产品视角**的合理性评估（信息架构、命名一致性、危险操作可撤销性、隐私承诺兑现、认知负担）。

---

## 2. 环境与基线（已核实）

| 项 | 结果 |
|---|---|
| 线上地址 | `http://192.168.5.100:8765` |
| 服务 | `uvicorn` 直连，`access_mode = direct` |
| 版本 | `GET /api/v1/status` → `{"configured":true,"version":"0.5.49","access_mode":"direct"}` |
| 产物一致性 | 线上 `index-DVSjXsqS.js`、`index-CJmk1yjV.css` 的 SHA-256 与本地 `frontend/dist/assets/` **逐字节相同** → 代码阅读结论可直接映射到线上 |
| 网络路径 | WireGuard `wgfabric0`（本机 `10.42.0.10`，路由 `192.168.5.0/24`，metric 0），ping 58–65 ms，HTTP 亚秒级 |
| 浏览器 | Chromium 1234（Playwright 1.62.0）。**无 Firefox / WebKit**（见 §9 未覆盖项） |
| 语言 / 时区 | `zh-CN` / `Asia/Shanghai` |
| 默认主题 | 线上 `theme = light` |

### 2.1 线上用户偏好（测试前后必须一致）

| 键 | 值 | 本轮是否允许改动 |
|---|---|---|
| `autoplay` | `false` | 否 |
| `mask_covers` | **`true`** | **否（红线）** |
| `theme` | `light` | 是，结束还原 |
| `home_video_columns` | `2` | 是，结束还原 |
| `upload_paths` | `{ "<sourceId>": "" }` | 否 |
| `notifications_seen_at` | 有值 | 否 |

### 2.2 真实数据基线

| 项 | 结果 |
|---|---|
| 资料库 | 单一来源「移动盘」：`kind = webdav`、`source_driver = alist`、`source_mode = encrypted`、`enabled = true`、`writable = true`、`status = idle` |
| 媒体总量 | **414 部**（`indexed 405` / `pending 9`） |
| 缺字段 | `duration_ms = null` 8 部；`thumbnail_url = null` 8 部；`codec = null` 8 部（与 pending 重叠） |
| 编码分布 | `h264 401`、`hevc 5`、`null 8` |
| 画面形态 | 竖屏 303 / 横屏 103 / 方形 8 |
| 宽度分布 | 272 → 3840，共 **40 种**（含 720px 196 部、1280px 51 部、1920px 17 部、3840px 1 部） |
| 命名压力 | 最长标题与最长源键均 **97 字符**（三重 `.mp4.<md5>.mp4.<md5>.mp4` 后缀）；大量 `SaveTwitter.Net_*` 噪声名 |
| 合集 | **18 个**，`video_count` = `[7,1,5,4,1,1,7,42,8,3,17,5,19,2,3,0,3,118]` → 含 1 个空合集、1 个 118 部大合集 |
| 合集归属 | 229 / 414 部影片在合集中 |
| 上传记录 | **285** 条：`completed 274` / `cancelled 6` / `failed 5` |
| 任务 | `total 292`、`pages 292`、`retryable_failed_count 0` |
| 标签 | 1 个分组（未分组）、2 个标签、153 部带标签、单影片最多 2 个标签 |
| 人物 | **3428** 个人脸聚类，已命名 **0** |
| 演员 | 0 |
| 回收站 | 1 条 |
| 模型 | visual / ocr / faces 全部 ready，`pending_videos 0` |
| 资源策略 | `profile = turbo`、`ai_gpu_mode = throughput`、**`manual_pause = true`（后台任务已被人工暂停）** |
| 存储 | 磁盘 187.2 GB 总 / 已用 154.3 GB / 剩余 31.1 GB；应用占用 5.3 GB |

> **任务受限说明**：`manual_pause = true`，本轮**不恢复队列**。任务中心的「运行中」动态变化不可验证，相关用例标注为**受限**。

---

## 3. 覆盖范围

### 3.1 纳入

**页面与子视图**

| 页面 | 桌面入口 | 移动入口 | 子视图 |
|---|---|---|---|
| 首页 | `.nav-item-1` | 底栏 1 / brand | 默认 feed、聚焦分区浏览器（单列 / 双列）、空态、下拉刷新 |
| 搜索 | `.nav-item-2` | 底栏 2 / 顶栏搜索 | 移动专用搜索头、结果流、空态、游标加载更多 |
| 资料库 | `.nav-item-3` | 更多「资料库」 | 来源网格、文件面板（面包屑 + 文件表）、回收站对话框、添加资料库（4 模式）、OpenList 对话框 |
| 合集 | `.nav-item-4` | 更多「合集」 | 列表、详情（`.collection-preview-nav`，**无 `.page-back`**）、管理（树 / 拖拽 / 移动对话框 / 默认分类） |
| 上传中心 | 侧栏上传项 | 底栏中央 / 更多 | 上传记录（筛选 / 多选 / 批量 / 分页）、后台下载、新建下载对话框 |
| 任务中心 | `.nav-item-6` | 更多「任务中心」 | 3 泳道 × 5 状态、批量重试、分页、空态 |
| 分类与标签 | `.nav-item-7` | 更多「分类与标签」 | 分组卡、标签配置 / 合并、批量赋值、AI 建议审核 |
| 演员与人物 | `.nav-item-8` | 更多「演员与人物」 | 演员资料 / AI 人物 双 tab、各编辑器对话框 |
| 个人中心 | 头像弹层 | `.mobile-profile-button` | 概览 / 收藏 / 喜欢 / 观看记录 / 个人资料 5 tab |
| 设置 | `.nav-item-9` | 更多「设置」 | AI 与网络、存储、备份恢复、账户与 API、播放与资源 5 分区 |
| 播放器 | 任意卡片 | 任意卡片 | 播放 / 进度 / ±10s、倍速菜单、时间点抽屉、合集目录抽屉、视频内检索、合集选择器 |
| 登录 / 首启 | — | — | 首启已配置，只验跳转与错误态 |

**视口清单（13 个）**

| 标签 | 尺寸 | 意图 |
|---|---|---|
| `w320` | 320×568 | 最窄手机 |
| `w360` | 360×640 | 小屏安卓 |
| `w390` | 390×844 | 主力 iPhone |
| `w412` | 412×915 | 主流安卓 |
| `w430` | 430×932 | 大屏 iPhone |
| `t768` | 768×1024 | 小平板竖屏 |
| `t820` | 820×1180 | iPad Air 竖屏 |
| `w900` | 900×800 | 窄桌面（表格卡片化分界） |
| `w1024` | 1024×768 | 小笔记本 |
| `w1280` | 1280×800 | 常规桌面 |
| `w1440` | 1440×900 | 主力桌面 |
| `w1920` | 1920×1080 | 全高清 |
| `w2560` | 2560×1440 | 超宽屏 |
| `land` | 844×390 | 手机横屏 |

**主题**：浅色 / 深色（`emulateMedia`）。**跟随系统**单列验证。
**缩放**：125% / 150% / 200%，以及 200% 文字放大。
**输入**：鼠标（含 hover）、键盘（Tab / Shift+Tab / Enter / Space / 方向键 / Esc）、真实触摸上下文（`isMobile + hasTouch`）。
**偏好**：`prefers-reduced-motion: reduce`。
**错误注入**：500 / 401 / 超时 / `route.abort()` / 畸形 JSON。

### 3.2 排除及原因

| 排除项 | 原因 |
|---|---|
| Firefox / WebKit / iOS Safari / Android WebView | 本机仅 Chromium，需额外下载浏览器；列入 §9 未覆盖项，**不推断其他引擎结论** |
| 写全链路（上传、移动、删除、回收站、备份恢复、改密码、撤销 Token、删除来源、集合解散） | 作用于真实库。仅保留「确认框到确认即取消」与 §7.8 隔离对象最小写入 |
| AI 运行态（任务执行、模型安装、索引补齐、扫描） | `manual_pause = true`，不擅自恢复队列 |
| 备份生成 / 恢复、模型下载、AList 重建、rclone 核验执行 | 破坏性或大流量 |
| Flutter 移动端、两个高保真原型 | 范围已定为 Web 前端 |
| 后端 API 语义正确性 | 由 `tests/` 247 例与 `scripts/live-*` 负责 |
| 性能压测、并发压力 | 独立专项 |
| 打印样式、RTL / 第二语言 | 产品无此需求，列入未覆盖项 |
| 真实上传大文件（GB 级） | 带宽与暂存配额风险 |

---

## 4. 测试方法与资产

### 4.1 访问与凭据

- 通过环境变量注入，与仓库既有约定一致（`scripts/smoke-live-ui.mjs`、`scripts/live-*.py`）：

| 变量 | 说明 |
|---|---|
| `IMAGEFIND_LIVE_URL` | 线上地址 |
| `IMAGEFIND_LIVE_PASSWORD` | 管理员密码（或改用 `IMAGEFIND_LIVE_TOKEN_FILE`） |
| `IMAGEFIND_LIVE_TOKEN_FILE` | 只读 API Token 文件（与密码二选一） |
| `IMAGEFIND_LIVE_OUTPUT` | 产物目录 |

- 凭据**只存在于运行环境**，不写入仓库、不写入报告、不写入截图、不写入 JSON。
- 登录一次生成 `storageState`（含 90 天 cookie，`Max-Age 7776000`），存**仓库外**临时目录，全部用例复用。
- 收到 401 时自动重登并重试一次。

### 4.2 资产布局（不修改仓库任何源码）

不重新编译。脚本注入已部署的线上页面。资产放仓库外：
`%TEMP%\imagefind-ui-audit-<runId>\`，其中
`runId = imagefind-e2e-<yyyyMMdd-HHmm>-<4位随机>`
（满足 `scripts/live-cleanup.py:31-32` 要求的前缀约束，同时作为写入对象命名前缀）

```
<runDir>/
  artifacts/auth/storage-state.json     # 仓库外，复用会话
  artifacts/shots/<view>/<page>.png     # 截图（全部遮罩生效）
  artifacts/report.json                 # 几何量测 + 页内检测
  artifacts/network.json                # 请求失败 / HTTP>=400 / console error / pageerror
  artifacts/measure.json                # 字体、对比度、图标、触控目标采样
  artifacts/mask-guard.json             # 每批次 mask_covers 断言记录
  artifacts/baseline.json / after.json  # 运行前后快照与比对
  scripts/lib/auth.mjs                  # storageState 生成
  scripts/lib/guard.mjs                 # §0 红线守卫（选择器黑名单 + 断言）
  scripts/lib/audit.mjs                 # 逐视口审计引擎
  scripts/lib/probe.mjs                 # 定位 / 尺寸 / 对比度 / 字号探针
  scripts/run-audit.mjs                 # 基线与几何审计（P3）
  scripts/run-interactions.mjs          # hover / 键盘 / 焦点 / 触摸 / 缩放（P4-P5）
  scripts/run-errors.mjs                # 错误注入（P5）
  scripts/snapshot.mjs                  # 快照与比对（P1 / P7）
```

**复用与不复用**：引擎结构参考 [smoke-live-ui.mjs](../../scripts/smoke-live-ui.mjs)（登录 → 逐视口 → 逐页面 → 几何 → 截图 → 汇总），但**不复用其页面映射**。该脚本 [第 33-35 行](../../scripts/smoke-live-ui.mjs#L33-L35) 的导航序号已过期：

| 页面 | 脚本现值（过期） | 当前正确值 |
|---|---|---|
| 任务中心 | 无 | `.nav-item-6` |
| 分类与标签 | `.nav-item-6` | `.nav-item-7` |
| 演员与人物 | `.nav-item-7` | `.nav-item-8` |
| 设置 | `.nav-item-8` | `.nav-item-9` |

且 `.mobile-more-item` / `.mobile-more-button` 选择器已改名。该脚本会在「`main .page` 可见」的等待中静默通过，却截下错误页面。新引擎以 [App.tsx 导航渲染](../../frontend/src/App.tsx#L1884) 与 [ui.spec.ts 的 `openAuditPage`](../../frontend/tests/ui.spec.ts#L219-L238) 为准，并把「导航映射正确」本身作为前置自检（RG-03）。

### 4.3 数据安全流程

1. **快照（P1）**：采集 `status` / `sources` / `home.video_count` / `videos?limit=1000` 的 `id + status + updated_at` 摘要 / `collections` / `tag-groups` / `actors` / `people.count` / `uploads.count` / `jobs.total` / `trash` / `preferences` / `system/resources.manual_pause` → `baseline.json`（脱敏）。
2. **只读原则**：除 §7.8 外，任何用例不得触发 POST / PATCH / PUT / DELETE。
3. **写入隔离**：只在 `runId` 命名的合集、分组、标签、上传标题上操作。
4. **清理（P7）**：`python scripts/live-cleanup.py --base-url <url> --prefix <runId> --report <path>`。名称不带 `runId` 前缀的一律视为真实数据，**禁止清理**。
5. **恢复偏好**：`home_video_columns`、`theme` 逐个还原；`mask_covers` 与 `autoplay` 不动。
6. **比对**：`snapshot.mjs --compare` 逐字段对比 `baseline.json` 与 `after.json`；非空差异视为**流程缺陷**，必须解释。

### 4.4 证据规范

| 证据 | 要求 |
|---|---|
| 截图 | 全页或视口截图，明确路径 `shots/<view>/<page>.png`；含封面时附遮罩断言通过记录 |
| 几何 | `{documentScrollWidth, innerWidth, contentScrollWidth, contentClientWidth, scrollHeight, rects}` |
| 量测 | `{selector, fontSize, contrast, rect, ariaLabel, role}` |
| 网络 | `{method, status, path, resourceType, failure}` 与 `console error` / `pageerror` |
| 缺陷 | ID + 级别 + 复现步骤 + 期望 / 实际 + 证据路径 + 疑似代码位置 |

---

## 5. 用例规格

ID 规则 `<域>-<序号>`。域：`VI` 视觉、`IN` 交互、`LA` 布局响应式、`AD` 适用性、`ER` 错误路径、`PR` 产品、`RG` 回归、`DS` 数据安全。
**优先级**：P1 必须执行 / P2 应当执行 / P3 可选。

### 5.1 视觉 / UI（VI）

| ID | 用例 | 前置 | 步骤 | 判定标准 | 优先级 |
|---|---|---|---|---|---|
| VI-01 | 全页面基线与几何审计 | P0 通过 | 11 页 × 13 视口 × 浅/深，逐页登录后导航、等字体就绪、测几何、截图 | 产物完整；每张含封面图附遮罩断言通过 | P1 |
| VI-02 | 字体一致性 | 同上 | 采样各页文本实际 `font-family` / `font-weight` / `line-height` | 同语义层级跨页一致 | P2 |
| VI-03 | 字号阶梯 | 同上 | 采集所有可见文本 `font-size` | 关键信息 ≥ 11px；无 < 10px 功能文字；同层级无跨页漂移 | P1 |
| VI-04 | 颜色 token 合规 | 同上 | 采样主按钮 / 正文 / 边框，比对 `:root` token | 无硬编码漂移色、无 token 外颜色 | P2 |
| VI-05 | 深浅主题对照 | 同上 | 双主题同页对照 | 无白底白字、无对比度逆转、遮罩与阴影正常 | P1 |
| VI-06 | WCAG AA 对比度 | 同上 | 计算功能文字与背景对比度 | 正文 ≥ 4.5:1、大字号 ≥ 3:1；列出全部违规元素与选择器 | P1 |
| VI-07 | 图标尺度与不压缩 | 同上 | 采集 `svg` 尺寸 | 方形且落在 14 / 16 / 20 / 24 等既定尺度；无被 flex 压扁 | P2 |
| VI-08 | 封面占位三态 | 同上 | 用真实 `thumbnail_url = null` 的 8 条定位 | 「加载中 / 加载失败 / 暂无封面」三态可区分；无破图、无布局跳动 | P1 |
| VI-09 | 文本截断与溢出 | 同上 | 97 字符标题、长分组名、长路径、长错误文案 | 省略号或换行正常；无裁半个字、无内容被切除 | P1 |
| VI-10 | 空态呈现 | 同上 | 空合集（`video_count = 0`）、无标签分组、未命名人物 | 有明确文案与下一步操作；不出现空网格 | P1 |
| VI-11 | 加载态一致性 | 同上 | 人为延迟下观察各页加载表现 | 同资源类型样式一致（`.async-page` / `.async-update`） | P2 |
| VI-12 | 焦点可见性 | 同上 | Tab 遍历每页并截图 | 每个可聚焦元素有可见 `:focus-visible` 描边 | P1 |
| VI-13 | 自绘控件 | 同上 | 采集 checkbox / select / radio 计算样式 | `appearance:none` 生效；尺寸与描边一致；无原生外观混入 | P2 |
| VI-14 | 悬浮层对齐 | 同上 | 打开外观 / 通知 / 账户弹层与「更多」面板 | 边界在视口内、与触发按钮对齐、不被裁切 | P1 |
| VI-15 | 深色模式专项 | 同上 | 深色下逐页采集 | 文字 / 卡片 / 边框对比达标，无灰糊 | P1 |

### 5.2 交互（IN）

| ID | 用例 | 前置 | 步骤 | 判定标准 | 优先级 |
|---|---|---|---|---|---|
| IN-01 | **hover 专属交互全量核查** | 桌面视口 | 逐元素 `hover()`，比对前后 `getComputedStyle`。已知 hover 点：`.video-card .hover-play`、`.source-badge`、`.player-stage .player-back`、`.cell-thumb .row-select`、行 hover 背景、`.player-marker-dot`、`.collection-overview-card` | hover 前后确有样式变化；记录所有 hover-only 元素清单 | P1 |
| IN-02 | **hover 可发现性** | 390px | 触摸上下文下检查 hover 才出现的信息或操作 | 触摸设备必须有可达替代路径；**不得存在只能 hover 才能发现的功能** | P1 |
| IN-03 | **键盘可达性全量** | 桌面 | 仅用 Tab / Shift+Tab / Enter / Space / 方向键 / Esc 走完每条主流程 | 每步有可见焦点且能完成；记录 Tab 序异常、焦点跳变、焦点消失 | P1 |
| IN-04 | **焦点陷阱与归还** | 桌面 | 每个浮层：打开 → Tab 若干次 → Esc / 关闭 | 焦点不逃出浮层；关闭后回到触发元素；`document.activeElement !== body` | P1 |
| IN-05 | 浮层关闭语义 | 桌面 | 逐个浮层测 Esc / 点遮罩 / 点外部 / 再点触发按钮 | 行为符合该类型约定；记录不响应 Esc 或点击外部的浮层 | P1 |
| IN-06 | **`⌘K` / `Ctrl+K`** | 桌面 | 输入框外与内部各按一次 | 代码已核实 [App.tsx:1866](../../frontend/src/App.tsx#L1866)、[App.tsx:1888](../../frontend/src/App.tsx#L1888) 渲染 `<kbd>⌘ K</kbd>`，而 `src/` 内 `metaKey\|ctrlKey` **零命中** → 确认「承诺了不存在的快捷键」 | P1 |
| IN-07 | **上传区拖拽投放** | 桌面 | 向 `.drop-zone` 拖入文件 | 代码已核实 `onDrop\|onDragOver` 仅命中 [App.tsx:1215](../../frontend/src/App.tsx#L1215)、[App.tsx:1218](../../frontend/src/App.tsx#L1218)（合集行）→ 确认上传区与「拖放」视觉暗示不符 | P1 |
| IN-08 | **文件区目录导航** | 桌面 | 单击目录行 / 双击目录行 / 键盘 Enter | 代码已核实 [App.tsx:939](../../frontend/src/App.tsx#L939) 仅 `onDoubleClick` 且行不可聚焦 → 确认键盘与单击路径缺失 | P1 |
| IN-09 | **播放器键盘劫持** | 桌面 | 焦点落在「喜欢」等按钮后按空格 | [App.tsx:480](../../frontend/src/App.tsx#L480) 对非输入焦点 `preventDefault()` 拦截 Space / 方向键 / m / f → 确认切换播放而非激活按钮 | P1 |
| IN-10 | 播放器手势 | 触摸上下文 | 横向拖拽 / 纵向拖拽 / 长按 500ms / 双击左右 / 单击 | 横向改进度、纵向不改进度、长按 2×、双击 ±10s、单击切控件 | P1 |
| IN-11 | 倍速菜单关闭 | 桌面 | 打开后选值 / Esc / 点外部 | [App.tsx:601](../../frontend/src/App.tsx#L601) 与 [App.tsx:480](../../frontend/src/App.tsx#L480) 的 Esc 只关时间点与目录抽屉 → 确认无 Esc、无外部关闭 | P2 |
| IN-12 | **表格行菜单裁切** | 1024–1300px | 打开最后一行 `.row-more` | [styles.css:1313](../../frontend/src/styles.css#L1313) `.data-table{overflow:hidden}` 与 [styles.css:1442](../../frontend/src/styles.css#L1442) `.data-table>.transfer-list,.task-list{overflow:visible}` 规则竞争 → 实测是否被裁切 | P1 |
| IN-13 | 行菜单关闭语义 | 桌面 | 打开后 Esc / 点外部 | 代码已核实 [App.tsx:1044](../../frontend/src/App.tsx#L1044-L1045)、[App.tsx:1066](../../frontend/src/App.tsx#L1066) 无对应处理器 → 确认只能再点按钮关闭 | P2 |
| IN-14 | 通知与账户弹层关闭 | 桌面 | 打开后点空白区域 / Esc | 代码已核实只有外观弹层装了 pointerdown + Escape（[App.tsx:1742](../../frontend/src/App.tsx#L1742-L1748)）→ 确认 [App.tsx:1880](../../frontend/src/App.tsx#L1880)、[App.tsx:1881](../../frontend/src/App.tsx#L1881) 只能靠再点自身关闭 | P2 |
| IN-15 | **摘要与结果集一致性** | 上传中心 | 筛选后与翻页后各观察一次 | [App.tsx:996](../../frontend/src/App.tsx#L996) 禁用判断读 `uploads`（= 当前页 items），而选中集来自 `visibleUploads`（[App.tsx:966](../../frontend/src/App.tsx#L966)，选中在 [App.tsx:1031](../../frontend/src/App.tsx#L1031)）→ 验证批量重试 / 批量取消是否对屏外任务启用 | P1 |
| IN-16 | 失败任务动作语义 | 上传中心 | 观察失败行按钮 | `can_cancel` 对 `failed` 默认 true → 确认失败任务是否同时出现「重试」与「取消」 | P2 |
| IN-17 | **搜索请求时序** | 搜索页 | 快速连续切换 5 个识别 / 筛选条件 | [App.tsx:1827-1834](../../frontend/src/App.tsx#L1827-L1834) 无防抖、无请求序号守卫（对照上传页 [App.tsx:1710-1715](../../frontend/src/App.tsx#L1710-L1715) 的序号守卫）→ 最终结果必须对应最后一次操作 | P1 |
| IN-18 | 分页与游标 | 上传 / 任务 / 搜索 | 上传 285 条分页、任务 292 页、搜索加载更多 | 不重叠、不跳页、计数与总数一致 | P1 |
| IN-19 | 排序 / 筛选 / 视图切换 | 各列表页 | 各页排序、筛选、单列 / 双列切换 | 切换后状态保持、返回后恢复、无闪烁重置 | P2 |
| IN-20 | 危险操作确认 | 桌面 | 删除视频两步确认、回收站永久删除、取消上传、作废上传、清理缓存 | 确认文案清晰；「一并删除来源文件」与「仅移出媒体库」可区分 | P1 |
| IN-21 | 无确认危险操作评估 | 桌面 | 只观察不执行：批量替换全部标签（[App.tsx:804](../../frontend/src/App.tsx#L804)）、撤销 API Token（[App.tsx:1429](../../frontend/src/App.tsx#L1429)）、任务取消（[App.tsx:1598](../../frontend/src/App.tsx#L1598)）、移出影片（[App.tsx:1174](../../frontend/src/App.tsx#L1174)）、演员与人脸合并拆分（[App.tsx:1084](../../frontend/src/App.tsx#L1084)/[1094](../../frontend/src/App.tsx#L1094)/[1095](../../frontend/src/App.tsx#L1095)）、停用原生模式（[App.tsx:942](../../frontend/src/App.tsx#L942)）、改密码（[App.tsx:1106](../../frontend/src/App.tsx#L1106)） | 逐项评估是否应加确认（产品判定）。**「设为封面」按 M-4 禁测** | P2 |
| IN-22 | 表单校验与增量保存 | 桌面 | 备份密码、Token、来源配置、标签阈值 −1..1 | 边界可输入；错误提示中文可读；必填缺失不静默失败 | P1 |
| IN-23 | 单选冲突处理 | 分类与标签 | 单选分组内加第二个标签 | 有明确冲突提示与解决路径 | P2 |
| IN-24 | 长内容表单 | 桌面 | 97 字符标题 + 长描述 + 中英混排 | 输入 / 保存 / 回显 / 列表截断均正常 | P1 |
| IN-25 | 保存期间重复提交 | 桌面 | 快速双击保存按钮 | 进入 busy / disabled，不产生重复对象 | P2 |
| IN-26 | 浏览器前进后退 | 桌面 | 逐页 `goBack()` 与 `goForward()`；深链硬刷新 | 页面、滚动位置、来源状态正确恢复；深链可直达 | P1 |
| IN-27 | 浮层与历史 | 移动 | 打开每个浮层后按浏览器返回 | 行为一致；不出现「页面已退出但浮层残留」 | P2 |
| IN-28 | 移动端滚动锁 | 移动 | 打开「更多」面板 / 回收站 / 模态框后滚动 | 背景不滚动；关闭后滚动位置还原。注意 [styles.css:236](../../frontend/src/styles.css#L236) 的 `position:fixed` 无偏移量在 iOS / WebView 的回跳风险 | P1 |
| IN-29 | 集合拖拽排序 | 隔离合集 | 拖拽分组与影片重排 | 顺序生效、可撤销、触摸端可用 | P2 |
| IN-30 | hover 残留 | 触摸 | 触摸点击后检查 hover 样式 | 无 hover 残留导致的视觉卡死 | P2 |
| IN-31 | 「更多」面板 4 种关闭 | 移动 | 关闭按钮 / Esc / 点遮罩 / 下滑 70px | 全部生效；焦点归回「更多」按钮 | P1 |
| IN-32 | 空行与「加载更多」 | 各列表页 | 空合集、游标到底、任务空态 | 按钮消失或禁用；无重复请求 | P2 |

### 5.3 布局 / 响应式（LA）

| ID | 用例 | 前置 | 步骤 | 判定标准 | 优先级 |
|---|---|---|---|---|---|
| LA-01 | 全局横向溢出扫描 | P0 | 11 页 × 13 视口：`documentElement.scrollWidth ≤ innerWidth + 1` 且 `.content.scrollWidth ≤ clientWidth + 1` | 全部通过 | P1 |
| LA-02 | 关键断点专项 | P0 | 在 721 / 900 / 1020 / 1024 / 1100 / 1180 / 1300 / 1320 前后各 1px 取样（现有自动化只在 768 与 ≥1024 取样） | 无跳变、无内容裁切 | P1 |
| LA-03 | 顶栏 / 侧栏 / 底栏切换 | P0 | 720px 边界两侧 | 切换正确；顶栏仅首页可见；`.page-back` 仅 ≤720px 显示 | P1 |
| LA-04 | **二级页返回按钮存在性** | P0 | 390px 逐个二级页确认返回可见可点 | 重点：合集详情用 `.collection-preview-nav`（**无 `.page-back`**，[App.tsx:1244](../../frontend/src/App.tsx#L1244)）；搜索页属 `mobile-headerless` 非 `mobile-secondary`，需确认返回语义 | P1 |
| LA-05 | 二级页无底栏可达性 | P0 | ≤720px 进入 7 个二级页 | 每页有明确返回；不出现只能靠浏览器返回的死胡同（[styles.css:342](../../frontend/src/styles.css#L342) 隐藏 `.sidebar`） | P1 |
| LA-06 | 触摸目标尺寸 | 触摸上下文 | 量测所有可见 `button` / `[role=button]` / `a.icon-button` | ≥ 44×44；列出违规元素与尺寸 | P1 |
| LA-07 | 表格 → 卡片坍缩 | P0 | 900px（任务 / 上传表）、720px（资料库文件表）边界 | 切换正确；无半表格半卡片；列不被裁切。注意 `.file-table{min-width:650px}`（[styles.css:13](../../frontend/src/styles.css#L13)）在 721–900px 的裁切风险 | P1 |
| LA-08 | 320px 极窄 | P0 | 底栏 5 槽 + 播放器控件 + 上传筛选 | 无挤压破版、无出界 | P1 |
| LA-09 | 超宽屏 | P0 | 1920 / 2560：`.page`、`.player-page`、`.video-grid` | 不被无限拉伸；网格列数合理；≤1500px 容器约束生效 | P2 |
| LA-10 | 横屏手机 | P0 | 844×390 | 底栏不遮挡内容；播放器与「更多」面板高度合理 | P1 |
| LA-11 | 平板 768–1020 | P0 | 768 / 820 / 900 / 1020 | 侧栏折叠 / 展开、网格列数、设置分区正确 | P1 |
| LA-12 | 200% 缩放与 200% 文字 | P0 | 125 / 150 / 200% 各页 | 不横向溢出；控件可点；文字不被裁切 | P1 |
| LA-13 | 安全区与刘海 | P0 | 带 `env(safe-area-inset-*)` 模拟 | 固定元素不与安全区重叠 | P2 |
| LA-14 | 滚动容器与 sticky | P0 | `.settings-segments`、`.upload-selection-bar`、`.async-update`、`.collection-list` | 吸附位置正确；不与顶栏重叠 | P2 |
| LA-15 | 固定定位魔数核查 | P0 | 逐项量测 `.toast-host`、`.activity-popover`、`.appearance-popover`、播放器抽屉、`.player-marker-dot` | 13 个视口下均在视口内且不遮挡关键操作 | P1 |
| LA-16 | 集合深层嵌套 | 隔离合集 | 建 3 层结构（缩进 22px / 移动端 10px） | 名称与操作列不被挤爆；无横向溢出。注意 `.collection-overview-card p{height:38px}`（[styles.css:1137](../../frontend/src/styles.css#L1137)）与移动端 `31px`（[styles.css:581](../../frontend/src/styles.css#L581)）的裁切 | P2 |
| LA-17 | 大列表 | P0 | 合集 118 部、人物 3428、上传 285、任务 292 页 | 首屏渲染可接受；滚动不卡死；分页不丢行 | P2 |
| LA-18 | 网格列数与封面比例 | P0 | 首页 / 资料库 / 相关推荐 | 比例一致；竖 303 / 横 103 / 方 8 混排不破版 | P1 |
| LA-19 | 主题切换布局稳定性 | P0 | 浅 → 深 → 跟随系统 | 无抖动、无滚动位置丢失 | P2 |
| LA-20 | 侧栏折叠态 | P0 | `.desktop-sidebar-toggle` 在 1020px 附近 | 82px 折叠是否实际生效（[styles.css:18](../../frontend/src/styles.css#L18) 的 `--side:82px` 被 [styles.css:643](../../frontend/src/styles.css#L643) 的全局 `:root` 覆盖，声明顺序需实测） | P2 |

### 5.4 适用性 / 环境（AD）

| ID | 用例 | 步骤 | 判定标准 | 优先级 |
|---|---|---|---|---|
| AD-01 | 无障碍名称 | 扫描所有交互元素 | 无未命名按钮。已核实清单：文件行下载 / 重命名 / 回收（[App.tsx:939](../../frontend/src/App.tsx#L939)）、对话框关闭（[776](../../frontend/src/App.tsx#L776)/[813](../../frontend/src/App.tsx#L813)/[943](../../frontend/src/App.tsx#L943)/[1069](../../frontend/src/App.tsx#L1069)/[1086](../../frontend/src/App.tsx#L1086)/[1096](../../frontend/src/App.tsx#L1096)/[1259](../../frontend/src/App.tsx#L1259)）、Token 撤销（[App.tsx:1429](../../frontend/src/App.tsx#L1429)）、`title`-only 复制（[App.tsx:1423](../../frontend/src/App.tsx#L1423)） | P1 |
| AD-02 | 语义结构 | 标题层级、表格语义、`aria-hidden` | 无跳级标题；已核实表头 `aria-hidden="true"`（[App.tsx:1054](../../frontend/src/App.tsx#L1054)、[App.tsx:1642](../../frontend/src/App.tsx#L1642)）使列含义对辅助技术不可见；数据行为 `span` 无 table / grid 角色 | P1 |
| AD-03 | 嵌套交互元素 | 来源卡 `role=button`（[App.tsx:937](../../frontend/src/App.tsx#L937)）内含 3 个按钮 | 键盘焦点序混乱、屏幕阅读器语义冲突 | P2 |
| AD-04 | 减少动效 | `prefers-reduced-motion: reduce` 逐页 | 14 处媒体查询覆盖的动画全部停止（[styles.css](../../frontend/src/styles.css) 177 / 229 / 473 / 575 / 590 / 600 / 619 / 626 / 636 / 933 / 1166 / 1230 / 1270 / 1423） | P1 |
| AD-05 | 主题跟随系统 | 切换系统主题 | `html[data-theme]` 与调色板正确切换 | P1 |
| AD-06 | 窗口缩放 | 拖动窗口、`--imagefind-visual-height` 注入 | 100dvh 计算正确；无双滚动条 | P2 |
| AD-07 | 断网与恢复 | 断网操作后恢复 | 有明确错误与重试；恢复后自动拉取 | P1 |
| AD-08 | 弱网与慢响应 | 人为延迟 3s / 8s | 加载态可见可取消；不误报成功 | P2 |
| AD-09 | 长时会话 | 复用会话 2 小时 | 轮询与 SSE 不堆积；Tab 数稳定 | P2 |
| AD-10 | 多标签页并发 | 两标签页同时改偏好与主题 | 同步一致；登出后另一页行为明确 | P2 |
| AD-11 | 深链硬加载 | 直接粘贴二级页 URL | 正确还原滚动位置、合集模式、首页分区 | P1 |
| AD-12 | 大字号用户设置 | 浏览器最小字号 / 系统字体放大 | 不破版 | P2 |
| AD-13 | 中文输入法 | 组字期间触发提交 / 筛选 | 不误触发、不丢字 | P2 |
| AD-14 | 无障碍树抽查 | Chromium AX tree 检查 5 个代表页 | 关键流程可朗读；状态变化有 `aria-live` | P2 |
| AD-15 | 跨引擎 | Firefox / WebKit | **不覆盖**（见 §9） | — |

### 5.5 错误路径（ER）

| ID | 用例 | 步骤 | 判定标准 | 优先级 |
|---|---|---|---|---|
| ER-01 | 5xx 注入 | 拦截 `/api/v1/**` 返回 500，遍历 10 个页面 | 每页有可读错误 + 重试；不白屏、不静默 | P1 |
| ER-02 | 401 注入 | 会话失效后操作 | 直接模式行为明确（提示重新登录）；不无限重试 | P1 |
| ER-03 | 超时 / 中断 | `route.abort()` 关键接口 | 提示可读、可重试、不卡加载态 | P1 |
| ER-04 | 部分数据缺失 | 用真实缺失数据（`duration_ms=null` 8、`thumbnail_url=null` 8、`codec=null`、空合集） | 不渲染为 `0:00` / `NaN` / `undefined`；占位合理 | P1 |
| ER-05 | 畸形响应 | 返回不完整 JSON | 不崩溃；有降级 | P2 |
| ER-06 | 并发冲突 | 两标签页同时改同一偏好 | 最终一致或明确冲突提示 | P2 |

### 5.6 产品合理性评审（PR）

人工结合截图评审，不转自动化。每条结论需附证据与建议。

| ID | 评审点 | 已有线索 |
|---|---|---|
| PR-01 | 首页第一承诺 | 首页以普通网格 + 原始文件名 + 大量同行封面开场；「找到某一刻」被压成小标签 |
| PR-02 | 搜索负担 | 一次展示 5 种识别模式 + 6 个次级筛选；移动端依赖无提示横滑 |
| PR-03 | 命名一致性 | 「上传中心 / 传输中心 / 上传」三套说法并存（[App.tsx:1051](../../frontend/src/App.tsx#L1051) 标题为「上传中心」，类名 `.transfer-center` 与部分文案仍称「传输中心」） |
| PR-04 | 危险操作可撤销性 | IN-21 清单；永久删除不可撤销 |
| PR-05 | 技术概念外露 | WebDAV / AList / rclone / aria2 / 模型路径 / `md5` 后缀名直接呈现给用户 |
| PR-06 | 状态可见性 | 后台任务已暂停，首页与任务中心是否让用户清楚「为什么没进展」 |
| PR-07 | 移动端一级导航 | 5 槽底栏中「更多」承载 7 项；二级页完全无底栏，层级成本偏高 |
| PR-08 | 空态 | 空合集与未命名人物（3428 个）是否给出下一步 |
| PR-09 | 完成后的下一步 | 上传完成后是否引导到「查看影片 / 进入合集 / 继续上传」 |
| PR-10 | 隐私承诺兑现 | 封面遮罩最需快捷可达，检验其入口层级（**只读观察，不点击**，见 §0） |
| PR-11 | 信息密度 | 设置 5 分区中单页控制项数量是否超一次认知负荷 |
| PR-12 | 术语一致性 | 中文界面中的英文 eyebrow（`AI SEARCH` / `SYSTEM` / `ADMIN PROFILE`） |
| PR-13 | 真实媒体形态适配 | 竖 303 / 横 103 / 方 8、40 种宽度 —— 封面、播放器、相关推荐的适配策略是否合理 |
| PR-14 | 命名噪声 | `xxx.mp4.<md5>.mp4.<md5>.mp4` 是否应默认清洗显示 |
| PR-15 | 反馈与等待 | 长操作（补齐索引、扫描、备份）的进度与耗时预期是否诚实 |
| PR-16 | 快捷键承诺 | 顶栏与首页都宣传 `⌘K`（[App.tsx:1866](../../frontend/src/App.tsx#L1866)、[App.tsx:1888](../../frontend/src/App.tsx#L1888)）却无实现 |
| PR-17 | 交互暗示与实现不符 | 上传区画成拖放区但无拖放（[App.tsx:752](../../frontend/src/App.tsx#L752)、[styles.css:14](../../frontend/src/styles.css#L14)） |

### 5.7 回归与资产（RG）

| ID | 用例 | 说明 | 优先级 |
|---|---|---|---|
| RG-01 | `npm run test:ui` | 63 个 mock 用例。**只在本地 Vite 跑，禁止指向线上**（appearance 用例会 `PATCH {mask_covers:true}`，见 M-6）。Windows 缺 `fonts-noto-cjk` 且快照后缀为 `-linux`，标注为环境受限 | P2 |
| RG-02 | `npm run test:ui:fnos` | 需 `IMAGEFIND_FNOS_BASE_URL` + `IMAGEFIND_FNOS_STORAGE_STATE`（仓库外）；写入用例仍需隔离来源 | P2 |
| RG-03 | **修复 `scripts/smoke-live-ui.mjs` 导航映射** | [第 33-35 行](../../scripts/smoke-live-ui.mjs#L33-L35) 序号过期且选择器改名，会在「页面可见」等待中静默通过却截错页 | P1 |
| RG-04 | 把 `npm run test:ui` 纳入 CI | [Jenkinsfile:96-113](../../Jenkinsfile#L96-L113) 目前只跑 ruff + 4 个 pytest 文件 + `npm ci/lint/build`，无 UI 门禁；20 / 23 个 pytest 文件也无门禁 | P2 |
| RG-05 | 视觉基线补全 | 19 个 `-linux` 基线未覆盖任务中心 / 回收站 / 备份 / 存储 / 资源 / WebDAV / 上传选择器 / 合集管理 / 搜索结果 | P3 |

### 5.8 数据安全（DS）

| ID | 用例 | 说明 | 优先级 |
|---|---|---|---|
| DS-01 | 运行前快照 | §4.3 步骤 1 | P1 |
| DS-02 | 运行后比对 | 逐字段比对；差异必须解释 | P1 |
| DS-03 | 隔离写入验证 | 仅 `runId` 命名的合集 / 标签 / 上传标题；验证后清理 | P2 |
| DS-04 | 清理前缀校验 | `imagefind-e2e-` ≥12 字符，满足 [live-cleanup.py:31-32](../../scripts/live-cleanup.py#L31-L32) | P1 |
| DS-05 | 凭据不落盘 | 报告 / 截图 / JSON 不含密码、Token、会话 cookie、恢复密钥 | P1 |
| DS-06 | 后台队列不恢复 | 全程 `manual_pause = true`；若发现自动恢复立即停止并上报 | P1 |
| DS-07 | **遮罩守卫记录** | `mask-guard.json` 记录每批次断言，附在报告 | P1 |

---

## 6. 覆盖矩阵（页面 × 测试域）

`●` 完整执行　`○` 抽样　`—` 不适用

| 页面 | VI | IN | LA | AD | ER | PR |
|---|---|---|---|---|---|---|
| 首页 | ● | ● | ● | ● | ● | ● |
| 搜索 | ● | ● | ● | ● | ● | ● |
| 资料库 | ● | ● | ● | ● | ● | ● |
| 合集（列表 / 详情 / 管理） | ● | ● | ● | ● | ● | ● |
| 上传中心（记录 / 下载） | ● | ● | ● | ● | ● | ● |
| 任务中心 | ● | ○ | ● | ● | ● | ● |
| 分类与标签 | ● | ● | ● | ● | ● | ● |
| 演员与人物 | ● | ○ | ● | ● | ○ | ● |
| 个人中心 | ● | ● | ● | ● | ● | ● |
| 设置（5 分区） | ● | ● | ● | ● | ● | ● |
| 播放器 | ● | ● | ● | ○ | ● | ● |
| 登录 / 首启 | ○ | ○ | ○ | ○ | ● | ○ |

**说明**：任务中心与演员人物的 IN 取 `○` —— 任务处于人工暂停态，运行中交互不可复现；演员为 0、人物 3428 但均为未命名，编辑器交互风险低，抽样覆盖。

---

## 7. 执行流程

| 阶段 | 内容 | 产出 | 阻塞点 |
|---|---|---|---|
| P0 准备 | 确认可达；登录；生成仓库外 `storageState`；**断言 `mask_covers = true`（G-1）** | 环境记录 | 网络 / 凭据 / 遮罩断言失败 |
| P1 快照 | `snapshot.mjs` 采集 `baseline.json` | 状态基线 | 必须完成，否则禁止执行写入类用例 |
| P2 构建 | 生成运行目录与 7 个脚本；做 1 视口冒烟（登录 + 截图 + 几何 + 遮罩断言 + 导航自检 RG-03 验证） | 冒烟通过 | 脚本自检失败 |
| P3 基线审计 | VI-01 全量截图 + 几何量测 + VI-02…VI-15 | 约 286 张截图 + `report.json` + `measure.json` | — |
| P4 快速筛查 | LA-01 / LA-03 / LA-04 / LA-06 + IN-06 / IN-07 / IN-08 / IN-09 / IN-12 / IN-15 / IN-17 | 首批异常清单 | 若发现 P0 / P1 先出中间简报 |
| P5 全量执行 | IN-01…IN-32、LA-02/05/07…20、AD-01…14、ER-01…06、PR-01…17 | 全部证据 | 依 P4 结果决定深度 |
| P6 隔离写入 | DS-03 + IN-29（仅 `runId` 命名对象） | 验证记录 | 建不出隔离对象则退回纯只读并记为受限 |
| P7 恢复清理 | 还原偏好 → `live-cleanup.py --prefix <runId>` → `after.json` 比对 → **遮罩终检 G-4** | 还原报告 | 比对非空即视为流程缺陷 |
| P8 报告 | 缺陷清单 + 覆盖结论 + 产品评审 + 复现步骤 | 交付物 | — |
| P9（可选） | 修复后重跑受影响用例 | 复测记录 | 需先有修复 |

**执行编排**：P3 / P4 / P5 的证据采集按视口分批执行，**每个视口独立进程**（规避 Chromium 全页截图的内存累积）。缺陷判定、去重、分级与报告撰写在单一上下文内完成。

---

## 8. 缺陷分级与准出

| 级别 | 定义 | 示例 |
|---|---|---|
| **P0 阻塞** | 线上不可用、数据丢失风险、越权或隐私泄漏 | 危险操作无确认即删源文件；**遮罩被意外关闭**；会话泄漏 |
| **P1 严重** | 主要功能在真实环境下不可用或误导 | 表格行菜单被裁无法操作；键盘被劫持导致按钮无法激活；筛选后提交错误结果集 |
| **P2 中等** | 明显影响体验但有替代路径 | `⌘K` 无效；触控目标 < 44px；对比度未达 AA |
| **P3 轻微** | 视觉 / 间距 / 文案不一致 | 图标尺度漂移；英文 eyebrow 混排 |
| **P4 优化** | 产品建议 | 首页信息层级、搜索筛选负担、命名体系统一 |

**准出条件**
1. §6 覆盖矩阵内用例执行完毕，每例附证据。
2. **P0 = 0、P1 = 0**；P2 有明确修复方案与优先级；P3 / P4 已登记。
3. 覆盖矩阵无空缺，例外已在 §9 显式说明。
4. `baseline.json` 与 `after.json` 比对通过，无遗留测试对象。
5. **`mask_covers` 全程为 `true`，`mask-guard.json` 全部通过。**

---

## 9. 未覆盖项与受限项

| 项 | 类型 | 影响 | 原因 |
|---|---|---|---|
| Firefox / WebKit / iOS Safari / Android WebView | 未覆盖 | 跨引擎渲染与 API 差异不可知 | 本机仅 Chromium，需额外下载浏览器 |
| 上传、删除、移动、回收站、备份恢复、改密码、撤销 Token、删除来源、集合解散 | 受限 | 写入链路仅验到「确认框即取消」与隔离对象 | 作用于真实库 |
| 任务中心运行态、模型安装、索引补齐、来源扫描 | 受限 | 任务动态变化不可验证 | `manual_pause = true`，不恢复队列 |
| 打印样式、RTL / 第二语言、数字与日期本地化 | 未覆盖 | — | 产品无此需求 |
| 性能压测与并发压力 | 未覆盖 | 性能结论仅为观察值 | 独立专项 |
| GB 级真实上传 | 未覆盖 | 大文件链路未验 | 带宽与暂存配额风险 |
| Windows 下 `npm run test:ui` 快照比对 | 受限 | 63 个 mock 用例在本机无法通过 | 缺 `fonts-noto-cjk`，快照后缀为 `-linux` |
| 圆角 / 阴影等纯视觉细节的像素级回归 | 受限 | 无 0.5.49 视觉基线 | 现有 19 个基线未覆盖全部页面，且为 Linux 专用 |

---

## 10. 风险与应对

| 风险 | 影响 | 应对 |
|---|---|---|
| 真实库副作用 | 414 部媒体与人工整理数据 | 只读为主；写入隔离；前后快照比对 |
| **隐私遮罩被误改** | 隐私内容暴露 | §0 全部规则；脚本层硬编码禁止；每批次断言 G-2；事故自动恢复 |
| 凭据泄漏 | 密码 / Token 出现在产物 | 只注入环境变量；产物脱敏；`storageState` 置仓库外 |
| 6 个月长会话中途失效 | 测试中断 | 401 自愈重登并重试一次 |
| 网络经 WireGuard | 远程媒体加载偏慢，易误判为性能缺陷 | 记录基线 RTT（58–65 ms）；性能结论只与库内基线比较 |
| 截图内存累积 | 低内存主机崩溃 | 每视口独立进程；上传中心不做全页截图 |
| 3428 个人物聚类 | 该页渲染压力大 | 抽样 + 分页观察，不逐条遍历 |
| Playwright 版本与线上 DOM 漂移 | 选择器失效 | 前置自检 RG-03；选择器集中维护在 `lib/audit.mjs` |

---

## 11. 交付物

| 交付物 | 内容 |
|---|---|
| 本文档 | 覆盖范围、用例规格、执行流程、覆盖矩阵、分级与准出 |
| `artifacts/shots/`（仓库外） | 约 286 张截图，全部遮罩生效 |
| `artifacts/report.json` / `measure.json` / `network.json` | 几何量测、字体与对比度、图标与触控目标、网络与控制台异常 |
| `artifacts/mask-guard.json` | 每批次 `mask_covers` 断言记录 |
| `artifacts/baseline.json` / `after.json` | 运行前后状态快照与比对结果 |
| 测试报告 | 执行摘要、缺陷清单（ID / 级别 / 复现 / 期望实际 / 证据 / 疑似代码位置）、覆盖结论、未覆盖项 |
| 产品合理性评审 | PR-01…PR-17 逐条结论，每条含证据与建议 |
| 可复用脚本（仓库外） | `auth` / `guard` / `snapshot` / `probe` / `audit` / `run-audit` / `run-interactions` / `run-errors` |

---

## 12. 附录

### 12.1 关键选择器与映射（执行时以此为准）

| 页面 | 桌面选择器 | 移动入口 | 标题断言 |
|---|---|---|---|
| 首页 | `.nav-item-1` | 底栏 1 / `.brand` | 最近新增 |
| 搜索 | `.nav-item-2` | 底栏 2 | 搜索你的媒体库 |
| 资料库 | `.nav-item-3` | 更多「资料库」 | 媒体资料库 |
| 合集 | `.nav-item-4` | 更多「合集」 | 合集 |
| 上传中心 | `.sidebar nav > .upload-status` | 底栏中央 / 更多「上传中心」 | 上传中心 |
| 任务中心 | `.nav-item-6` | 更多「任务中心」 | 任务中心 |
| 分类与标签 | `.nav-item-7` | 更多「分类与标签」 | 分类与标签 |
| 演员与人物 | `.nav-item-8` | 更多「演员与人物」 | 演员与人物 |
| 个人中心 | `.avatar` → `.account-popover` → 个人中心 | `.mobile-profile-button` | 个人中心 |
| 设置 | `.side-footer .nav-item-9` | 更多「设置」 | 设置 |
| 播放器 | 任意 `.video-card` | 任意 `.video-card` | `.player-stage` 可见 |

### 12.2 响应式断点参考（`frontend/src/styles.css`）

| 断点 | 处数 | 主要作用 |
|---|---|---|
| `max-width: 720px` | 45 | 移动外壳：底栏、顶栏仅首页、`.page-back` 显示、44px 触控、表格→卡片、对话框全屏 |
| `prefers-reduced-motion: reduce` | 14 | 关闭动画 / 微光 / 过渡 |
| `max-width: 390px` | 7 | 更紧内边距、小缩略图、4 列操作网格、隐藏 PiP |
| `max-width: 360px` | 6 | 最窄机：上传筛选单列、播放器 5×64px、合集概览单列 |
| `min-width: 721px` | 3 | 桌面专属 `.top-upload`、`columns-1` 双列 |
| `max-width: 1020px` | 3 | 紧凑侧栏意图、2 列网格、设置单列 |
| `max-width: 1300px` | 2 | 3 列网格、2 列来源、播放器布局 |
| `max-width: 1180px` | 1 | 播放器单列、隐藏侧栏面板 |
| `max-width: 1320px` | 1 | 任务 / 上传表列收缩与隐藏 |
| `max-width: 1100px & min-width: 721px` | 1 | 首页轨道 3 / 2 列 |
| `max-width: 1024px & min-width: 721px` | 1 | 合集预览 hero 210px |
| `max-width: 1020px & min-width: 721px` | 1 | 紧凑顶栏、隐藏 `⌘K` |
| `max-width: 900px` | 1 | 任务 / 上传表卡片化 |
| `max-width: 800px` | 1 | 备份列单列 |
| `max-width: 430px` | 1 | 2 列网格、占位符透明 |

### 12.3 执行命令模板

```bash
# P0 准备
export IMAGEFIND_LIVE_URL=http://192.168.5.100:8765
export IMAGEFIND_LIVE_PASSWORD='<从环境注入，勿写入文件>'
export IMAGEFIND_LIVE_OUTPUT="$RUNDIR/artifacts"

node "$RUNDIR/scripts/lib/auth.mjs"          # 生成 storageState（仓库外）
node "$RUNDIR/scripts/snapshot.mjs" --out "$IMAGEFIND_LIVE_OUTPUT/baseline.json"
node "$RUNDIR/scripts/run-audit.mjs"         # P2 冒烟 / P3 基线
node "$RUNDIR/scripts/run-interactions.mjs"  # P4 / P5
node "$RUNDIR/scripts/run-errors.mjs"        # P5

# P7 恢复清理（前缀必须是运行 ID）
python3 scripts/live-cleanup.py \
  --base-url "$IMAGEFIND_LIVE_URL" \
  --password "$IMAGEFIND_LIVE_PASSWORD" \
  --prefix "$RUNDIR_PREFIX" \
  --report "$IMAGEFIND_LIVE_OUTPUT/cleanup.json"
node "$RUNDIR/scripts/snapshot.mjs" --compare "$IMAGEFIND_LIVE_OUTPUT/baseline.json" \
  --out "$IMAGEFIND_LIVE_OUTPUT/after.json"
```

> 所有脚本必须导入 `lib/guard.mjs`；未导入 guard 的脚本禁止对线上地址运行。
