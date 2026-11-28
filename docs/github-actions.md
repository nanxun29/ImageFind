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

每次运行的 Artifacts 包含 SHA-256 清单和 `BUILD.json`（源码提交、运行编号和重跑编号）。Android/FPK 保留 30 天，Docker/开发包保留 14 天。产物会过期，不等同于永久 Release。不会自动创建 GitHub Release、发布 PyPI/npm 或连接真实 NAS/云盘账号。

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

相关 `main` 提交自动推送；手动构建默认开启 `publish_registry`，也可关闭以只生成归档。主服务发布不可变的 `build-运行ID-重跑次数` 标签和 `latest`；传输端先发布带 `-amd64`、`-arm64` 后缀的架构标签，等两种架构校验成功后再合并为同一构建标签及多架构 `latest`。

例如：

```sh
docker pull ccr.ccs.tencentyun.com/nanxun111/imagefind:latest
docker pull ccr.ccs.tencentyun.com/nanxun111/imagefind_transfer:latest
```

Docker 归档下载后可使用 `docker load -i 文件.tar.gz` 导入；传输端归档附带 Compose 模板，仍需按模板配置本地挂载目录和管理员密码文件。

## 构建环境与边界

外部 Actions 固定到已核对的提交 SHA。Flutter 固定 3.41.0，Android 使用 JDK 21、SDK 36、NDK 28.2 与 CMake 3.22.1。fnOS 从固定官方地址下载 fnpack 1.2.3 和 Python 3.12 备用运行时，并校验固定 SHA-256；核心 wheel 按仓库锁文件准备。Docker 构建在 GitHub runner 使用公开上游源，不依赖 Jenkins 内网配置。

主服务 Docker 当前只支持 amd64，匹配现有 PostgreSQL/pgvector 打包方式；Linux 传输端支持 amd64/arm64。Actions 自动测试不替代 Android 真机、NAS 安装、真实网盘上传和目标设备验收。AI 模型权重需要独立来源与存储空间，本次不自动下载或重新分发。
