# 传输中心与任务中心：重做说明（移动原型）

本文件记录 `mobile-app-prototype/` 中传输中心与任务中心的五轮重做：第一轮建立信息层级与状态矩阵，第二轮按用户反馈压缩顶部并把行收敛成三件事，第三轮去掉了与顶部分段重复的状态分组、并把屏幕上的每个计数改成从正在渲染的列表现算，第四轮把行改成**列结构的记录表**（与 Web 端上传中心同一套字段）并落实**「状态只出现在状态列」**这条硬规则，第五轮落实**通道边界**：上传中心 = 用户发起的传输（上传记录 + 后台下载），任务中心 = 非传输类后台任务（AI 识别 + 来源扫描）。哪些能力还需要后端支持、原型元素与生产 Flutter 代码的对应关系也在这里。原型本身仍是纯离线 Mock，不访问任何真实服务。

---

## 0. 第五轮（通道边界：上传中心 vs 任务中心）

### 0.1 后端四条通道，界面只有两条

`backend/imagefind/jobs.py:32` 的通道是 `ai / transfer / download / scan`。界面按「用户发起的传输 vs 非传输类后台任务」重新划分：

| 通道 | 归属 | 界面表现 |
| --- | --- | --- |
| `ai` AI 识别 | 任务中心 | 通道分段 + 资源条卡 + 行 |
| `scan` 来源扫描 | 任务中心 | 通道分段 + 资源条卡 + 行 |
| `transfer` 上传转存 | **上传中心** | 任务中心只在它占用资源时给一条点名提示，不复制任务行 |
| `download` 后台下载 | **上传中心** | 同上 |

### 0.2 逐文件改动

| 文件 | 位置 | 改动 |
| --- | --- | --- |
| `data.js` | `:358-364` | `jobLanes` 由 5 项（全部/AI 识别/上传转存/后台下载/来源扫描）减到 **3 项**（全部/AI 识别/来源扫描）；`JOB_LANE_LABELS` 保留四条通道的标签（详情弹层与提示要写出 `上传转存`/`后台下载`） |
| `data.js` | `:351-356` | `laneStatus`（`/system/resources` 镜像）**保留四条通道**——任务中心要用它判断非自有通道是否在占用资源；顺带修掉一处不一致：`ai.limit = 1` 但 `running = 2` |
| `data.js` | `:307` | `j103`（生成标签建议）由 `running` 改为 `queued`（它本来带着 `pause_reason`，`queued + pause_reason` 才是 `资源等待`）——这样 AI 通道真的是单并发（1 运行 / 2 排队），与 `limit` 一致 |
| `data.js` | `:303-304` | 注释写明 `transfer` / `download` 的任务是**边界负例**，保留不删 |
| `app.js` | `:1255-1272` | 新增 `OWNED_JOB_LANES = ["ai","scan"]` / `EXTERNAL_JOB_LANES`；`ownedJobs()` 是任务中心唯一的入口列表；`jobsForQuery()` 只筛自有通道 |
| `app.js` | `:88` | `selectedJobLane` 收敛到 `["all","ai","scan"]`，旧会话里的 `transfer`/`download` 落回 `全部` |
| `app.js` | `:1290-1330` | `laneCounts` / `laneRunningCount` / `laneQueuedCount` 只遍历自有通道；新增 `externalLanePressure()`（口径 = `jobLaneStatus` 的 `running/paused/pressure_reason`） |
| `app.js` | `:1302-1345` | `laneStrip()` 只画 **2 张卡**，并渲染同行的边界链接 `.lane-note`：非自有通道忙时点名（`上传转存、后台下载占用资源`）并指向 `route=transfers`，否则显示常态边界说明 `上传与下载在上传中心`；展开面板里加一句 `AI 识别与来源扫描各自单并发；前台访问优先，上传与下载的进度在上传中心。` |
| `app.js` | `:887-891` | `pipelineLink()` 文案改为 `AI 识别与来源扫描的进度在任务中心`（仍然是同一个 `data-route="tasks"`、同样的 44/48 目标和一行小字样式） |
| `app.js` | `:960-964` | 任务中心空态文案改为两条自有通道 + 「上传与下载的进度在上传中心」；`重试全部失败 (N)` 的数字来自自有列表 |
| `app.js` | `:1457-1460` / `:1478-1487` / `:1553` | 工作台与「我的」里的任务计数改为 `ownedJobs()` 口径 |
| `app.js` | `:716-722` / `:1340` | 行上新增 `data-lane`（任务行必带），边界可被机械扫描 |
| `app.js` | `:960-964` | **顺带修掉一个洞**：下载视图原来 `statusSegmentItems(...).slice(0,3)` 把 `失败` 切掉了，失败的下载无法单独查看；现在与上传同形（6 段） |
| `styles.css` | `:1250-1290` | 新增 `.lane-row`（资源条 + 边界链接共用一行）、`.lane-note`（44/48 目标的一行链接，忙时用警示色）、`.lane-reasons-note`；`.lane-cards` 改为 `auto-fit`；资源条自身外边距移到 `.lane-row` |
| `styles.css` | `:1561` / `:1568` | 平板限宽从 `.lane-strip` 移到 `.lane-row`（`margin-inline: auto` 会取消 grid 拉伸，导致资源条缩成 71px） |
| `audit.cjs` | 新增 `tasks-lane-boundary` | 通道分段恰好 3 项且 id 为 `all,ai,scan`；`data-lane` 行只能是 ai/scan；通道块字形只能是 `AI`/`扫描`；资源条恰好 2 张卡；让行提示点名了正在占用资源的通道、`data-route="transfers"`、高度 ≥44；把 `jobLaneStatus` 的非自有通道清零并重渲染后提示消失（反向条件）；静态扫描 `app.js` 断言旧文案 `转存、入库与下载的排队情况在任务中心` **不存在**、新文案存在 |
| `audit.cjs` | 新增 `transfers-own-both-lanes` | 上传中心视图分段恰好 `upload,download`；两个视图徽标 == 各自可触达行数；下载视图 6 个状态段都存在且 `open/active/waiting/paused/failed/done` 都有行；上传中心没有 `[data-job-lane]`；把那条交叉链接从文案里移除后，页面不再出现 `AI 识别`/`来源扫描` |
| `audit.cjs` | `tasks-lane-count-*` | 只遍历自有通道（原来是四条）；每个通道徽标 == 该通道可见的运行/排队行数，且这些行全部属于该通道 |
| `audit.cjs` | `tasks-filters` | 通道筛选改用 `AI 识别`，并断言筛选后剩余行全部是 `data-lane="ai"` |
| `audit.cjs` | `tasks-pagination` | 重写：默认数据下自有通道终态行 ≤10 ⇒ **没有分页器**（派生结果）；随后在运行期注入 26 条自有通道的行并重渲染，断言 `共 N 条`、`本页 10 条`、`另有 N-10 条在其他页`、`第 2 / 页` 都成立，且注入后的行仍然全部是自有通道 |
| `audit.cjs` | 结构常量 | `tasks-overview` 的 `laneCards` 期望由 4 改为 **2** |

### 0.3 验收数字（第五轮，边界改动后）

