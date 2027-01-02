# Android 大队列优化与 OpenList 删除修复验收记录

已落地队列与页面优化，构建两个 ARM64 验收 APK。**整份计划尚未完成最终验收**：没有连接 Android 设备，也没有取得原闪退日志。以下自动化数据来自 Windows 主机，不能据此认定手机闪退已解决。

## 安装包

产物位于 `dist/android-perf-20261208/`：

| App | 文件 | 包名 | versionCode |
| --- | --- | --- | --- |
| 主媒体 App | `imagefind-mobile-1.0.33-build11701-arm64-debug.apk` | `com.imagefind.mobile` | 11701 |
| 独立传输 App | `imagefind-transfer-0.1.16-build11701-arm64-debug.apk` | `com.imagefind.transfer` | 11701 |

两个 APK 都是 debug 验收包，不应用于测量 profile 帧耗时。已用 aapt 核对版本和 ARM64 ABI，用 apksigner 验证签名；SHA-256 见同目录 `checksums.json`。签名证书 SHA-256 为 `dc625141f914c86e30001a2c6187eb4a73babcd62e739d4b053f1fc7e93d3e6c`，与此前 `dist/december-feedback/` 中两个 build11601 安装包一致。可覆盖这些包升级；未进行手机安装验证。不要通过卸载清空旧任务来验收迁移。

## 已实现

- 独立 App 保留原始任务 payload，增加状态、父任务、轮次、账号/服务器、轻量投影及索引。旧记录每 200 项事务迁移，可继续未完成的迁移；调度、清理与登记轮询只使用候选集合，执行时读取完整任务。完成登记的任务退出媒体轮询。
- 主 App 数据库升级到 v10：批量关联归属，目标上下文迁入 SQLite 并保留旧文件读取路径；元数据查询不读取分片检查点，执行时重新读取完整记录。批量状态写入和上下文读取替代逐任务查询。
- 两端使用轻量汇总、更新/删除信息、版本及失效通知。页面默认 100 项，支持筛选、按需展开和加载更多；独立 App 用稳定 ID 对应行通知器，普通字节进度只刷新对应行。版本缺口触发重查。全选、批量操作覆盖筛选中未加载的页面。
- 独立 App 增量维护父子汇总、抑制相同内容写入，普通文件进度持久化间隔调整为 1 秒；确认分片及终态保留立即保存。两端合并重复调度与发布；独立 App 媒体维护单独合并，主 App 批量命令期间暂缓重复刷新和启动调度。
- 两端 SAF 每次最多返回 200 项，单次最多检查 1000 个目录条目，消费后请求下一批。入队每 200 项提交，提供进度与取消入口，保留已经提交的任务。
- 进度诊断包含 RSS、发布耗时与消息字节数；原生定期采样 PSS，Android 11+ 最多返回 5 条历史进程退出原因，不包含退出描述、凭据或签名 URL。

没有自动清理历史，也没有新增任务总数上限。原有 `transfer-linux/` 工作区修改未纳入本轮改动。

## 截图中的删除失败

用户确认数据源为 OpenList/AList（包括移动云盘挂载）。后端对保留文件名的回收站移动/恢复，使用已配置账号的 OpenList 控制 API。加密旧库用既有 crypt 配置转换物理路径后移动密文，避免发往只读的 rclone 播放端点。

移动前检查源对象和目标冲突，移动后刷新查询两端，核对类型及长度；响应丢失但移动已经成功的情况可以收敛。权限拒绝或状态未收敛仍报告失败，不以复制后删除代替移动。普通 WebDAV 保留原路径；通用 `/dav/` 配置需通过既有同源认证探测才选择 OpenList API。

**此修复需要升级实际运行的后端才能影响网页删除。** 本轮未部署服务器，也没有真实 OpenList/移动云盘账号复现结果；实际账号的移动权限和回收站目录可写性仍需实测。

## 自动化结果

