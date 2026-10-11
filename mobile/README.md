# ImageFind Mobile

ImageFind 的 Flutter Android / iOS 客户端。客户端只连接后端 `/api/v1`，不依赖或复用 Web 前端代码。

## 本地运行

```powershell
C:\Users\nanxun\Documents\flutter\bin\flutter.bat --no-version-check pub get
C:\Users\nanxun\Documents\flutter\bin\flutter.bat --no-version-check run
```

首次启动后填写已开启“直接 Web/API 访问”的 ImageFind 地址。局域网地址可以使用 HTTP，公网地址必须使用 HTTPS。

## 已实现

- 安全会话：服务发现、首次设置、登录、CSRF、加密凭据存储
- 自适应界面：手机底栏、平板导航 Rail、宽屏双栏
- 首页、搜索、资料库、人物、合集、个人与服务工作台
- 文字搜索和图片 multipart 搜索
- 原始 Range 播放、HLS 回退、进度同步和收藏时刻
- 设备视频分块上传：可多选批量、默认 2 并发、整文件夹递归导入
- 分块级自动重试与退避、断点续传、暂停/继续/取消与批量控制
- 本机 `.part` Range 续传下载、Drift 状态持久化和离线播放
- SSE 断线重连及核心 Riverpod 数据刷新

## 上传队列

- 只支持可写数据源：客户端按服务端 `StorageService` 的判定（`config.writable`、
  AList 直连、OpenList 原生）过滤，只读目录不会出现在目标列表里。
- 先选目标与同名策略，再选择视频；选择过程会显示“正在读取所选视频”，因为
  Android 与 iOS 的 `file_picker` 都会在返回前把整份文件复制进应用沙箱。
- 队列持久化在 Drift（`upload_entries`，schema v3）。应用被杀掉后重新打开会按服务端
  已确认的 `received_chunks` 继续，不会重传已收分块；源文件确实丢失时才提示重新选择。
- 每个分块最多发送 4 次（1s / 3s / 7s 退避 + 抖动），只对可重试错误重试；400（配额、
  只读、分块大小）和 409 直接失败并展示服务端文案。分块带 `X-Chunk-SHA256`。
- Android 由原生宿主管理独立 Flutter 后台引擎，切后台或锁屏继续传输；Android 14+ 使用
  UIDT，较旧版本使用 WorkManager 前台任务。上传和下载合计最多两个并发，通知提供暂停、取消
  和打开传输中心。全部暂停或完成后释放执行资源。iOS 仍在回到前台后续传。
- 传输中心上传页在有任务活动时每 2 秒自动刷新（服务器阶段转存时），只有本地队列在
  传输时降频到 8 秒，全部结束后停止轮询；SSE `jobs` 事件会立即触发一次刷新。
- 取消上传默认同时删除服务器任务，释放服务端暂存配额；服务器已进入入库或提交阶段时
  会返回 409，客户端原样提示。

## 批量上传与整文件夹上传

- **多选批量**：一次选择多个视频，逐个建立持久化队列行后按并发度上传，默认 2 个并发
  （`DeviceUploadController.defaultUploadConcurrency`）。并发数可注入，单测覆盖 1 与 2。
- **批量汇总**：传输中心上传页顶部显示 `本批 n/总 · 已完成 · 进行中 · 失败 · 已取消`
  与按字节的总进度，并提供「全部暂停」「继续失败项」「全部取消」。取消会二次确认，
  并同时删除服务器已接收的分块与本机暂存副本。
- **子目录保留**：整文件夹上传会把所选目录树映射到服务端 `relative_path`，第一层成为
  合集、更深层成为章节/小节，因此导入后仍保持原有结构。
- **整文件夹上传（Android）**：通过 Storage Access Framework 选目录，递归读取其中所有
  视频（按服务端支持的扩展名过滤），再由原生代码把每个文档直接拷进应用暂存目录，
  不经过 MethodChannel 传输数据，也不需要任何存储权限。授予的目录授权会被持久化，
  因此应用被杀掉后排队中的文件仍可继续暂存。