| 项 | 393×852 | 360×800 | 412×915 (Android) |
| --- | --- | --- | --- |
| 首行以上（上传中心） | 140 | 140 | 152 |
| 首行以上（任务中心） | 144 | 144 | 156 |
| 首行高度 | 112 / 112 | 110 / 110 | 120 / 120 |
| 首屏完整可见行 | 5 / 5 | 4 / 4 | 5 / 5 |
| 屏数 | 1.88 / 1.40 | 1.97 / 1.46 | 1.79 / 1.32 |
| 小于 44/48 的目标 | 0 | 0 | 0 |
| 通道资源行高度 | 44 | 44 | 48 |

通道资源行与让行提示**共用一个 44/48 行**，所以边界信息没有让任何一屏变高（任务中心改前改后都是 144px）。

---

## 1. 第四轮（列结构记录表 + 状态只在状态列）

### 0.1 列结构与字段集合（对齐 Web 端上传中心/任务中心）

| 列 | 上传 / 下载 | 任务 |
| --- | --- | --- |
| 缩略图 / 通道块 | 16:9；已入库用影片封面，其余用中性占位块 + 阶段序号 `①②③④` | 通道块 `AI` / `转存` / `下载` / `扫描` |
| 名称 + 副行 | 标题（单行）+ 说明：失败行 `失败在「阶段」· 原因`；进行中 `964 MB / 3.3 GB · 12.0 MB/s` | 任务名 + `error / pause_reason / message` |
| 状态 | 胶囊；进行中时胶囊下面 4px 进度条 + 短标签（`29%` / `62%` / `等待通道` / `进度未知` / `等待 AI`） | 同左（7 个允许状态词） |
| 目标 | 目标媒体库 | 关联影片（取不到 `—`） |
| 时间 | `创建` / `完成` + 相对时间（tabular-nums） | 同左 |
| 体积 / 尝试 | 体积 | 尝试次数 |
| 操作 | 上下文主按钮（**只有失败行**）+ 溢出（每行都有） | 同左 |

- **手机帧 = 卡片形态**（缩略图在左、名称/状态/元信息在右、操作固定右侧一列），**不渲染表头**；**宽帧 = 表格形态**（`@container (min-width: 880px)`，表头 + 网格行，`.row-main` / `.row-meta` 用 `display: contents` 升格为网格项，列与表头严格对齐）。两种形态是同一份 DOM。
- **空值一律 `—`**（`dash()`）：`d208`（文件丢失的下载）体积与文件数未知 → 两格都是 `—`；任务的关联影片取不到也是 `—`。
- **长文本收进状态列以外的地方**：状态列只放 ≤6 字的短标签（曾经把 `正在接收 · 29% · 964 MB / 3.3 GB · 12.0 MB/s` 整句塞进条形图旁边，结果在 320/360 帧上溢出并触发裁切断言）；体积/速率/阶段名的细节移到副行。

### 0.2 硬规则：状态只出现在状态列

- 删除 `.transfer-row.is-failed` 的 `inset 3px 0 0 var(--danger)` 左边条、`.is-done` 的行高特例、行上的任何状态类名（行现在只带 `data-priority`，没有样式含义）。
- 缩略图/通道占位块对**所有状态**使用同一个背景与描边（`--surface-2` + 1px `--line`），里面只放阶段序号或通道字形。
- 失败原因不再用危险色（`.row-sub` 四态同色），红色只出现在状态列的胶囊上。
- 通道块编码**通道**（另一条轴），不编码状态。
- 选中态（`selectionMode`）与 hover/pressed 反馈不属于状态，保留。

### 0.3 验收数字（第四轮）

| 项 | 值 |
| --- | --- |
| 首行以上（393 / 360） | 140 / 140（传输）、144 / 144（任务）；Android 412 为 152 / 156 |
| 首行高度 | 110–112（393）、110（360）、120–125（Android） |
| 首屏完整可见行 | 5（393）、4（360） |
| 屏数 | 1.88 / 1.89（393）、1.97 / 1.97（360） |
| 小于 44/48 的目标 | 0 |
| **状态 → 行背景 / 行阴影 / 占位块背景** | 四态（failed / active / waiting / done）计算值**完全相同**，变化项 `none` |
| 计数与可触达行数不一致处数 | 0 |

### 0.4 数据与审计的配套改动

- `data.js`：上传任务新增 `videoId`（已入库的挂影片封面）与 `updatedAt`（时间列显示「完成」）；新增 `d208`（`status: "missing"`、无体积/文件数）承载 `—` 约定；`normalizeUpload` 输出 `video_id` / `cover_art` / `updated_at`。
- `audit.cjs`：新增**状态不着色回归守卫** `stateStylingGuard()`——逐个状态段点击取样，比较 `background-color` / `background-image` / `box-shadow` / `outline` / 占位块背景与副行颜色，要求覆盖全部状态且完全一致（传输中心与任务中心各一份）；新增 `columnarRow` / `jobColumnarRows`（列与标签）、`statusOnlyInStatusCell`（状态芯片恰好一个且在状态列里，行上无状态类名）、`noEmptyMetaValues` / `downloadEmDashShown` / `jobEmDashForMissing`（空值必须是 `—`）、`statusNoteIsShort`（状态列标签 ≤6 字，防止再次溢出）、`downloadColumnsMatch`（下载视图列标签）；`receivingShowsBytes` / `phaseRowShowsStagePercent` / `downloadSpeedAndEta` 改为读副行；`doneRowsAreCompact` 改为「终态没有进度条也没有主按钮」；`.row-why` → `.row-sub`、`.transfer-row` → `.row-card`、`.is-failed`/`.is-done` → `[data-priority=…]`；裁切豁免表加入 `.row-sub / .row-title / .meta-value / .head-cell`。
- 侧栏/工作台的任务计数仍然是派生的（`jobGroupCounts()`），不回到 `data.js` 预算。

---

## 2. 第三轮（去分组 + 计数单一来源）

### 0.1 缺陷一：列表按状态分组，而顶部分段已经按状态筛选

`失败 / 进行中 / 等待 / 已结束` 表头把顶部分段说过的话又说了一遍，还额外带来三行折叠状态（`transferOpen` / `jobsOpen`）跨页面泄漏。**修法：整段删除。**

- `app.js`：删掉 `groupSection()` / `groupTotals()` / `renderGroupsWithTotals()` / `TRANSFER_GROUP_LABELS` / `JOB_GROUP_LABELS`；新增 `renderRowList(rows, rowFn)`（`app.js:762-770`），只渲染一条列表。
- `app.js`：新增 `rowElement(task, group, content)`，行上带 `data-priority`；三处行构造（`uploadRow` / `downloadRow` / `jobRow`）统一走它，排序因此变成可断言的事实，而不是靠表头宣告。
- 排序仍然显式：`orderRows()` 按 `失败 → 进行中 → 等待 → 已暂停 → 已结束` 拼行（`groupsForStatus()` 决定当前分段显示哪些组）。
- `styles.css`：`.transfer-group` / `.group-head` / `.group-body` / `.group-more` / `.group-name` / `.group-count` 全部删除，换成一条 `.row-list`（borders + radius + surface，内部行行相邻）；容器查询与平板规则同步改名。
- **保留**：通道资源条的 `toggle-lane-strip` 是另一种性质——它展开的是资源事实（并发上限、让行原因），不是状态分组，因此保留。

