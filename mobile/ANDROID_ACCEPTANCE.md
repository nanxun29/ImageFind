# Android 后台传输与播放器验收

## 2026-10-11：VPN 与“等待系统恢复”修复

- UIDT、旧版网络唤醒及连接监听移除默认 `NOT_VPN`；增加默认网络监听。VPN 对本应用可见时清除物理网络绑定；无 VPN 时仍支持无互联网 NAS Wi-Fi。VPN 承载网络只使用公开能力判断，无法确认时未放行流量的任务等待 Wi-Fi。
- 调度前持久化待调度标记，Activity 返回前台重新协调；合并同时提交请求，保留已有系统任务。超过 10 秒仅在前台、任务缺失且未执行过补提交时修复一次。
- 等待系统调度、调度失败、真实系统中断分别展示。调度返回值、提交/启动/停止时间、系统停止和等待原因码持久化并展示在任务详情；详情注明同网络策略任务共用调度记录。
- 修复执行器空闲关闭与任务启动竞争；保留系统重调度请求。旧 `system_interrupted` 任务重新检查网络及上传会话，保留用户暂停和取消。
- Pixel 9a AVD / Android 16（API 36，x86_64）：32 MiB 上传在确认首块后暂停，按旧中断状态恢复；连续三次调度仍沿用原上传会话；随后与 32 MiB 下载并行，在切后台、锁屏、Wi-Fi 断开重连后完成，SHA-256 一致。服务端仅出现一次创建和一次完成请求，续传跳过已确认分块。下载从实际 7,611,840 字节暂存长度续传。
- 系统 `dumpsys jobscheduler` 确认 UIDT 网络请求包含 `WIFI|ETHERNET|VPN` 且没有 `NOT_VPN`。3 项 Kotlin 调度与路由策略测试通过。最终 96 项 Dart 回归全部通过，`dart analyze --fatal-infos` 无问题。
- 第二轮 Pixel 9a AVD / Android 16：Wi-Fi 全程关闭，系统默认网络为 CELLULAR；任务放行移动数据，32 MiB 上传与下载完成并校验 SHA-256。上传确认首块后恢复旧中断记录，沿用 smoke-2 会话；调度暂缓后授予通知权限并返回前台，持久待调度标记成功触发补启动。该场景没有真实 VPN 隧道。
- 本轮尚无真实手机、真实 VPN 隧道、Android 14/15 或旧版 WorkManager 设备执行验证；通知权限通过 adb 授予，移动数据轮另验证返回前台；真实首次通知点击、VPN 重连、厂商省电及系统强停/重启仍需实机覆盖。策略测试和移除约束不等于已完成真实蜂窝＋VPN 端到端验收。

本轮交付：`dist/imagefind-android-1.0.0-build3-{arm64-v8a,armeabi-v7a,x86_64}.apk`，构建号 `1.0.0+3`，ARM64 versionCode 2003（上一版 2002）。沿用原 debug 签名，证书 SHA-256 `dc625141f914c86e30001a2c6187eb4a73babcd62e739d4b053f1fc7e93d3e6c`。三个包的文件哈希见 `dist/imagefind-android-1.0.0-build3-checksums.json`。

最终 x86_64 Release APK 已安装到 Android 16 AVD，`am start -W` 返回 COLD / ok，应用进程存活，无 AndroidRuntime 或 Flutter 错误。最终原生编译及 3 项 JVM 测试再次通过；96 项 Flutter 测试及静态检查通过。此冷启动检查不替代真实 VPN 与实机后台验收。

以下保留 2026-10-09 的既有功能验收记录。

日期：2026-10-09。测试设备为 Pixel 9a AVD / Android 16（API 36，x86_64），无已连接实机。

## 已实施

- Android 14+ 使用 UIDT，旧版使用 WorkManager 前台任务。原生宿主拥有独立 Flutter 后台引擎，上传、下载共用最多两个执行名额；页面只交换命令与状态。
- 默认 Wi-Fi，支持全局新任务默认值及每任务移动数据放行。NAS 局域网不要求互联网验证；账号、服务器、网络策略、调度标识及中断原因持久化。
- 上传确认分块立即保存，重启后核对服务端会话。下载使用实际暂存长度，校验 Range、ETag/修改时间、长度及加密源标识，不能证明同一版本时从头下载。
- 用户暂停、取消不会自动恢复；登录失效、网络等待和系统中断分别展示。通知提供暂停、取消及打开传输中心；继续通过打开 App 调度。
- SAF 复制完整同步后才原子提交，中断的 `.part` 不会当作完整上传。跨引擎 SQLite 使用 WAL、锁等待及 FULL 写入。
- 播放器支持全屏与系统返回、缩放、快进后退、倍速和长按倍速恢复。发现 GPU/EGL 输出失败时自动重建播放器并尝试 Android MediaCodec 画面直出，保留软件解码及服务器预览入口。
- 传输列表使用封面、文件名及简短状态，入库说明、路径及错误放入详情；按阶段提供暂停、继续、取消、重试、删除和多选。删除上传记录不会删除已入库媒体。

