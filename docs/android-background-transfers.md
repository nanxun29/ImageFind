# Android 后台传输验收

两个 APK 的包名分别为 `com.imagefind.mobile` 和 `com.imagefind.transfer`。UI 只提交命令并展示队列。实际 I/O 在应用进程内的 headless Flutter 引擎执行。Flutter isolate、JNI SMB 和应用内线程共用该进程。JobService 和前台服务也在同一进程，系统授予它们的运行保护覆盖执行 I/O 的进程。

Android 14 起，前台的新增、恢复等传输操作可为两类持久化队列提交 UIDT。4816 用于 Wi-Fi、以太网和符合队列约束的 VPN。4817 也允许移动网络。已存在的系统任务保留原 ID。普通页面打开仅对账。队列不依赖 UIDT 持久化到重启，系统请求消失后需主动继续。Android 14 起若系统拒绝 UIDT，仍可从当前可见的用户操作申请 `dataSync` 前台服务。服务从 Android 15 起响应系统超时并释放传输许可。Android 14 以下沿用 WorkManager 的前台 worker 和已持久化的联网唤醒。同一队列中的传输继续复用原有分片、下载验证和文件操作日志。本地操作、仅删除操作和合集整理在前台处理。主 App 的数据库备份导出仍由前台对话框管理。

调试 APK 在 logcat 的 `ImageFindTransfer` 标签提供 PID、进程重要性、退出历史、调度状态、网络状态及 payload 计数。上传统计成功响应的 payload，直连下载统计已读网络响应体，包括密文。数字不包括协议开销、失败上传的字节和所有控制请求。无法从分片状态或文件大小推导剩余量的文件树、归档或云盘上传使用未知估算。应用只在同一进程路由上切换网络，使用 VPN 时不主动绑定物理网络。

## 构建

用项目 CI 标注的 Flutter 3.41.0、JDK 21、Android SDK 36 和 NDK 28.2.13676358。分别在 `mobile` 和 `transfer-app` 执行下列命令。

```sh
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build apk --debug --target-platform android-arm64
(cd android && ./gradlew :app:testDebugUnitTest)
adb install -r build/app/outputs/flutter-apk/app-debug.apk
```

## 采集命令

以下命令在已连接的测试设备上执行。将 `pkg` 替换为当前测试 APK 的包名。

```sh
pkg=com.imagefind.mobile
adb devices -l
adb shell getprop ro.build.version.sdk
adb shell getprop ro.build.fingerprint
adb logcat -v threadtime -s ImageFindTransfer
```

保留日志采集，在另一个终端按阶段检查系统状态。

```sh
pkg=com.imagefind.mobile
adb shell cmd jobscheduler get-job-state "$pkg" 4816
adb shell cmd jobscheduler get-job-state "$pkg" 4817
adb shell dumpsys jobscheduler | grep -F -A 24 "$pkg"
adb shell dumpsys activity services "$pkg"
adb shell dumpsys activity oom | grep -F "$pkg"
adb shell dumpsys activity exit-info "$pkg"
adb shell pidof "$pkg"
adb shell dumpsys connectivity
```

调试 APK 的过程回收测试可先返回桌面，再用 `adb shell am kill "$pkg"` 请求回收。系统可以保护正在执行任务的进程。要在测试设备上注入可重复的突然退出，可对调试 APK 从其自身应用 UID 发送信号。确认进程 ID 后单独执行。

```sh
pid="$(adb shell pidof -s "$pkg" | tr -d '\r')"
test -n "$pid" && adb shell run-as "$pkg" kill -9 "$pid"
```

强行停止使用 `adb shell am force-stop "$pkg"`。检查停止后没有活动传输和自动启动，再手动打开应用确认任务仍可见。强行停止与普通进程回收应分开测试。

## 验收矩阵

| 场景 | 应检查的结果 |
| --- | --- |
| 前台与返回桌面 | 对比 PID、两个队列的 Job ID、传输状态与文件校验值。后台有有效 UIDT 或前台服务许可才继续传输。 |
| 锁屏 10、30、60 分钟 | 使用足够大的传输或限速，分别记录进度、通知、服务状态与系统停止原因。 |
| Wi-Fi 与移动网络切换 | 同时测试仅 Wi-Fi 和允许蜂窝队列。前者不得经蜂窝传输，后者在路由可用后应能继续。加测 NAS 专用 Wi-Fi 和 VPN。 |
| 大型应用、低内存和系统终止 | 对比 PID、退出历史和 Job ID。进程重建时校验服务器分片和本地断点，只产生一份最终文件。 |
| 缓存冻结与电池优化 | 在开启设备默认优化和冻结的情况下采集 OOM 与任务状态。由系统决定实际重要性和恢复时机。 |
| 取消、暂停及系统任务管理器停止 | 检查进度不再更新，队列保留合理状态，用户操作后才能继续。另测同一设备上的强行停止。 |
| UIDT 拒绝与前台服务超时 | 验证仅当前可见操作能启动降级服务，检查 `dataSync` 类型、同一队列没有重复执行，以及超时后释放服务。 |
| 机型与系统 | Android 13 或更早用于验证旧路径。Android 14、15、16、17 和 OriginOS 7 真机或对应系统镜像均需执行前述场景。 |

Android 官方参考见 [UIDT 指南](https://developer.android.com/develop/background-work/background-tasks/uidt)、[JobService API](https://developer.android.com/reference/android/app/job/JobService)、[前台服务超时](https://developer.android.com/develop/background-work/services/fgs/timeout)、[Android 16 AOSP JobService](https://android.googlesource.com/platform/frameworks/base/+/refs/heads/android16-release/apex/jobscheduler/framework/java/android/app/job/JobService.java)。