### 0.2 缺陷二：分段计数与列表内容互相矛盾

根因是「同一个数字有两个来源」。**修法：所有计数都从正在渲染的那个列表现算，并把跨页差额写出来。**

- `data.js`：**删除全部预计算计数**（`uploadCounts` / `downloadCounts` / `jobCounts` / `retryableFailedCount` / `scaleUploadCounts`）以及 `countGroups()` / `uploadGroup()` / `downloadGroup()` / `jobGroup()`（第二套分桶语义）。`data.js` 现在只提供原始任务数组。
- `app.js`：新增 `viewCountsText()`（读屏汇总）、`retryableFailedCount(list)`、`jobGroupCounts(list)`、`laneCounts(list)`；工作台与「我的」里的「失败 N」也改成运行时派生（原来读 `D.jobCounts.failed`，mock 操作后会变陈旧）。
- `app.js` `transferPager()`：改签名 `(page, action)`，页脚写 **`本页 10 条 · 共 109 条（另有 99 条在其他页）`**，并且给**确切数字**（不做 `99+` 收口）——页脚正是解释差额的地方。
- `app.js` `tasksScreen()`：`重试全部失败 (N)` 的 N 来自 `retryableFailedCount(laneJobs)`，`retryAllFailed()` 用**同一个** `filteredJobs()` 计算目标行，因此确认框里的数字必然等于按钮上的数字、也等于页面上的失败行数。
- `app.js` `jobsForQuery()` / `filteredJobs()` 拆分：通道徽标与通道资源条只用「关键字过滤后的池」，**不再受当前选中的通道影响**——这是审计抓出的真实 bug（选中 AI 之后其它通道显示 `0/0`）。
- 唯一有意保留的第二来源：通道的 `limit` / `pressure_reason` 来自 `/system/resources`（任务列表表达不了），文档与代码注释都写明了这条边界。

### 0.3 两处缺陷的验收数字

| 项 | 改前 | 改后 @393 | @360 |
| --- | --- | --- | --- |
| 首行以上（传输中心） | 164px | **140px** | 140px |
| 首行以上（任务中心） | 168px | **144px** | 144px |
| 屏数（传输 / 任务） | 1.60 / 1.61 | **1.54 / 1.55** | 1.58 / 1.59 |
| 首屏完整可见行 | 5 | 5 | 5 |
| **计数与可触达行数不一致的处数** | — | **0** | **0** |
| 小于 44/48 的触摸目标 | 0 | 0 | 0 |

计数一致性由两条独立路径保证：`audit.cjs` 的前向断言（含 `transfers-count-*` / `tasks-count-*` / `tasks-lane-count-*`），以及每次交付都要跑的临时测量脚本（对每个可见计数控件点进去数行数，两屏都必须报 0 处不一致）。

### 0.4 audit.cjs 的处理

- 删除基于分组结构的断言，换成**排序断言**：`orderedByPriority` / `failedBeforeNonFailed`（用 `data-priority` 读 DOM 顺序）、`doneExcludedFromDefault`、`noSectionHeaders`。
- 新增计数断言：`transfers-count-{open,active,waiting,failed,done}`、`tasks-count-{…}`、`tasks-lane-count-{ai,transfer,download,scan}`，以及三个汇总项。
- `retryAllMovesToWaiting` 里写死的 `8` 已删除，替换为派生比较：按钮数字 == 失败行数、确认后按钮归零、等待分段徽标 == 等待分段可触达的行数。
- `99+` 断言改为「徽标是 `99+` 且页脚的确切总数 > 99」。
- 失败判定改成通用规则：**所有不带 `smallTargets` 的 `transfers-` / `tasks-` 检查只要有一个字段为 false 就失败**，以后新增断言不会悄悄漏过。

---

## 3. 第二轮（压缩与收敛）改动清单

> 注意：本节记录的是第二轮的状态。其中「分组表头」相关条目已在第三轮**整体删除**（见第 0 节）：列表现在是扁平的，排序靠 `orderRows()` + `data-priority`。

### 0.1 先看数字（iPhone 393×852，行首以上的像素）

| 表面 | 改前 | 改后（393 / 360 / Android 412） | 说明 |
| --- | --- | --- | --- |
| 传输中心 · 首行以上 | **320px**（含分组表头 364px） | **164 / 164 / 176** | ≤180 达标 |
| 任务中心 · 首行以上 | **505–545px** | **168 / 168 / 180** | ≤180 达标 |
| 首行高度（失败行，信息最多） | 145–149px | 119 / 114 / 123 | `.row-max-failed` 152px 内 |
| 首屏完整可见行数 | 1–2 | **5 / 4 / 5** | ≥3 达标 |
| 文档高度（屏数） | 传输 2.4+ | **1.60 / 1.64 / 1.51** | ≤2 达标 |
| 图标尺寸集合 | 14/15/16/17/18/20/21/22/27/36 | **14 / 16 / 20 / 24** | 只有 4 档 |
| 小于 44/48 的触摸目标 | — | **0** | iOS 44、Android 48 实测 |

压缩全部来自**合并行**：视图分段 + 状态分段并排一行、两行工具条并成一行、25px 汇总行改为读屏实时区、通道 4 张卡从 175–215px 压成一行 44px（整条可点开展开）。

### 0.2 `app.js`

| 位置 | 改动 |
| --- | --- |
| `:47` `:53` `:55` | `transferStatus` / `downloadStatus` / `jobsStatus` 默认值改为 `"open"`；删除 `transferOpen` / `jobsOpen` / `transferStages`（折叠与行内展开状态整体删除） |
| `:84` | 新增 `pickSegment()`：旧会话里残留的 `"all"` / `"history"` 一律收敛到合法分段 id——否则会出现「一个 tablist 零个选中项」，审计的 tablist 规则会直接失败 |
| `:269` | 新增 `chip(label, tone, extra)` 与 `countChip()`：状态芯片、徽标、分组计数共用同一个原语 |
| `:585` | 新增 `statusSegmentItems()`：`未结束 / 进行中 / 等待 / 失败 / 已结束`，`未结束` 是默认段 |
| `:608` | 新增 `surfaceBar([...])`：把两个独立 tablist 放进同一行（同一个 tablist 里放两组选中项会破坏「恰好一个 aria-selected」） |
| `:684`–`:717` | 新增 `rowFacts` / `rowTap` / `rowFoot`：行 = 标题 + 状态 + 进度；`.row-tap` 是整行的点击目标（`role=button`、`tabindex=0`、`aria-label`），主操作按钮是它的兄弟节点，避免嵌套交互元素 |
| `:720` `:749` `:1260` | `uploadRow` / `downloadRow` / `jobRow` 重写：默认行只有三件事；失败行多一行 `失败在「阶段」· 原因`（单行截断）+ 主操作（`重试` / `重新入库` / `重新上传`）；已结束行压成一行且没有按钮 |
| `:763`–`:800` | `groupSection` / `groupTotals` / `renderGroupsWithTotals`：分组表头变成**非交互**标签 + 计数，没有 `aria-expanded`、没有展开/收起，翻页后表头照旧带上整组计数 |
| `:811` `:824` | `transferFilterBar` / `jobsFilterBar`：一行工具条（媒体库自绘下拉 + 搜索 + 图标动作） |
| `:833` `:839` | `pipelineLink` 降级成一行小字链接；`screenSummary` 把汇总变成 `.visually-hidden[role=status]` |
| `:870` | `transfersScreen`：视图分段与状态分段并排、按 `groupsForStatus()` 取分组、`.surface-bar` 统一承载 |
| `:946` `:973` `:1081` `:1099` `:1115` | `uploadDetailSheet` / `uploadFacts` / `downloadFacts` / `downloadDetailSheet` / `jobDetailSheet`：原操作弹层扩展成**详情弹层**，装下阶段明细、信任徽标、体积/速率/相对时间/目标媒体库与路径/任务编号/尝试次数/推理设备回退，以及全部操作（含新增 `从断点续传`、`查看影片`、`重新上传`，破坏性操作仍二次确认） |
| `:1224` `:1240` | `laneStrip`：4 张卡压成一行，整条是展开控件（`role=button` + `aria-expanded`），点开才给并发与让行原因 |
| `:1317` | `tasksScreen`：通道分段与状态分段并排一行、一行工具条、一条通道资源条、分组列表 + 分页 |
| `:1491`–`:1498` | 动作层：`upload-detail` / `download-detail` / `job-detail`（行点击）、`toggle-lane-strip`；删除 `toggle-transfer-group` / `toggle-jobs-group` / `transfer-stages`；`jobs-clear` / `transfer-clear` 回到 `open` 段 |
| 键盘 | `keydown` 现在对任意 `[role="button"][data-action]` 支持 Enter/Space（行本身可以键盘打开） |

