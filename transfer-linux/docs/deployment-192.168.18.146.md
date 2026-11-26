# ARM64 部署记录

日期：2026-11-22。

## 运行位置

| 项目 | 值 |
|---|---|
| 地址 | http://192.168.18.146:18080 |
| 主机 | Debian 13，aarch64，Docker 26.1.5 |
| 镜像 | `imagefind-transfer-linux:0.1.1`，ARM64 |
| 镜像 ID | `sha256:c8fd11456cc6aaee598d11813126014774478ab63a2e91806e3044217db56b07` |
| 源码与 Compose | `/home/nanxun/imagefind-transfer-linux-0.1.0/transfer-linux` |
| Compose 项目 | `imagefind-transfer` |
| 容器 | `imagefind-transfer-transfer-1` |
| 管理目录 | `/home/nanxun/imagefind-transfer-files` → `/files` |
| 持久卷 | `imagefind-transfer_transfer-data` → `/data` |
| 初始密码文件 | Compose 目录下 `secrets/admin_password`，权限 0600 |

网页使用管理员密码登录，不需要 Linux 用户名。密码未写入此记录；之后可在设置中修改。媒体库、云盘及远程文件协议连接由用户在设置中添加。

## 已验证

- 原生 Linux CGO／libsmb2 编译；完整 Go 测试通过，包含 ZIP／7Z／RAR、加密 7Z、目录重命名边界及剪切恢复相关测试。
- Vue 的 5 个客户端契约测试和生产构建通过。
- 部署接口：登录与 CSRF、分片上传及完整 SHA256、同名改名、复制、校验后剪切、原件下载、ZIP 虚拟目录及整文件夹解压。
- 实际 Chrome 访问局域网 HTTP：登录、WebAssembly 文件哈希与上传、UUID 回退后的复制／粘贴、下载内容一致；没有浏览器运行时错误。
- 容器内 PNG、HEIC 预览通过；HEIC 使用实际编码文件调用预览 API 验证。
- 容器重启后原会话仍有效，数据卷和凭据正常恢复。配置 `unless-stopped`，运行 UID/GID 为 1000，根文件系统只读。
- 验收生成的文件及任务记录已清理，管理目录为空。

本次修复了 Linux 7-Zip 密码提示形式差异、Docker 忽略规则误排除启动目录、局域网 HTTP 的 UUID／复制路径兼容，以及浏览器哈希所需的 WASM CSP。

## 构建和运行限制

Docker Hub 直连超时，本次使用 `BASE_REGISTRY=docker.m.daocloud.io/library` 及该机已有 HTTP 代理作为构建参数。没有修改系统代理、Docker 全局配置或已有容器。

该机内核未启用容器内存限制能力，Docker 实际 `Memory=0`，因此 Compose 的 1 GiB 内存硬限制未生效。本次没有修改内核启动参数或重启主机；应用内图片解码资源限制仍按配置执行。

真实 SMB／WebDAV／SFTP 外部服务、真实 NAS／移动云盘账号，以及 amd64 镜像尚未在本次部署中验收。

## 运维

```bash
cd /home/nanxun/imagefind-transfer-linux-0.1.0/transfer-linux
sudo docker compose -p imagefind-transfer ps
sudo docker compose -p imagefind-transfer logs --tail=100
sudo docker compose -p imagefind-transfer restart
```

新增管理目录时修改 Compose 的挂载与 `TRANSFER_ROOTS`，然后执行 `sudo docker compose -p imagefind-transfer up -d --no-build`。备份必须保留完整数据卷，包含数据库和凭据密钥。


## 凭证与文案更新（2026-11-22）

- 连接列表提供“修改凭证”，支持用户名、密码、SSH 私钥和移动云盘 Authorization；控制台密码在“登录与安全 → 修改登录密码”中更换，并校验两次输入。
- 验证失败保留原凭证；留空保留现有值；SFTP 更换认证方式时清除冲突的旧认证项。管理员密码修改会撤销旧会话。
- 移除文件页、传输页、登录页和设置主页面上的部署／实现说明。连接、主机目录、登录与安全分组展示，其余说明放到帮助。
- Go 凭证轮换及旧会话撤销测试、前端构建、桌面和小屏界面检查通过。
- 线上 Chrome 使用临时 WebDAV 连接实测：错误凭证拒绝、修改后持久化、后续浏览使用新凭证。临时连接和验证服务已清理，现有登录密码与连接配置未修改。

## 四端文案清理更新（0.1.1）

- 移除文件与任务空状态的常驻操作教学，文件栏底部显示实际项目数量。保留必要状态、错误恢复与剪切后果提示。
- ARM64 镜像构建、Go 测试和 Vue 客户端契约测试通过；服务健康检查返回 `0.1.1`。原数据卷、连接配置与登录密码保持原值。
- 从部署容器提取公开前端资源，在隔离 API fixtures 下检查 1440 和 390 宽度、深色模式与两处指定文案消失，无浏览器运行时错误。该项不是线上真实账号文件操作验收。
- 回退镜像：`imagefind-transfer-linux:before-copy-cleanup-20261122`。构建日志位于源码目录上一级的 `build-copy-cleanup.log`。
