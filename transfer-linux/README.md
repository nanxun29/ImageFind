# ImageFind Linux 传输 0.1.1

Go 后台服务与 Vue 3 控制台。传输在 Linux 主机执行，浏览器用于管理文件和任务。它不启动本地 ImageFind 媒体库、数据库或 AI 服务；媒体库功能通过现有 NAS API 接入。

## 功能

- 桌面双窗格，手机单栏切换或紧凑双栏；目录导航、路径跳转、搜索、排序、多选、复制、剪切、重命名、新建目录、删除、下载与媒体预览。
- 已挂载本机目录、WebDAV、SMB 2/3、SFTP。SFTP 首次连接必须确认主机 SHA256 指纹，指纹变化后停止连接。
- 浏览器文件／文件夹上传，8 MiB 分片、逐片及完整 SHA256 校验。中断后在传输页重新选择原文件续传；文件收齐后关闭浏览器不影响后台任务。浏览器目录选择器无法提供空目录，主机与远程目录操作保留空目录。
- 持久任务队列，两个并行任务组；暂停、继续、取消、失败重试、批次与子项结果。重启恢复未完成任务，同名自动改名或跳过，不覆盖。
- 本机 ZIP、7Z、RAR 虚拟目录、密码解锁、按需解压、整文件夹操作。RAR、加密包和只读位置仅支持复制；可写 ZIP／7Z 支持校验目标、重建、校验剩余内容、备份和替换的剪切流程。
- 媒体库登录、已有移动云盘授权导入与刷新、目录绑定验证、加密直传、合集目录映射；分别展示字节传输、系统登记及媒体分析状态。导入仅接受图片和视频，其他文件保留在来源。

## 在其他 Linux 机器构建

需要 Docker Engine、Compose v2 和 Buildx。构建双架构时需本机为对应架构，或已配置 QEMU/binfmt 的构建器。`arm64` 指 64 位 ARM，不包含 ARMv7。

在完整仓库或源码包解压后的根目录执行：

```bash
bash transfer-linux/scripts/build-images.sh
```

输出在 `dist/transfer-linux-0.1.1/`：amd64 和 arm64 的 Docker 镜像归档、SHA256、Compose 文件及本文档。每个架构都会编译原生 libsmb2 并运行 Go 测试；真实 7-Zip 测试在 Docker 构建中强制启用，失败即停止构建。7-Zip 下载校验固定 SHA256。

仅构建当前机器架构：

```bash
docker build -f transfer-linux/Dockerfile -t imagefind-transfer-linux:0.1.1 .
```

基础镜像仓库可通过 `--build-arg BASE_REGISTRY=仓库地址/library` 设置，默认 `docker.io/library`。需要构建代理时传入 Docker 的 `HTTP_PROXY`／`HTTPS_PROXY` 构建参数；这些参数不写入运行时配置。

导出独立源码包（不包含凭据、缓存和已有 App 安装包）：

```bash
python transfer-linux/scripts/export-source.py
```

## 部署

在目标机器载入对应架构归档，再准备 Compose 部署目录：

```bash
sha256sum -c SHA256SUMS.txt
docker load -i imagefind-transfer-linux-0.1.1-amd64.tar.gz
mkdir -p secrets files
umask 077
printf '%s' '替换成至少12字节的管理员密码' > secrets/admin_password
# 密码文件需让容器运行用户读取；默认 UID/GID 为 1000。
sudo chown 1000:1000 secrets/admin_password files
docker compose up -d --no-build
docker compose ps
```

默认只监听 `127.0.0.1:8080`，浏览器访问此端口。远程访问可使用 SSH 隧道，或通过 `TRANSFER_BIND=0.0.0.0` 开放监听并配置 HTTPS 反向代理。不要把管理员密码、云盘授权放进 URL 或镜像。

`TRANSFER_FILES_DIR=/srv/files` 指定宿主目录。需要多个位置时添加 bind mount，并修改 `TRANSFER_ROOTS`，例如：