### 0.3 `styles.css`

| 位置 | 改动 |
| --- | --- |
| `:46` | 密度 token：`--row-pad-y` `--row-pad-x` `--row-gap` `--row-max` `--row-max-failed` `--row-max-done` `--chip-h` `--r-chip` `--stack-gap` `--icon-14/16/20/24` |
| `:63` | `--control-h: var(--touch)` 定义在 `.device-frame` 上：自定义属性在声明处求值，写在 `:root` 会让 Android 永远停在 44（这正是审计一开始报 48dp 失败的原因） |
| `:79` | `.icon.xs/.sm/.lg` + 全部历史图标覆写收敛到 4 个 token；图标在 flex 行里 `flex: none` |
| `:204` | `.status-pill, .badge, .group-count` 合成**一个** chip 原语（显式 `display` / `min-height` / `line-height`），三种垂直节奏归一 |
| `:319` `:374` | `.selection-bar` 补 `flex-wrap: wrap`；播放器 `input[type=range]` 完整自绘轨道/滑块 + focus ring |
| `:403` `:957` | `.related-head`、`.search-origin > span` 的 `align-items: baseline` 改为 `center` |
| `:1170`–`:1210` | `.surface-bar` / `.filter-bar` / `.select-control`（`appearance:none` + 自绘箭头，深浅两套 data URI）/ `.search-control` / `.inline-link` / `.path-hint` |
| `:1254` | `.group-head`：非交互、`min-height: 24–28px`、sticky 偏移 `calc(var(--control-h) + 6px)` |
| `:1281`–`:1376` | `.transfer-row`（行高上限）/ `.row-tap`（min-height 44/48）/ `.row-facts`（光学居中）/ `.row-foot` / `.row-why`（单行截断）/ `.row-progress` / `.stage-list` / `.fact-list`（详情弹层事实清单） |
| `:1399` | `.lane-strip` / `.lane-cards`（4 列）/ `.lane-card` / `.lane-flag` / `.lane-reasons` |
| `:1472` `:1480` | `@container (max-width: 430px)` 与 `(max-width: 360px)`：只调 token 与栅格，不缩字号、不缩触摸目标；`.device-frame { container-type: inline-size }` 让断点跟随设备宽度，token 覆盖落在 `.app-viewport`（container 查询只能命中容器内部元素） |

### 0.4 `audit.cjs` / `index.html`

- 文本扫描从 `h1,h2,h3,p,span,b,small,label,button,input` 扩到包含 **`h4/h5/h6/strong/em/li/div`**：`div` 曾经是盲区（`font-size:11px` 的路径提示就藏在那里，现已改为 `.path-hint` + 12px）。
- 用例 42 → **44**：新增 `compact-360-transfers`（360×800）与 `compact-360-tasks-dark`；保留 320px 用例。
- 交互断言 15 → **18**，并把被这次重构推翻的断言重写而不是删除：`transfers-anatomy`（三事行 + 行高上限 + `.row-tap` ≥44 + 默认视图无终态 + 无折叠 UI）、`transfers-detail-sheet`（事实/徽标/4 阶段/全部操作）、`transfers-done-segment`（已结束段只有终态、压成一行、秒传徽标与 `查看影片` 在详情）、`tasks-detail-sheet`（事实 + 推理设备回退 + 取消在详情）、`tasks-lane-strip`（展开/收起）。
- 裁切规则补充豁免：**故意**单行截断的 `.row-why` / `.row-progress-label`，以及封面容器（`.poster` 等）——它们承载的是定位叠层而不是流式文本。

### 0.5 验收命令与结果

```text
node audit.cjs        → exit 0；cases=44 screenshots=44 errors=0 caseFails=0 flowChecks=18 flowFails=0
                        所有 flag 类别（overflowX / smallTargets / under12 / clippedText /
                        headingJumps / unnamed / tabLists / notchCollision / hostSymmetry / appVisible）均为 0
node --check app.js data.js audit.cjs → 全部 0
rg -n "转存中|入库中|等待服务器转存|已上传到 NAS|transcribe|speech|whisper" app.js data.js → 空
```

---

## 4. 第一轮：改动清单与原因

### 1.1 `data.js`

| 改动 | 原因 |
| --- | --- |
| 新增 `D.vocabulary`（`uploadPhase` / `devicePhase` / `stageLabels` / `jobStatus` / `jobLane` / `jobKind`） | 词汇只能有一份。原型的阶段词直接照抄后端 `uploads.py:26-38` 的 `UPLOAD_PHASE_LABELS`，任务词照抄 `jobs.py:19-33` 的通道划分与 `resources.py` 的让行语义；生产端 Flutter 里存在 `_uploadStatusLabel`（workbench_screens.dart:1615-1629）与 `_statusLabel`（:1699-1715）两份互相矛盾的映射，重做后不允许再出现第二份。 |
| `uploads`：23 条手写任务（原为 5 条 `transfers`），字段对齐 `uploads.py::_public` | 原来的行只有 `name/status/progress/size/speed`，无法表达阶段、徽标、目标媒体库与失败原因。现在每条含 `status`、`stage`、`stage_label`、`size_bytes`、`bytes_received`、`local_progress`、`remote_progress`、`source_id`、`relative_path`、`deduplicated`、`resume_mode`、`recovery_state`、`retry_count`、`next_retry_at`、`failure_stage`、`requires_reupload`、`can_cancel`、`can_retry`、`can_discard`、`stages[4]`。 |
| `buildStages()` 复刻 `uploads.py:142-172` 的 `step_state` 与 4 阶段构造 | 阶段状态与进度必须与后端一致，否则原型会教给实现者错误的阶段语义。 |
| `normalizeUpload()` 复刻 `uploads.py:174-177` 的 `can_cancel` / `can_retry` / `requires_reupload` | 行内动作的可用性来自后端契约，不是前端猜测。 |
| 新增 `scaleUploads()`（128 条、109 条失败） | 演示 `99+` 徽标与多页分页（`transfer-scale` 场景）。 |
| 新增 `downloads`（7 条，`kind` = http / magnet / torrent） | 下载视图需要类型徽标、速度、ETA、文件数与创建时间。 |
| `jobs`：5 条 → 28 条，覆盖 4 通道 × 全部状态，并带 `pause_reason`、`attempts`、`inference_diagnostics`、`resource_wait`、`retryable` | 任务中心需要通道分段、资源等待/让行、尝试次数、推理设备回退与重试全部失败的计数。字段对齐 `jobs.py:152-189`。 |
| 新增 `jobLaneStatus`（limit / running / queued / paused / pressure_reason）与 `jobLanes` | 通道资源条对应 `resources.py:528-590` 的 `lanes` 结构。 |
| 新增 `retryableFailedCount`（4） | `重试全部失败 (n)` 必须引用后端的 `retryable_failed_count`，而不是前端自己数。 |
| `D.transfers` 保留为 `uploads.concat(downloads)` | 兼容可能存在的旧引用；新的两个屏幕只读 `D.uploads` / `D.downloads`。 |

