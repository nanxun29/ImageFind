# GitHub Actions 构建

入口：<https://github.com/nanxun29/ImageFind/actions>。每种产物可单独手动构建，`Build all deliverables` 可一次构建全部安装产物。iOS 不在本次配置内。

| 工作流 | 产物与验证 |
| --- | --- |
| Android APKs | 主 App、独立传输 App 的 release APK；默认 ARM64，可选 ARMv7/x86_64 与 AAB；静态分析、Flutter/Android 测试、签名、包名、版本、原生库和 16 KB ZIP 对齐检查 |
| fnOS FPK | x86_64 FPK，含离线 Python 核心依赖与备用运行时；官方 fnpack 构建、归档结构与校验和检查 |
| Main service Docker | linux/amd64 主服务镜像；容器启动检查、可下载镜像归档，并可推送腾讯云 CCR |
| Linux transfer Docker images | 原生 amd64/arm64 构建，含 Go、真实 7-Zip 和 Web 测试；容器启动检查、镜像归档；两种架构都成功后发布多架构标签 |
| Optional development packages | 手动可选：前端静态包、Python wheel/sdist、当前提交源码包；并运行后端定向单元检查和前端检查 |

安装产物按相关路径变更在 `main` 自动构建；`v*` 标签触发全部安装产物构建。开发包不随普通提交自动生成，也不默认包含在“一键构建全部”中。

每次运行的 Artifacts 包含 SHA-256 清单和 `BUILD.json`（源码提交、项目版本、运行编号和重跑编号）。Android/FPK 保留 30 天，Docker/开发包保留 14 天。APK、FPK 与 Docker 离线镜像归档还会自动发布到 GitHub Releases 并同步到 OpenList；开发包不自动发布。

## Releases 与 OpenList

APK、FPK、主服务 Docker 和传输端 Docker 工作流都包含 `Publish Releases and OpenList` 收尾作业，构建和发布显示在同一次运行内。各工作流仅发布自己的产物；Docker 镜像仓库推送失败时，仍可发布已经完成验证的离线包。`Build all deliverables` 会关闭子工作流的重复发布，等四类核心构建结束后统一发布一次。发布失败会反映在原构建工作流的状态中。

`publish.yml` 作为这些作业调用的共享模板，不再通过 `workflow_run` 自动另起运行。Actions 页面保留的 `Republish existing artifacts` 仅供手动填写原始构建 `run_id` 补传，无需重新构建；可选 `products` 用空格分隔指定产物键，留空处理全部安装产物。发布前检查下载 ZIP 摘要、文件 SHA-256 清单、源码提交、仓库、构建编号及重跑次数。内置发布只允许处理当前运行、当前提交和显式指定的产物；手动补传要求源构建已经结束。只处理本仓库 push 或手动构建产生的已验证产物，不执行下载内容。

每次构建使用 `build-运行ID-r重跑次数` Release 标签，显示版本为 `项目版本-build运行ID-r重跑次数`。自动构建发布为预发行版，不覆盖稳定版 Latest。一次 `Build all deliverables` 的产物归到同一个 Release；单独工作流各有一个 Release。Releases 是扁平目录，文件名会添加软件、平台和架构前缀，并生成对应文件名的 SHA-256 清单。

OpenList 配置 `OPENLIST_USERNAME`、`OPENLIST_PASSWORD` 两项 Actions Secrets；凭据不进入仓库或产物。上传位置固定为：

```text
/yidongpan/构建产物/ImageFind/软件名称/项目版本-build运行ID-r重跑次数/平台/架构/包文件
```

| 产物 | 软件名称 | 平台 | 架构 |
| --- | --- | --- | --- |
| 主 App APK | ImageFind | Android | arm64-v8a；多架构 APK 为 universal |
| 独立传输 App APK | ImageFindTransfer | Android | arm64-v8a；多架构 APK 为 universal |
| FPK | ImageFind | fnOS | x86_64 |
| 主服务 Docker 离线包 | ImageFind | Linux | amd64 |
| 独立传输 Docker 离线包 | ImageFindTransfer | Linux | amd64、arm64 分目录 |

OpenList 附带构建信息、校验和及相应安装说明。APK、FPK 和镜像包通过 SimpleHttp 下载任务从本仓库公开 Release 拉取，成功转存后删除服务端临时下载文件。发布器轮询到文件真正写入网盘、确认大小后恢复原包名；不向 OpenList 发送 GitHub Token。只接受本仓库公开 Release 链接，若将仓库设为私有，需要先调整此传输方式。构建信息、校验清单等小文件继续流式上传。失败可从发布工作流重跑，已有同大小文件会跳过，大小冲突的安装包不会覆盖。Docker 归档先保存到 Actions Artifacts，腾讯云推送随后进行，因此即使仓库推送失败，也能发布已经完成验证的离线包。

为避开服务器连接 `github.com` 首次跳转时的 EOF，Action 先解析公开文件的短时 CDN 下载地址，只接受 GitHub 的 HTTPS 文件 CDN。解析不携带 GitHub 或 OpenList 登录凭据；下载地址中的签名不写入日志。补传按同一文件的 CDN 路径及目标目录复用活动任务，不受下载签名更新影响。

