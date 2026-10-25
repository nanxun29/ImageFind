# ImageFind 全局审计报告

> 2026-10-24 整改进展见 [IMPLEMENTATION.md](IMPLEMENTATION.md)。本文保留原始审计／首次复核时的事实与要求，不能据此判断当前代码仍未修复。

日期：2026-10-23。代码基线：`8569868`。范围：后端、正式 Web、`mobile` 媒体 App；不包括独立传输 App 的客户端。交付仅包含审计资料与探针，没有修改业务代码、依赖清单或测试基线。

## 结论

当前不能给出“全局通过”的结论。最优先的问题是大库深分页、后端依赖的安全升级限制、Android release 签名配置，以及失去可信度的部分回归测试。没有在本轮验证中确认 P0 级数据损坏或未认证接管，但这不等于排除了所有漏洞。

共登记 **15 项整改事项：P1 3 项、P2 10 项、P3 2 项**。其中包含已复现缺陷、可确认的构建配置问题和有条件的代码风险，证据级别逐项注明；不把每条 CVE 告警、每个失败测试或每个视口重复计算为产品缺陷。

重要证据：

- 十万条媒体末页返回 24 条时，单并发 p95 **9.58 秒**；10 并发 p95 **44.47 秒**，30 次请求中 **10 次非 200**。执行计划显示封面、帧、演员、标签等子查询在跳过的十万行上反复执行。
- 后端 **436 通过 / 3 失败 / 2 跳过**；Web **182 通过 / 57 失败 / 1 跳过**；Flutter **225 通过**；Android 原生 **8 通过**。另完成 1 项原生截图布局测试。
- 后端环境依赖扫描返回 7 个包、94 条原始公告记录，存在重复和适用条件不同的公告；**不能理解为 94 个已确认可利用漏洞**。Web npm 审计返回 4 个 high 依赖项，也不能直接等同于 NAS 生产端的 4 个高危漏洞。
- 普通 2×2 TIFF 在声明为 `image/jpeg` 后，被查询图片处理器接受，说明实际格式白名单缺失。
- 指定 NAS 初次超时，最终复核恢复可达，版本 0.5.68。已用授权凭据完成一次登录、5 个低频只读 GET 和退出；全部返回 200。未执行业务写入或压力测试，未保存密码、会话或私人媒体内容。

## 验证结果

|检查|结果|证据|
|---|---|---|
|后端路由清单|212 个路由声明，含静态页及共享后端路由；不是逐接口完整验收|[routes.json](routes.json)|
|Python lint|269 条，包含格式、导入及其他规则问题；未自动修复|[backend-lint.log](backend-lint.log)|
|后端全量回归|436 passed、3 failed、2 skipped，1062.90 秒|[backend-tests-template.log](backend-tests-template.log)|
|Web lint、TypeScript 与构建|通过|[web-lint.log](web-lint.log)、[web-build.log](web-build.log)|
|Web 全量回归|182 passed、57 failed、1 skipped，46.5 分钟|[web-tests-clean.log](web-tests-clean.log)|
|Web 失败分诊|明确区分契约漂移、基线差异、重复反馈和待复核项|[web-failure-triage.md](web-failure-triage.md)|
|Flutter analyze|通过|[mobile-analyze.log](mobile-analyze.log)|
|Flutter 全量测试|225 passed，6 分 30 秒|[mobile-tests-clean.log](mobile-tests-clean.log)|
|Android 原生测试|调度 5 项、哈希 3 项均通过|[android-unit-tests-online.log](android-unit-tests-online.log)、本目录 TEST-*.xml|
|App 布局截图|390/900 宽度、深浅主题、编辑表单双倍字号，无 Flutter 布局异常|[mobile-visual.log](mobile-visual.log)、[截图索引](screenshots/INDEX.md)|
|接口性能|一万/十万记录，1/5/10 并发，每组合 30 请求|[PERFORMANCE.md](PERFORMANCE.md)|
|NAS 在线抽查|版本 0.5.68；登录、5 个只读 GET、退出均成功；视频列表单次 297.43 ms|[nas-readonly-results.json](nas-readonly-results.json)|
|未认证、CSRF、分页游标探针|5 个读取入口均 401，2 个缺 CSRF 的写入口均 403，无效游标 422|[probe-results.json](probe-results.json)|
|依赖安全|实际安装环境与锁文件的公告匹配；非完整攻击验证|[dependency-summary.json](dependency-summary.json)、[npm-audit-official.json](npm-audit-official.json)|