### 1.2 `app.js`

| 改动 | 原因 |
| --- | --- |
| 新增 `formatSize` / `formatSpeed` / `formatEta` / `relativeTime` / `badgeCount` | 体积、速率、剩余时间、相对时间与 `99+` 由数据派生，不在数据里写死字符串（旧的 `size: "8.4 GB"`、`speed: "已暂停"` 正是把状态塞进文案的根源）。`relativeTime` 以固定的 `D.now` 为基准，保证截图与审计可复现。 |
| `transfersScreen()` 重写（原 5 行） | 原实现只有 3 个类型分段、5 条硬编码行、一个假的 `progress-track`，没有分组、筛选、分页、空态与阶段明细。 |
| 新增 `segmented()` 统一生成带计数的 tablist | 每个 tablist 恰好一个 `aria-selected="true"` 与一个 `tabindex="0"`，满足 `audit.cjs` 既有规则；避免每个屏幕手写一遍。 |
| 新增 `uploadRow()` / `downloadRow()` / `uploadProgressBlock()` / `uploadBadges()` / `stageList()` / `groupSection()` / `transferPager()` | 行结构是这次重做的核心，抽成函数才能保证两个屏幕与概览/分页两种模式完全一致。 |
| 新增 `uploadStatusLabel()` / `uploadPhaseLabel()` / `stageIndexOfPhase()` / `stageProgressOf()` | 状态芯片读 `status` 词，阶段条读 `stage`/`stage_label`；`失败于「阶段名」` 需要把失败阶段映射回 4 阶段里的那一段。 |
| 新增任务中心 `tasksScreen()`、`jobRow()`、`jobGroupSection()`、`laneStrip()`、`retryAllFailed()`、`jobActionSheet()`、`performJobOp()` | 任务中心从「工作台里的一个扁平列表」升级为独立页面；原 `jobsScreen()` 保留为别名并转发到 `tasksScreen()`，`route=jobs` 深链不断。 |
| 新增 `uploadActionSheet()` / `performUploadOp()` / `downloadActionSheet()` / `performDownloadOp()` | 可见的 overflow 操作入口；破坏性操作统一走 `confirmDanger()`。`删除任务与恢复副本` 对应生产端从未被调用的 `discardServerTask`（upload_engine.dart:572）。 |
| 新增 `confirmDanger()` + `pendingConfirm` + `confirm-pending` 动作 | 原型的 `confirm-danger` 只会弹一句「操作已完成（演示）」。现在确认框必须写明后果，且执行真正改变 Mock 状态，审计可以断言状态确实变了。 |
| 新增 `pipelineLink()`（传输中心 → 任务中心） | 转存、入库、下载其实都是后台任务，两个屏幕必须有交叉入口而不是各自为政。 |
| 排序与筛选：`uploadGroupOf` / `downloadBucketOf` / `jobGroupOf` / `filteredUploads` / `filteredDownloads` / `filteredJobs` / `paginate` | 分组顺序固定为 失败 → 进行中 → 等待 → 历史；筛选支持媒体库、关键字与状态；分页每页 10 条。 |
| 工作台入口：`后台任务` → `任务中心`（`data-route="tasks"`，附运行/排队/失败计数）；`服务概览 → 正在处理 → 查看全部` 也指向 `tasks`；`activityScreen` 的任务行改指 `tasks` | 「一个规范位置、不重复」：工作台不再有两个名字不同的任务入口。 |
| `renderProfile()` 账户与服务组新增 `任务中心` 行 | 提供第二个稳定入口（「更多」路径）。 |
| `renderSubroute()` 新增 `tasks: tasksScreen`，保留 `jobs: tasksScreen` | 旧深链兼容，页面只有一份实现。 |
| `statusPill()` 去掉 `排队中`（改为 `等待`），任务行改用 `jobStatusPill()` | 消灭「排队中 / 等待 / 等待上传通道」三名一义。 |
| 事件层：`data-transfer-tab` / `data-transfer-status` / `data-download-status` / `data-job-lane` / `data-jobs-status` / `data-transfer-library`（change）/ 分组与阶段展开 / 分页 / 搜索 / 清除条件 / `change` 监听 / 下拉刷新手势 | 交互都落到 URL 可复现的 state 上；搜索用「筛选」按钮提交，避免每次输入重渲染导致输入框失焦。 |
| 新增场景与深链参数：`tab`、`transferStatus`、`jobsLane`、`jobsStatus`、`jobsQuery`；场景 `transfer-empty` / `transfer-downloads` / `transfer-filtered` / `transfer-scale` / `jobs-empty` / `jobs-filtered`；场景会固定落到对应视图 | 截图与审计需要确定性地落到某个状态；场景同时是交互式的「演示开关」。 |

### 1.3 `styles.css`

| 改动 | 原因 |
| --- | --- |
| 追加「传输中心与任务中心」段（约 190 行），只新增类，不改既有规则 | 复用 `.segmented` / `.status-pill` / `.list-icon` / `.list-copy` / `.notice` / `.button` / `.icon-button` / `.empty-state` 的既有观感，同时把行、分组、进度、通道卡这些新部件做成可复用原语。 |
| `.seg-counted`（两行分段，58px 高）、`.group-head`（sticky，`top: calc(var(--touch) + 6px)`）、`.group-body`（独立 surface，`overflow:hidden` 不打断 sticky）、`.transfer-row` / `.row-bar` / `.badge` / `.stage-list` / `.transfer-pager` / `.lane-card` / `.pull-indicator` | 分组表头必须 sticky，所以分组主体不能放在 `.group-surface`（它 `overflow:hidden`，会让 sticky 失效）——这是重做里唯一必须新增容器的原因。 |
| `.row-bar.indeterminate` 的扫描动画 + `prefers-reduced-motion` 关闭 | 不确定进度不再是「假的 100%」，降级为静态条。 |
| 文本一律 ≥12px（功能文字 13–14px），行内动作一律 ≥ `var(--touch)`（iOS 44 / Android 48） | 保持 `DESIGN.md` 的排版与触控下限，不用缩小字号换空间。 |