```yaml
environment:
  TRANSFER_ROOTS: '{"工作":"/files","归档":"/archive"}'
volumes:
  - /srv/work:/files
  - /srv/archive:/archive:ro
```

目录必须存在，运行用户需有对应权限。只读挂载会禁用写入与剪切。不要挂载整个宿主根目录或 Docker socket。自定义 `PUID/PGID` 时须同步调整数据卷及密码文件权限。

首次启动从 secret 文件读取密码，之后保存在数据卷中；修改 secret 不会重置已有管理员密码。在设置中修改密码会撤销既有会话。

## 连接与媒体库

1. 在“设置”新建 WebDAV／SMB／SFTP 连接并测试。SMB URL 必须包含共享名；SFTP 支持密码或私钥及其口令。
2. 添加 ImageFind 媒体库地址及管理员密码，建立设备会话。
3. 导入已有移动云盘 Authorization；程序不提供云盘网页登录。授权失效时从设置更新授权。
4. 选择媒体库来源、云盘连接及目录，执行绑定验证。验证会上传小型探针并请求服务端完整校验，验证成功后将探针移入回收站。
5. 目标栏打开具体合集再导入；文件夹映射到合集分组。媒体库内部复制／移动操作处理合集引用。

媒体库需要支持当前仓库的 `media`、`direct-transfers`、绑定验证和 `verify-content` API。目标登记、合集归属及可信完整校验未确认时，剪切保留来源。设备自行声明的哈希不能授权删除。

## 恢复与边界

- `/data` 必须持久化。SQLite、加密凭据密钥、上传分片、任务载荷和归档快照都存放其中。停服务后备份整个卷；数据库和 `credentials.key` 必须一起恢复。密钥丢失时程序拒绝重新生成并覆盖旧凭据。
- 暂停和取消会保留已提交的目标文件，失败项可继续。归档回写失败保留原包；替换前在原目录保留 `*.imagefind-backup-任务ID` 备份，确认恢复状态后人工清理。
- 归档不支持分卷、嵌套递归、包内粘贴、重命名和独立删除；拒绝越界路径、链接、特殊文件、重复条目和异常膨胀。单条目上限 20 GiB，图片预览上限 256 MiB／6400 万像素。
- 加密归档不回写，避免重建时丢失加密设置。密码保存在加密凭据存储，不进入任务明文或命令行参数。
- 大文件不通过前端或 Go API JSON 传递。非可定位远程流的 Range 请求需要从来源读取并丢弃前缀，随机拖动视频可能较慢。
- 上传暂存和归档快照会占用数据卷空间；保留失败任务以便恢复。终止并移除上传会释放其分片；任务历史清理释放该任务的本地载荷。远程未提交 `.imagefind-*.part` 不自动删除，以免误删连接变更后的其他文件。
- 本版本不执行包内程序，不提供文件覆盖，不含本地 AI 分析器；媒体分析由已连接的 ImageFind 服务负责。

## 开发与验证

```bash
cd transfer-linux/server
go test ./... -count=1 -timeout 5m
go vet ./...
TRANSFER_TEST_7ZIP=/usr/bin/7zz go test ./... -count=1 -timeout 5m
cd ../web
npm ci
npm run build
```

不设置 `TRANSFER_TEST_7ZIP` 时，原生归档集成测试明确跳过，其他测试仍运行。Windows 开发编译不包含 SMB 原生实现；发布镜像必须使用 Linux、CGO 和 libsmb2。

两种架构分别执行 [验收清单](docs/acceptance.md)，尤其检查真实 SMB、云盘账号、密码归档与提交阶段杀进程。2026-11-22 已在 ARM64 Debian 13 主机完成构建、部署及核心流程验收，见 [部署记录](docs/deployment-192.168.18.146.md)；amd64 和真实云盘账号验收仍待完成。

依赖许可及 libsmb2 对应源码随镜像放在 `/app/web/licenses/`。现有 Android 和主 App 源码不因这个独立程序而改变。