后端测试使用独立 PostgreSQL 16/pgvector 数据库，每项隔离；完整完成的一次使用空白 schema 模板及 tmpfs 数据卷。早先两次较慢的测试已中止，保留原日志但不计入最终统计。性能测试使用另一数据库的普通 Docker 数据卷，不使用 tmpfs。Python 为 3.13，不能替代 fnOS Python 3.12、PostgreSQL 17 的实际验收。

## 问题清单

### P1：优先整改

**F01｜大库深分页执行大量无用关联，导致长等待和失败（已复现）**

位置：`backend/imagefind/api.py:1290` 起的 `videos()` 查询。`LIMIT/OFFSET` 在包含多项关联和投影子查询的查询末尾生效；十万条末页查询的执行计划中，`frames`、`video_covers`、`video_state` 等节点的 Actual Loops 达 100000。一次带执行计划的请求用了 20.43 秒，命中约 100 万个共享缓冲块。

影响：大库浏览、滚动加载后段和共享该接口的选择器明显变慢；深查询占用连接，可能拖累其他操作。10 并发非 200 的具体异常没有被探针保存，不能直接断言全部是连接池超时。整改应先分页选出 ID，再批量关联展示字段，并逐步增加游标分页。证据：[执行计划](catalog-explain.json)、[性能数据](probe-100k-results.json)。

**F02｜后端依赖存在安全公告匹配，版本上限阻止部分修复（版本匹配与调用链审查）**

实际扫描对象是本地 `.release-venv`，没有读取 NAS 的安装包清单，不能仅凭相同应用版本确认 NAS 依赖完全相同。包版本：Starlette 0.48.0、Pillow 12.3.0、cryptography 44.0.3、AnyIO 4.8.0、PyJWT 2.10.1、certifi 2026.7.22，以及构建工具 pip 25.1.1。原始扫描中的重复公告、供应商争议公告和未使用 API 必须去重并判断适用性。

`pyproject.toml` 的 `starlette<0.49` 排除了 Range 解析问题的 0.49.1 修复；`pillow<13` 排除了本次扫描多项图片解码问题的 13.0.0 修复；`cryptography<45` 是为 glibc 2.28 兼容设置的限制，不能直接无验证升级。项目的媒体文件响应及图片处理会涉及相关组件；TIFF 格式还可经声明 MIME 与实际格式不一致进入图片处理链（F05）。这些路径目前有管理员鉴权，不能称为已证实的匿名远程攻击。