### 1.4 `index.html` / `audit.cjs`

- `index.html`：场景下拉新增 `transfer-empty` / `transfer-downloads` / `transfer-filtered` / `transfer-scale` / `jobs-empty` / `jobs-filtered`。
- `audit.cjs`：用例 26 → 42（传输中心 9 个、任务中心 6 个、离线 2 个），并新增 15 组交互断言（见第 3 节）。`workbench-entry-exit` 增加 `taskEntryVisible`。

---

## 5. 词汇来源对照表

| 界面用词 | 出现位置 | 来源 |
| --- | --- | --- |
| 接收中 / 等待上传通道 / 正在本地加密 / 正在本地处理 / 正在复制到云盘 / 正在校验云盘对象 / 正在加入媒体库 / 已加入媒体库，AI 已排队 / 上传完成 / 上传失败 / 已取消 | 上传行状态芯片、阶段明细 | `backend/imagefind/uploads.py:26-38` `UPLOAD_PHASE_LABELS`（逐字照抄） |
| 上传至 ImageFind / 本地校验与处理 / 云盘复制与校验 / 写入媒体来源 / 加入媒体库并排队 AI | 阶段明细、阶段进度行 | `backend/imagefind/uploads.py:147-172` `stages[].label` |
| 秒传（`SHA-256 安全秒传`） | 行徽标 | `uploads.py:96` `deduplicated` + 现有 Web 端同款文案 |
| 断点续传 | 行徽标 | `uploads.py` `resume_mode == "offset"` |
| 恢复副本已保留 | 行徽标 | `uploads.py:87-95` `recovery_state == "available"` |
| 源文件已丢失，需重新上传 | 行徽标 | `uploads.py:177` `requires_reupload` |
| 自动重试 N 次 | 行徽标 | `jobs`/`uploads` 的 `retry_count`（原型数据字段，`uploads.py` 同名） |
| 上传完成 / 已取消 / 重新入库 | 行状态与动作 | `uploads.py:174-177` 的 `can_retry` 与 `failure_stage == "catalog"`（Web 端同款动作名） |
| 等待 / 下载中 / 已暂停 / 写入媒体库 / 已完成 / 失败 / 文件丢失 / 已取消 | 下载行状态 | 现有 Web 传输中心下载分段映射（`frontend/src/App.tsx:956` 的 `labels`） |
| 等待 / 进行中 / 资源等待 / 让行 / 已完成 / 失败 / 已取消 | 任务行状态芯片 | `jobs.status` + `resources.py:420-496` 的 `pressure_reason`（「让行」语义）；`资源等待` = 排队 + 让行原因 |
| AI 识别 / 来源扫描 | 任务中心的通道分段与行 | `backend/imagefind/jobs.py:19-33` `JOB_LANES` 里的两条非传输 lane（界面只拥有这两条） |
| 上传转存 / 后台下载 | 只出现在任务中心的边界提示里 | `JOB_LANES` 的另外两条 lane，界面归上传中心；任务中心只在它们占用资源时点名 + 链接过去 |
| 索引视频 / 生成标签建议 / 安装模型 / 准备 AI 运行环境 / 上传转存 / 刷新文件路径 / 后台下载 / 扫描来源 | 任务动作徽标 | `jobs.py:19-28` 的 kind 列表（原型内的中文名，与 Web 端 `jobLabel` 同源） |
| 运行 / 排队 / 并发 / 让行原因 | 通道资源卡 | `resources.py:528-590` 的 `lanes[].limit/running/queued/paused/pressure_reason` |
| 推理设备 / 已回退到 CPU | 任务行次要说明 | `jobs.py:152-162` `inference_diagnostics` |
| 尝试 N 次 | 任务行次要行 | `jobs.py:184` `attempts` |
| 已暂停（设备端） | 设备上传行状态 | 生产端设备队列独有状态（`mobile/lib/src/upload_engine.dart:138` `paused`）；服务端无对应 status，因此在 `devicePhase` 单独登记 |
| 尚未开始传输 / 进度由服务器返回 / 等待 AI 队列 | 进度行补充说明 | 说明性文案（不是状态词）：分别描述排队、云盘进度未知（`remote_progress == null`）与入库等待 AI 队列 |

**已删除的旧词**：`排队中`（统一为 `等待` / `等待上传通道`）、`转存中`、`入库中`、`等待服务器转存`、`已上传到 NAS`、以及把体积/速率写死在数据里的 `speed: "已暂停"`。`rg -n "转存中|入库中|等待服务器转存|已上传到 NAS" app.js data.js` 必须为空。

---

## 6. 状态矩阵检查清单（可执行）

`audit.cjs` 现有 **35** 组交互断言（第三轮把 18 组扩到 35；第四轮把行结构断言改写成列结构与状态不着色守卫；第五轮再把三条通道计数断言的遍历范围收窄到自有通道，并新增两条边界断言），`node audit.cjs` 退出码 0 即通过（报告共 85 条检查：44 个用例 + 41 条流程断言）：