## 验证结果

| 验证 | 结果与范围 |
| --- | --- |
| Dart 静态分析 | `dart analyze --fatal-infos`，无问题 |
| 移动端回归 | 94 项全部通过；包括上传重试、并发取消、迁移旧队列、下载版本变更及任意字节断点、暂存中断保护、列表多选、窄屏与大字体布局 |
| 原生视频 | 2 项集成测试通过：H.264 视频起播、原生 JPEG 封面提取、全屏切换、rclone 加密 MP4 播放与跳转至 5 秒、实际播放器页面 GPU 失败自动恢复及系统返回 |
| 后台与网络恢复 | 32 MiB 上传及 32 MiB 下载并行；切后台并锁屏，关闭 Wi-Fi 后重连；上传跳过已确认分块，下载从实际暂存长度恢复，最终内容 SHA-256 一致 |
| 资源与持久化 | 共享两个执行名额、取消等待者、数据库 v2→v3 保留任务及终态释放均有回归；未进行实机耗电或 GB 级压力测量 |

原生 GPU 路径在此模拟器出现 `EGL_BAD_ATTRIBUTE`，实际页面已验证自动恢复到 `mediacodec_embed`；这不等于已验证所有设备、编码或显卡驱动。
测试 HTTP 夹具的非对齐 Range 字节序列曾有错误，修正并验证后重跑通过；该夹具不属于产品服务端。

## 尚未覆盖

- Android 14、15 及 Android 13 以下 WorkManager 路径未进行设备执行验收；已完成原生编译与 API 版本保护。
- 未连接任何实机，所有实机型号尚未覆盖，包括厂商省电、长时间锁屏、真实蜂窝流量切换和耗电表现。
- 进程被系统回收、强行停止后重开、设备重启、真实账号切换以及通知按钮点击的端到端流程尚待实机验收。
- HEVC/10-bit、AV1、HDR、音轨/字幕特殊格式、GB 级文件及长时间高并发未覆盖；现有测试视频为合成 H.264 片段。
- iOS 后台传输及 iOS 编译不在本次 Android 交付范围。

强行停止、关机、断网期间不能保证持续执行；任务已持久化供后续恢复。Android 7–8 无精细网络唤醒 API，NAS-only 网络重连可能等待 WorkManager 退避。

## 构建与安装

Release 构建成功，ARM64 约 16.1 MB、32 位 ARM 约 15.5 MB、x86_64 约 17.0 MB；签名、内置原生播放库及后台 Dart 入口检查通过。最终 x86_64 Release 包已在 Android 16 模拟器上成功安装和冷启动。

Release 构建保留项目现有 debug 签名，属于供验收安装的测试 APK，未配置正式发布签名。
手机优先使用 `arm64-v8a`，旧 32 位设备使用 `armeabi-v7a`；`x86_64` 仅供模拟器检查。

原理依据：[Android UIDT](https://developer.android.com/develop/background-work/background-tasks/uidt)、[JobScheduler 网络 API](https://developer.android.com/reference/android/app/job/JobInfo.Builder)、[media-kit Android Surface 输出](https://github.com/media-kit/media-kit)。

可复现构建命令（在 `mobile/` 执行）：

```powershell
flutter build apk --release --target-platform android-arm64,android-arm,android-x64 --split-per-abi --build-number 2
```

Flutter 3.41 在集成测试后使用 `--no-pub` 可能沿用包含测试插件的注册文件；发布构建保留默认依赖/平台文件生成步骤。三个 APK 的 SHA-256 记录在 `dist/imagefind-android-1.0.0-build2-checksums.json`。

## 2026-12-08 大队列优化验收

本轮结果、安装包、自动化数据与未完成项目见 [大队列优化验收记录](../docs/releases/android-queue-performance-20261208.md)。本轮未连接 Android 设备，旧记录中的模拟器/发布验收不代表此次万级任务实测；仍需执行真实设备验收。