当前服务器为 OpenList v4.2.6，普通大文件下载遇到 EOF 会从头重试。因此，大于 128 MiB 的 Docker 归档在 OpenList 中使用 64 MiB 分卷，GitHub Releases 同时保留原始整包及分卷。APK、FPK 和较小的 Docker 归档保持单文件。分卷附带 `IMAGE-PARTS.json`、完整校验清单和 `load-image.sh`；下载该架构目录的全部文件后，在 Docker 主机执行：

```sh
bash load-image.sh
```

脚本校验所有文件并流式导入 Docker。最多同时同步 3 卷；重跑会复用同源、同目录下正在下载的任务，已上传的分卷会跳过，只重试未完成的卷。`SOURCE-SHA256SUMS.txt` 保留原始构建校验信息。

单个安装包的服务器拉取最多等待 120 分钟，完整发布作业最多 300 分钟，为“一键全部”同时同步多种大包预留时间。超时后仍需查看 OpenList 后台任务；已完成下载的文件在重跑时会直接核对大小并恢复原包名。

补传修改过工作流文件的旧提交时，GitHub 可能禁止默认 Actions Token 新建该提交的标签。此时由仓库维护者先执行 `git tag build-运行ID-r重跑次数 源码SHA` 和 `git push github 标签名`，再重跑发布；发布器会核对标签指向准确的构建源码。

## Android 签名与版本

在仓库 Settings → Secrets and variables → Actions 配置以下 Secrets：

- `ANDROID_KEYSTORE_BASE64`：现有 keystore 的 Base64 内容。
- `ANDROID_STORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`：现有签名配置。
- `ANDROID_CERTIFICATE_SHA256`：预期签名证书的 SHA-256。

缺少密钥时构建明确失败，不生成替代身份。密钥只恢复到 runner 临时目录，结束时删除，不写入仓库或产物。当前交付沿用历史测试签名，不属于新的生产签名身份。

Android 版本名来自各 App 的 pubspec，CI versionCode 为 `5000 + 源码提交总数 × 100 + run_attempt`，高于本地已交付的 4005。fnOS 在 manifest 版本末段追加 `源码提交总数 × 100 + run_attempt`。这样单独构建和“一键全部”使用相同的版本编号基础，不受不同工作流各自运行序号的影响；源码版本号不在构建期间改写。

## 腾讯云镜像推送

目标仓库固定为：

- 主服务：`ccr.ccs.tencentyun.com/nanxun111/imagefind`
- 独立 Linux 传输端：`ccr.ccs.tencentyun.com/nanxun111/imagefind_transfer`

配置 `TENCENT_CCR_USERNAME` 和 `TENCENT_CCR_PASSWORD` 两项 Actions Secrets。用户名和密码来自腾讯云个人版镜像仓库的 Docker 登录指引，不是 GitHub Token。

相关 `main` 提交自动推送；手动构建默认开启 `publish_registry`，也可关闭以只生成归档。主服务发布不可变的 `build-运行ID-重跑次数` 标签和 `latest`；传输端先发布带 `-amd64`、`-arm64` 后缀的构建标签和 `latest-amd64`、`latest-arm64`，等两种架构校验成功后再合并为同一构建标签及多架构 `latest`。

与已验证的 ProxyGate 工作流一致，镜像直接由 BuildKit 推送。流程先加载本地镜像完成启动验证、保存离线包，再复用同一 builder 的构建缓存推送；源码和构建参数保持一致。海外 runner 到腾讯云的层上传较慢，主服务推送上限为 300 分钟，传输端每架构 180 分钟。超过上限时明确失败，离线包仍保留在 Artifacts 并可发布到 Releases/OpenList。

例如：

```sh
docker pull ccr.ccs.tencentyun.com/nanxun111/imagefind:latest
docker pull ccr.ccs.tencentyun.com/nanxun111/imagefind_transfer:latest
```

Docker 归档下载后可使用 `docker load -i 文件.tar.gz` 导入；传输端归档附带 Compose 模板，仍需按模板配置本地挂载目录和管理员密码文件。

## 构建环境与边界

外部 Actions 固定到已核对的提交 SHA。Flutter 固定 3.41.0，Android 使用 JDK 21、SDK 36、NDK 28.2 与 CMake 3.22.1。fnOS 从固定官方地址下载 fnpack 1.2.3 和 Python 3.12 备用运行时，并校验固定 SHA-256；核心 wheel 按仓库锁文件准备。Docker 构建在 GitHub runner 使用公开上游源，不依赖 Jenkins 内网配置。

主服务 Docker 当前只支持 amd64，匹配现有 PostgreSQL/pgvector 打包方式；Linux 传输端支持 amd64/arm64。Actions 自动测试不替代 Android 真机、NAS 安装、真实网盘上传和目标设备验收。AI 模型权重需要独立来源与存储空间，本次不自动下载或重新分发。