参考：[Starlette 官方公告](https://github.com/Kludex/starlette/security/advisories/GHSA-7f5h-v6xp-fcq8)、[Pillow 官方公告](https://github.com/python-pillow/Pillow/security/advisories/GHSA-q45j-58j2-45rg)。完整输入见 [python-audit.json](python-audit.json)。应联合调整 FastAPI/Starlette/AnyIO 兼容矩阵，评估 fnOS 的兼容 wheel 或补丁回移，而不是只执行一次依赖更新。

**F03｜Android release 仍使用 debug 签名（构建配置确认）**

位置：`mobile/android/app/build.gradle.kts:56` 附近，release 的 `signingConfig` 指向 `debug`。影响正式分发身份、升级连续性和签名密钥管理。此结论针对仓库构建配置，没有声称现有已分发 APK 已被签名核验。整改：独立 release 签名配置，CI 缺密钥即失败，并用 `apksigner verify --print-certs` 校验产物。

### P2：可靠性、安全边界与日常体验

**F04｜回归测试与产品实现发生显著漂移（已复现，部分根因确认）**

57 个 Web 失败中，已确认包括：缩放从 video 移到 `.player-picture-plane`、选择器名称包含时长、自动加载替代“加载更多”、弹层动画和页面文案变化。其他视觉差异、真实解码等待及流程超时仍需逐项复核，不能全部归因于测试过时，也不能全部报为产品故障。具体见 [分诊表](web-failure-triage.md)。

后端三个失败的证据：

1. `test_storage_usage_exposes_nested_cache_and_staging_details` 的数据库桩没有实现当前 `uploads` 恢复副本查询。
2. `test_cover_api_auth_version_and_current_frame_preview` 仍期待 `scan` 通道，`jobs.py:29` 已明确将 `set_video_cover` 分到 `cover`。
3. `test_same_content_claim_waits_until_first_catalogued` 硬编码扫描根目录 `a.mp4`；当前新上传采用 `date_hash_v1` 子目录，`uploads.py:1219` 计算实际目录。失败不能证明文件丢失；应从上传任务目标或队列载荷取得真实 key 后继续验证去重链路。

这三项均没有在本轮修改测试并重跑到末尾，故保留失败状态。整改应维护当前行为契约，避免用批量更新快照掩盖问题。

**F05｜图片真实格式未受允许列表约束（已复现）**

位置：`backend/imagefind/api.py:2166`。上传只检查客户端 `content_type`，随后 `Image.open(path)` 自动识别任意支持格式，`verify()` 不验证该格式属于允许列表。普通 TIFF 伪声明 JPEG 的处理器探针返回成功；证据 [image-format-proof.json](image-format-proof.json)，使用桩数据库和正常小图，没有恶意载荷。整改：同时限制真实 `image.format`、像素与帧数，保持文件扩展名/存储类型一致；不允许的真实格式返回 415。

**F06｜登录密码没有输入长度上限（模型验证确认，未做攻击压测）**

位置：`backend/imagefind/api.py:218`。Setup 限制 10–256 字符，LoginBody 的 password 为无约束字符串；1 MiB 字符串可通过模型校验，且普通及设备登录共享该模型。已有 Argon2 并发限制和失败限流，但不限制请求解析前的内存占用。整改：登录字段上限与密码规则一致，并为 JSON 认证请求设置独立体积限制，不能套用到视频上传接口。证据 [security-observability-proofs.json](security-observability-proofs.json)。

**F07｜SSE 连接时长污染接口 p95（已复现）**

位置：`backend/imagefind/diagnostics.py:63`。`slow_requests` 排除了 SSE，但计算 durations 时没有排除。19 次 10 ms 普通请求加 2 条 60 秒 SSE，得到 p95=60000 ms 且慢请求列表为空，容易误导故障定位。整改：普通请求与长连接使用独立统计，SSE 记录活跃数、连接寿命和断连率。证据同上。

**F08｜Web 静态资源同步读盘且缺少显式缓存策略（代码风险，未量化线上影响）**

位置：`backend/imagefind/main.py:75`。异步资源处理器直接 `read_bytes()`；只有 index.html 设置 no-store，哈希资源没有显式长期缓存，也没有条件请求处理。构建主 JS 654.69 kB、CSS 417.40 kB，gzip 分别 190.26/71.00 kB；HLS 已独立成 chunk，不应误称全部首屏加载。整改：文件响应或静态资源服务、哈希文件 immutable 缓存、首页保持 no-store，验证断连与内存占用，再考虑按页面拆包。

**F09｜搜索失败同时显示两个“重试”入口（运行证据 + 代码确认）**

位置：`frontend/src/App.tsx:3359`、`:3363` 和 `components/ui/AutoLoadMore.tsx`。相同 error 同时传给错误横幅和翻页组件。4 个视口的测试均观察到两个按钮，导致定位器歧义，也让用户不清楚重试整次搜索还是下一页。整改：首次搜索与追加页错误分开建模；只保留当前失败阶段的主要恢复动作，并保留已加载结果及原查询条件。

**F10｜平板宽度进入桌面布局后，部分触控目标过小（浏览器测量确认）**

721 px 宽度：头像 34×34，外观/通知 40×40，内容轮播箭头 28×28；1440 px 亦有同样尺寸。320/390/720 px 首页所测可见按钮均不低于 44 px 且无横向溢出。影响触屏平板，违背产品文档的 44 px 目标；不能把 28 px 简单等同于 WCAG AA 24 px 规则违规。已排除 1×1 辅助搜索按钮，不作为缺陷。证据 [ui-measurements.json](ui-measurements.json)。

**F11｜App 首页自定义点击区域绕过 Android 48 dp 触控基线（代码确认）**

位置：`mobile/lib/src/screens/core_screens.dart:43`、`:68`，头像和搜索 InkWell 子容器高度 44。主题的标准按钮已有 Android 48/iOS 44 适配，但这些自定义容器未复用。整改：使用平台最小点击尺寸，可保持视觉图形大小不变；通过语义树与点击区域测试复核。

**F13｜Web 工具链存在已知依赖告警（公告匹配，有适用条件）**

npm 官方源报告 brace-expansion、nanoid、source-map-js、vite 四个 high 项；镜像源本身不支持 audit，已改用官方源。Vite 告警中有 Windows 编辑器调用场景，也有需开发服务器对外暴露及特定导入路径才触发的非 Windows 场景。默认 dev 命令监听 0.0.0.0，但生产由后端提供静态构建文件，本轮没有证明生产端包含开发服务器攻击面。整改：升级工具链、更新锁文件并回归构建；日常开发默认仅监听本机。参考 [Vite 公告及适用条件](https://github.com/advisories/GHSA-rq7h-c2jc-7f22)。

**F15｜直接访问的会话 Secure 属性依赖人工配置（有条件的代码风险）**

位置：`backend/imagefind/config.py:51` 的 `cookie_secure=False` 及 `api.py:655`。直接登录 cookie 的 Secure 取配置值，不自动依据可信 HTTPS 接入方式确定。若部署 HTTPS 却沿用默认值，cookie 缺少 Secure；局域网 HTTP 是产品支持场景，不应一律强制 Secure 破坏现有使用。整改：明确 HTTP/HTTPS 部署策略，HTTPS 入口验证 Secure，并只信任已配置代理。本轮 HTTP 入口会话实测为 HttpOnly=true、Secure=false，这符合 HTTP 使用方式；没有检查 HTTPS 入口，不能据此判定线上 HTTPS 配置错误。

### P3：一致性与维护

**F12｜App 首页头像固定显示“南”（代码确认）**：`mobile/lib/src/screens/core_screens.dart:60` 没有读取当前资料。建议与个人页使用同一头像/昵称来源，未配置时显示中性占位；不应显示开发者专属文字。

**F14｜规范债务降低审计与维护效率（静态检查确认）**：269 条 Ruff 结果应按规则分组处理，不当作 269 个安全问题。先处理语义规则和测试桩漂移，再分批整理格式；不与功能修复混成一次大改。

## UI、产品与易用性评估

当前 Web 的蓝色、封面优先、深浅主题和移动顶栏方向连贯，保持现有视觉体系即可。App 使用手机导航栏、宽屏 rail、平台按钮尺寸、列表虚拟化与图片解码尺寸限制，具备原生应用基础。没有依据建议全量换肤。

本轮浏览器截图覆盖首页 320、390、720、721、1440 px 两种主题；全量自动测试进一步覆盖设置、资料库、标签、上传、播放器、弹层与失败恢复。没有把“某个综合截图测试失败前已访问的页面”当作整套截图验收通过。

产品改进建议（不计入已确认缺陷数）：

- 将搜索和上传的失败恢复动作绑定到明确阶段，让“重试搜索”“重试加载下一页”“重试转存”可区分。
- App 底栏“添加”是弹出操作而非目的地，应在后续设计评审中决定采用独立操作按钮或为其提供正确语义；本次不擅自改动布局。
- 沿用 Web 和 App 各自适合平台的导航方式；核对功能命名、危险操作说明和任务阶段一致，不强求两端像素一致。
- 保留空状态指引、加载中的可见状态、局部错误后保留输入，以及明确的删除范围。大字编辑表单可滚动使用，但辅助说明会省略，关键信息不应只放在被省略的单行 helper 中。

技术检测器报告 3 条：两条“圆角粗边框”来自播放三角形的透明 border，是误报；一条下拉刷新 height 动画是待测建议，没有帧率证据，不登记为性能缺陷。

不出具全产品可访问性分数：尚未完成真实 TalkBack/VoiceOver、全页面对比度和全流程键盘验收。App 编辑截图可用于中文与双倍字号检查；搜索截图的底栏仍存在测试字体未覆盖子主题的方框文字，**属于截图环境限制，不能作为 App 中文渲染缺陷证据**。

正式 impeccable 双代理独立设计 critique 未执行，前面提出的子代理许可尚未获得明确答复；当前结果为单上下文代码、截图和可用性检查。该流程的 [critique.md](/home/nanxunai/.agents/skills/impeccable/reference/critique.md) 要求 “ask exactly once” 且等待答复；技能实际来源为 `/home/nanxunai/.agents/skills/impeccable/reference/critique.md`。本报告不冒称已完成独立双评审。

## 未完成验证与适用边界

- NAS 已确认版本并抽查五个读取入口，但未测真实库总规模、真实媒体读取、TLS/代理配置或全部生产读路径。每个接口仅请求一次，不能由这些耗时推算 p95 或稳定性。凭据仅在终端隐藏输入和内存会话中使用，验证后退出。
- 没有 Android/iOS 真机；后台保活、系统回收、真实网络切换、原生解码、通知权限和 iOS 返回手势仍需真机验收。Android 编译及单元测试不替代这些场景。
- 后端跳过实际 FFmpeg 转码测试（未设置可用 FFmpeg 路径）及 Python 3.13 已知沙箱线程条件下的 WebDAV 并发测试。真实 AI 推理性能未测；造数没有向量、真实视频和大量 OCR 数据。
- 性能是本地 ASGI + 实际 PostgreSQL 的对比试验；与回归检查共享资源，未测 NAS 网络传输、操作系统真正冷缓存或生产后台扫描/上传同时运行的整机性能。未给出生产 SLA 保证。
- Web 57 项失败未全部完成独立复现与根因闭环；逐项保留在分诊表，不能把剩余待复核项标为通过。
- 本轮没有修复上述问题。整改顺序与验收条件见 [REMEDIATION.md](REMEDIATION.md)，功能覆盖矩阵见 [COVERAGE.md](COVERAGE.md)。