| 检查 | 结果与日志 |
| --- | --- |
| Dart 静态分析 | 两端均无问题；各自 `build/queue-final-analyze.log` |
| 独立 App 完整 Flutter 测试 | 136 项通过；`transfer-app/build/queue-all-tests.log` |
| 主 App 重点回归 | 前轮 96 项通过，最终集合 61 项通过，集合有重叠不相加；`mobile/build/queue-regression.log`、`queue-final-regression.log` |
| 主 App 全量 Flutter 测试 | 309 通过、5 失败；`mobile/build/queue-all-tests.log`。涉及备份临时目录、会话回环连接、tag_ai 测试加载。三个文件单独复验为 14 通过、1 失败，剩余为备份重试后目录未及时清空断言；`queue-isolated-recheck.log`。不能报告全量通过 |
| Android 原生单元测试 | 主 App 8 项、独立 App 10 项通过；各自 `build/app/test-results/testDebugUnitTest/` |
| APK | 两端 assembleDebug 成功；`mobile/build/queue-native-final.log`、`transfer-app/build/queue-final-package.log` |
| 后端删除/存储回归 | Linux Python 3.12 + 独立临时 pgvector PostgreSQL：49 项通过；`build/performance/storage-linux-tests.log`。Windows 测试曾遇 socket 错误，改为隔离容器复验，没有操作业务数据库 |
| 后端静态检查与差异检查 | 改动 Python 文件 Ruff 通过，git diff --check 通过 |

压力夹具覆盖混合状态、父子关系、大分片字段、目录清单、旧记录迁移、账号边界、事务回滚、100 项分页、版本缺口重同步及跨页批量操作。独立 App 调度测试禁止读取完整 payload 列表；主 App 检查关联元数据与检查点分离。另有 10001 条批量命令覆盖有序分批及刷新次数上界，目录桥测试覆盖 437 项分三次拉取及取消释放。

## 可比较的结构性数据

下表比较同一夹具中的存储 payload 总量与单项变化的新进度消息。旧列**不是实测的旧版 MethodChannel 消息**，不能据此计算端到端加速倍数。

| 任务数 | 原始 payload 总字节 | 新消息字节 | 迁移 ms | 首次分页 ms |
| --- | --- | --- | --- | --- |
| 1000 | 1,205,919 | 1,104 | 211 | 54 |
| 5000 | 6,042,919 | 1,108 | 414 | 151 |
| 10000 | 12,089,169 | 1,112 | 653 | 302 |

主 App 同次日志中，上传与下载元数据关联共 2000、10000、20000 行，耗时分别 34、59、101 ms。均为主机内存数据库测试读数，受同时编译影响，不代表 Android 磁盘数据库、冷启动或交互延迟。

消息大小不随历史 payload 线性增长已有自动化证据；实机前后对比尚无证据。

## 尚未完成的计划项

- 当前分页为版本失效重载配合 offset/next，尚未实现稳定排序键的游标。独立 App 页面查询筛选/排序轻量元数据缓存，并非所有筛选均由 SQL 分页完成。
- 原生目录传输已分批，现有上传确认流程仍累计轻量目录项后入队，尚未实现枚举一批即持久化一批的完整流水线；超大目录峰值内存待实测。
- 已有最新诊断采样和有界退出历史，尚未实现完整性能事件环形记录、查询耗时和调度积压趋势导出。
- 未完成真实设备三档任务连续传输并操作 30 分钟、持续内存增长/ANR/闪退归因、profile 滚动 P95 <32 ms、点击 <200 ms 验收。
- 升级、进程中断恢复、账号切换、断网重连有局部自动化覆盖，真实设备完整链路与 OpenList 删除/恢复/拒绝权限仍需执行。
- 主 App 全量测试的备份临时目录失败未解决；未为通过测试改动无关备份产品逻辑。

## 构建说明

Flutter 使用本机缓存的 flutter_tools.snapshot 执行 test --no-pub，静态分析使用缓存 Dart SDK。Android 执行 `:app:testDebugUnitTest :app:assembleDebug -Ptarget-platform=android-arm64`。

默认依赖下载曾超时，离线缓存缺少测试依赖。本机使用外层工作区 `build/queue-agp-alignment.gradle` 临时脚本增加可达 Maven 仓库，并让依赖插件沿用项目固定 AGP 8.11.1/Kotlin 2.2.20；未修改项目仓库配置或 Flutter SDK。该脚本及下载缓存不属于产品提交。