- **iOS**：尚未提供目录读取桥接，入口会自动隐藏；调用会返回「当前平台暂不支持整文件夹上传」。
- 文件夹导入不依赖 MediaStore 索引：SAF 直接读取文件系统，刚复制进去、还没被相册扫描到的
  视频同样可以上传。

### 已知取舍

- 并发 2 是为手机拍摄的片段批次设计的：服务端仍单并发转存，且每个进行中的任务在创建时就
  预留完整大小的暂存配额，并发过高会更快撞上 `IMAGEFIND_UPLOAD_STAGING_GB` 上限。
- 暂存副本放在应用支持目录（`upload_queue/<key>/`），这样应用重启后仍可续传。
  iOS 上如果设备备份恰好在传输中执行，副本可能进入备份；任务结束或取消后立即删除。
- 本次后台机制仅支持 Android；iOS 后台挂起后不会继续传输，回到前台自动续传。
- 上传目标目录固定为数据源根目录（文件夹导入除外），暂不支持在 APP 内选择子目录。
- 失败或暂停超过 7 天的暂存副本会在启动时清理，并把该行标记为需要重新选择文件。

## 验证

```powershell
C:\Users\nanxun\Documents\flutter\bin\flutter.bat --no-version-check analyze
C:\Users\nanxun\Documents\flutter\bin\flutter.bat --no-version-check test
C:\Users\nanxun\Documents\flutter\bin\flutter.bat --no-version-check build apk --debug
```

Android APK 输出到 `build/app/outputs/flutter-apk/app-debug.apk`。iOS 编译、Simulator 截图与签名必须在 macOS 上完成。


## Android 后台传输

默认只使用 Wi-Fi（包括没有互联网的 NAS 局域网），也支持以太网。传输中心 Wi-Fi 按钮修改新任务
默认网络策略；点击具体任务后可为该任务开启移动数据。用户暂停/取消保持暂停/取消，不自动恢复。

队列保存服务器和管理员账号归属、网络策略、调度标识和中断原因；切换服务器/退出登录先停止旧
执行器。登录失效需重新登录。凭据使用系统安全存储，不写入任务数据库。当前直连服务端每服务器
只有一个管理员账号，因此账号归属为该服务器的 `admin`，不以轮换的 cookie 作为账号身份。

每个上传确认分块立即持久化，恢复时查询服务器分块状态。下载以实际 `.part` 长度恢复，并核对
ETag/修改时间、长度或直连内容哈希/加密 nonce；不能证明是同一版本时从头下载。加密块保持认证
校验与边界对齐，有服务端 SHA-256 时完成后再次校验。SQLite 使用 WAL、锁等待和 FULL 持久写入。

界面进度最多五次/秒，通知及普通下载进度写入最多一次/秒；终态和确认分块立即保存。SAF 复制只在
完整写入、同步成功后原子提交；中断的 `.part` 副本不会作为完整上传使用。

系统仍可能回收/停止任务。强行停止、关机和断网期间不能保证持续传输，重新打开应用后会重新调度
保留的任务；系统网络约束恢复后可自动调度。继续通知通过打开应用完成。NAS 已接收后的转存、入库
和 NAS 后台下载由服务器继续执行，与手机进程无关。厂商省电策略需要实机验收。

旧版 WorkManager 另配持久化网络唤醒任务，避免普通重试退避导致重连后长时间等待。
Android 9–13 可指定不要求互联网验证的 Wi-Fi/以太网约束；Android 7–8 的网络唤醒 API
较粗，NAS-only 网络仍以 WorkManager 持久化重试作为后备，恢复时间可能较长。
API 兼容边界参见 [Android JobInfo.Builder](https://developer.android.com/reference/android/app/job/JobInfo.Builder#setRequiredNetwork(android.net.NetworkRequest))。

本次 Android 实际验收范围及尚未覆盖场景见 [ANDROID_ACCEPTANCE.md](ANDROID_ACCEPTANCE.md)。GPU 画面输出初始化失败时会自动尝试 MediaCodec 画面直出；软件解码和服务器兼容预览仍可手动选择。