| 断言 | 覆盖 |
| --- | --- |
| `transfers-anatomy` | **列结构**：每行 1 个缩略图/通道块 + 1 个标题 + 1 个状态列 + 目标/时间/体积 三格 + 1 个溢出按钮，列标签为 `目标`/`…`/`体积`；**状态只在状态列**（状态芯片恰好 1 个且就在 `.row-status-cell` 里，行上没有任何状态类名）；空值非空（缺值走 `—`）；**排序**：`data-priority` 序列单调、失败行全部在非失败行之前；默认视图无终态；没有任何分组 UI；手机帧不渲染表头；`.row-tap` 高度 ≥44/48；行高 ≤168px；**任何行都不出现 100% 假进度**；状态列标签 ≤6 字；接收行的字节/速率在副行；`62%` + 副行含 `本地校验与处理`；失败行 1 行副行（以 `失败在「` 开头）+ 1 个主按钮，非失败行 0 个主按钮；**状态不着色**：failed/active/waiting/done 四态的行背景 / 行阴影 / 边框 / 缩略图占位块背景 / 副行颜色完全相同 |
| `transfers-count-{open,active,waiting,failed,done}` + `transfers-counts-match-rows` | 每个状态分段徽标 == 通过它触达的行数（页脚确切总数）；差额必须被「另有 N 条在其他页」显式说明；本页行数 == min(总数, 10) |
| `transfers-pagination` | `第 1 / 11 页` → 下一页 → `第 2 / 11 页`；`99+` 徽标必须由页脚的确切总数 > 99 背书 |
| `transfers-detail-sheet` | 点行打开详情：事实（体积/相对时间/目标媒体库/任务编号/恢复副本/失败阶段）、4 段阶段明细、`重新入库`、`断点续传`+`恢复副本已保留` 徽标、`重试`/`从断点续传`/`删除任务与恢复副本`、`重新上传` |
| `transfers-done-segment` | `已结束` 段只有终态、终态行没有进度条也没有主按钮、默认视图不含终态、秒传徽标与 `查看影片` 在详情里 |
| `transfers-discard-confirm` | 状态段只渲染该状态的行；`删除任务与恢复副本` 可见 → 二次确认 → 文案含「无法撤销」→ 失败计数下降 |
| `transfers-cancel-confirm` | `取消并清理` 可见（在详情里）→ 二次确认 → 文案含「释放暂存空间」→ 进行中计数下降 |
| `transfers-downloads` | 下载默认视图不含已完成、**缺失值渲染 `—`**、列标签为 `目标`/`创建`/`体积`、速度+剩余时间在副行、类型/体积/文件数/相对时间/目标媒体库在详情、`已结束` 段有行、`已暂停` 分段 |
| `transfers-filtered-empty` | 关键字无结果空态 → 清除条件恢复 → 媒体库筛选生效且详情显示目标媒体库 |
| `transfers-empty` | 空库 CTA（`添加视频`）且没有任务行 |
| `transfers-offline` | 离线提示与「恢复连接后可以继续」 |
| `transfers-own-both-lanes` | **边界回归**：视图分段恰好 `upload,download`；两个视图徽标 == 各自可触达的行数；下载视图 6 个状态段（含 `失败`）都有行；上传中心没有 `[data-job-lane]`；去掉那条交叉链接后页面不再出现 `AI 识别`/`来源扫描` |
| `tasks-overview` | **2 张通道卡**（自有通道）、通道条高度 ≤64px、`让行` 标记、2 个 tablist 且**在同一行**、任务行是同一套列（通道块 · 名称 · 状态 · 目标/时间/尝试 · 操作，状态只在状态列）、关联影片缺失时渲染 `—`、任务行按 `data-priority` 单调排序、失败行全在非失败行之前、**无分组 UI**、状态词只在 7 个允许值内、失败行有原因 + `重试`、非失败行没有主按钮、`.row-tap` ≥44/48、默认视图无终态、**状态不着色**（四态背景/阴影/通道块背景完全相同） |
| `tasks-count-{open,active,waiting,failed,done}` + `tasks-counts-match-rows` | 状态分段徽标 == 该段触达的行数，且该段里的行确实都属于这个状态 |
| `tasks-lane-count-{ai,scan}` + `tasks-lane-counts-match-rows` | 通道徽标 `运行/排队` == 通过该通道能看到的运行/排队行数，且这些行全部属于该通道（也因此约束了「通道计数不能依赖当前选中的通道」） |
| `tasks-lane-boundary` | **边界**：通道分段恰好 3 项（`all,ai,scan`）；`data-lane` 行只能是 ai/scan（`data-lane=transfer\|download` 计数为 0）；通道块字形只能是 `AI`/`扫描`；资源条恰好 2 张卡；非自有通道忙时同行提示点名它们、`data-route="transfers"`、高度 ≥44；把 `jobLaneStatus` 的非自有通道清零并重渲染后提示变成常态边界说明（反向条件）；静态扫描 `app.js`：旧文案「转存、入库与下载的排队情况在任务中心」必须不存在、新文案「AI 识别与来源扫描的进度在任务中心」必须存在 |
| `tasks-detail-sheet` | 通道/动作/状态/相对时间/尝试次数/进度事实、通道名、AI 通道失败任务显示推理设备与 GPU 回退、失败任务可 `重新排队`、运行中任务可 `取消任务` |
| `tasks-lane-strip` | 点开通道条出现并发与让行原因，再点收起 |
| `tasks-filters` | 通道筛选（`AI 识别`）只留该通道的行（去掉该通道后行数为 0）且详情显示该通道；等待段只出现 `等待`/`资源等待` |
| `tasks-pagination` | 默认数据下自有通道终态行 ≤10 ⇒ 没有分页器（派生结果，且这些行全部是自有通道）；运行期注入 26 条自有行后 `共 N 条` / `本页 10 条` / `另有 N-10 条在其他页` / `第 2 / 页` 全部成立 |
| `tasks-retry-all` | 确认文案里的数字 == 按钮上的数字 == 页面上的失败行数；确认后按钮归零、失败行消失；等待分段徽标 == 等待分段可触达的行数（不再写死 8） |
| `tasks-cancel-confirm` | 详情里的取消有确认、文案含「已完成的处理结果会保留」、进行中计数下降 |
| `tasks-empty-states` | 没有后台任务空态、筛选无结果空态、清除条件恢复、关键字筛选生效、离线提示 |

状态 → mock 行 id 的对应关系见 `DESIGN.md` 的「状态矩阵」表。独立校验脚本（不写入仓库）会逐条断言这些行满足其状态定义，结果 `bad=0`。

---

## 7. 需后端支持（原型内为客户端实现或暂缺）

1. **jobs 状态/关键字筛选**：原型在客户端对已抓取的一页做过滤。后端 `GET /v1/jobs` 目前只有 `limit` / `lane` / `status`，没有 `page`（列表接口）与 `query`；要做真实分页与搜索需要 `page/page_size/query`，并返回 `total` / `retryable_failed_count`（后者已存在但只在 Web 端使用）。
2. **job ↔ video / upload 关联**：任务行要能「在文件库定位」，需要 job 携带 `video_id` 或 `upload_id`（现在只有 `payload_json`，客户端拿不到）。
3. **job 优先级与计划时间**：`priority` / `run_after` 未出现在列表响应里，无法展示「为什么它在等待」以及手动插队。
4. **uploads 排序**：原型固定 `created_at DESC` + 分组优先级；后端 `paginate()` 也只按 `created_at DESC`，没有 `sort` 参数，无法按体积/失败时间/目标媒体库排序。
5. **downloads 筛选与分页**：原型对 `GET /v1/downloads` 全量结果做客户端筛选与分页；接口目前没有 `status` / `page` / `query`。
6. **批量 job 操作**：`重试全部失败` 在原型里是全量重排；真实实现需要按通道作用域与「未被新任务取代」的判定（Web 端 `POST /jobs/retry-failed?lane=` 已返回 `retried/skipped`，移动端应直接复用）。
7. **上传历史保留策略入口**：后端 `UploadService.cleanup()` 按 `expires_at` 删除已释放的完成任务，前端无法查看或手动清理；需要「保留期」与「清理历史」的可见入口（或至少返回 `expires_at`）。
8. **uploads 阶段进度标准化**：`external_progress` 在 OpenList 下可能为空，原型据此显示不确定条；若要显示真实阶段百分比，需要后端在 `stages[].progress` 上给出可解释的值（当前入库阶段恒为 0）。
9. **客户端密度断点的等价物**：原型的 `@container` 密度 token 依赖 CSS 容器查询；Flutter 侧需要 `LayoutBuilder`/`MediaQuery` 的等价实现（`mobile/lib/src/widgets.dart` 目前只有两个 gutter 常量），否则窄屏只能靠缩小字号，正是这次要避免的做法。
10. **通道归属的接口表达**：原型把「任务中心只拥有 ai/scan」写在前端常量里（`OWNED_JOB_LANES`），后端 `GET /v1/jobs` 仍返回全部四条 lane。建议后端提供作用域参数（`scope=background` 或 lane 多值），让「非传输类后台任务」成为接口概念而不是前端约定；否则每个客户端都要各写一份名单。
11. **「已结束」的保留期**：原型把已完成/已取消整段移出默认视图，但后端没有「历史保留期」字段（见第 7 条），移动端无法告诉用户记录会保留多久或如何清理。

---

## 8. 生产映射表（迁移时逐条替换）

| 原型元素 | 位置 | 生产 Flutter 对应 |
| --- | --- | --- |
| `transfersScreen()` 整体 | `mobile-app-prototype/app.js`（传输中心段） | `_TransferCenter` / `_TransferCenterState`，`mobile/lib/src/screens/workbench_screens.dart:991-1613` |
| 传输中心入口（工作台「传输」、我的「离线内容」） | `renderWorkbench()` / `renderProfile()` | `WorkbenchScreen.sections` 第一条（workbench_screens.dart:22）与 `core_screens.dart:853-858` |
| 记录卡列结构（缩略图 · 名称+副行 · 状态 · 目标 · 时间 · 体积 · 操作） | `rowCard()` / `metaCell()` / `uploadRow()` / `downloadRow()` | `_uploadTile()`（workbench_screens.dart:1268-1298）目前把体积、阶段、错误、徽标、阶段按钮全塞进行里，没有列概念 + `transfer_feed.dart:17-84` 的 `UploadRow`；建议换成同名列结构 + 详情弹层 |
| 状态只在状态列（行不着色） | `rowCard()` 不输出状态类名；`stateStylingGuard`（audit） | 生产端 `_uploadTile` 用 `color:` 与图标着色表达状态（:1270-1290），需要把状态收敛到状态列 |
| 空值 `—` | `dash()` | 生产端多处 `?? ''`，空值会渲染成空白；迁移时统一成 `—` |
| 表格形态（宽帧） | `@container (min-width: 880px)` + `rowHead()` | Flutter 侧需要 `LayoutBuilder` 在平板宽度切换成 `Table`/`Row` 列布局（现在只有一种卡片形态） |
| 「只有接收中/设备行给百分比」 | `uploadProgressBlock()` | 现在无条件用 `row.progress` 的 `_uploadTile`（:1289）与 `progressParts`（:1274-1279）——**需要按 `status == 'receiving'` 收窄** |
| 行状态芯片 | `uploadStatusLabel()` | `_uploadStatusLabel()`（workbench_screens.dart:1615-1629），需删除本地映射并优先使用后端 `stage_label`（`upload_api.dart:85`） |
| 下载状态词 | `downloadStatusLabel()` | `_statusLabel()`（workbench_screens.dart:1699-1715）的另一半，同样收敛为一份 |
| 阶段明细（4 段 + 状态/百分比） | `stageList()` / `stageStateText()` | `_stageBreakdown()` / `_stageMark()`（workbench_screens.dart:1449-1475，目前是行内展开而非详情） |
| 排序 + 扁平列表（**没有分组表头**） | `renderRowList()` / `orderRows()` / `rowCard()`（`data-priority`） | 目前不存在：`GroupSurface` 平铺（workbench_screens.dart:1097-1101），且 `transfer_feed.dart:153-165` 的排序混在合并逻辑里 |
| 计数单一来源 | `groupCounts()` / `paginate()` / `retryableFailedCount()` / `laneCounts()` | 生产端需要同一套：Flutter 里 `_uploadSummary`（workbench_screens.dart:1245-1266）、`_batchCard`（:1107-1201）与列表行各自数数，容易出现「分段 2、列表 3」 |
| 默认视图排除终态 | `groupsForStatus()` / `open` 分段 | 不存在：`transfer_feed.dart` 的 `mergeTransferRows` 把 active/failed/paused/历史 排在一起（:153-165） |
| 状态分段（含计数与 99+） | `segmented()` / `statusSegmentItems()` | 现为 `SegmentedButton` 的上传/下载两段（workbench_screens.dart:1044-1060）与 `_uploadSummary` 的三个计数 chip（:1245-1266） |
| 媒体库 + 关键字工具条（**一行**） | `transferFilterBar()` | 不存在；`UploadApi.uploadPage()` 目前只传 `page/page_size`（`upload_api.dart:262`、`api.dart:332-338`），后端已支持 `status/source_id/query`（`api.py:2348-2369`） |
| 分页 | `transferPager()` | 不存在：`transfer_feed.dart:274` 永远只取第 1 页（`pageSize: 20`），而 `UploadPage` 丢弃了 `page/pages`（`upload_api.dart:211-217`） |
| 破坏性二次确认 | `confirmDanger()` | `_openUploadActions()` 直接执行（workbench_screens.dart:1393-1441）与下载 `删除任务`（:1553-1559）无确认 |
| `删除任务与恢复副本` | `uploadDetailSheet()` 的 `discard` | `DeviceUploadController.discardServerTask()`（`upload_engine.dart:572`）是死代码，无 UI 调用 |
| 详情弹层事实清单 | `uploadFacts()` / `factList()` | 生产端没有等价物：体积/时间/目标媒体库根本没有显示（`upload_api.dart:93` 解析了 `source_id` 但没人用） |
| 下拉刷新 | `.pull-indicator` + touch 手势 | 传输中心没有 `RefreshIndicator`（仅首页 `core_screens.dart:22` 有） |
| 空态 / 筛选空态 / 离线态 | `transferEmptyState()` / `transferNotices()` | `EmptyState` 无 CTA（workbench_screens.dart:1086-1095）；离线只有一条 `feed.error` 横幅（:1067-1085） |
| 任务中心整页 | `tasksScreen()` 与同段函数 | 工作台 `'jobs'` 分区的通用行 `_rowTile`/`_subtitle`/`_rowAction`（workbench_screens.dart:264, 340, 451-549）；标题会退化成 `message` 或原始 `kind`（:461） |
| 任务通道分段（3 项）+ 一行资源行 + 边界提示 | `laneTabs` / `laneStrip()` / `externalLanePressure()` | 不存在；`/system/resources` 的 `lanes` 未在移动端使用。生产端若要落实这条边界，需要先决定**由谁过滤 lane**：建议 `/v1/jobs` 支持 `lane` 多值（`lane=ai&lane=scan`）或新增 `scope=background`，否则移动端要为「非传输类任务」自己维护一份 lane 名单（原型就是这么做的，`OWNED_JOB_LANES`） |
| 任务行（列结构）/ 任务详情弹层 | `jobRow()` / `jobDetailSheet()` | 只有状态 chip + `重试任务`（workbench_screens.dart:525-533） |
| 词汇表 | `data.js` `D.vocabulary` | 应落在 `mobile/lib/src/` 的单一样本（例如 `transfer_vocabulary.dart`），供 `_uploadStatusLabel`/`_statusLabel` 统一引用 |
| 密度 token / 4 档图标 / 设备宽度断点 | `styles.css` `:root`、`.icon.xs/.sm/.lg`、`@container` | Flutter 侧对应 `AppSpacing`（`mobile/lib/src/widgets.dart:9-12`，目前只有两个 gutter 常量）与 `context.minTouch`（`theme.dart:174`） |
| 交互断言 | `audit.cjs` 的 35 组 flow checks（含列结构与状态不着色守卫） | 生产端对应的 widget test 目前不存在：`test/transfer_feed_test.dart` 只测合并逻辑，`integration_test/direct_media_integration_test.dart` 不覆盖传输 |
