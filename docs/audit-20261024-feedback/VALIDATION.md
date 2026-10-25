# 本轮验证记录

范围为用户提供的 15 项截图与功能反馈。以下为本地自动化与构建证据，未执行用户设备、iOS 或生产 NAS 实装。

- 主 App：全量测试 247 项，246 项通过，1 项暴露视频选择器在横屏键盘状态下的真实溢出；修复后针对 29 项回归全部通过，覆盖原失败项。全量日志 `mobile-tests-final.log` 与最终复验 `mobile-accepted.log` 保留原始结果。
- 主 App 静态分析：`mobile-analyze-accepted.log`，无问题。
- Web：最终播放器与截图交互 36 项均有通过证据（`web-accepted.log` 的 35 项与 `web-final-retry.log` 的筛选列表下一集复验）；上传可靠性 5 项通过（`web-tests.log`）；账户页面中的 OIDC 配置在 1440px、390px 下读写与密钥保留 2 项通过（`web-final-retry.log`）。共 43 个不同测试案例。
- 后端：文件夹实际保留 `目标/Trip/a/clip.mp4` 路径，以及既有普通分块上传、下载、两种清理流程，共 3 项通过，见 `backend-upload-tests.log`。数据库使用仅本机可访问的临时 PostgreSQL，测试后已清理。
- Python 检查与格式检查通过，见 `python-lint.log`、`python-format.log`。Web lint 通过，见 `web-lint-accepted.log`。Web 生产构建及 FPK 内容校验通过，见 `fpk-build.log`、`fpk-verify.log`。

关键验证：

1. 离线从正常首页、资料库、详情自动使用已有内容；真实连接中断触发缓存回退，明确 401 不会被缓存掩盖；恢复登录先显示正常界面，再完成后台验证。
2. App 视频选择在 390px 竖屏、横屏与键盘遮挡场景中保持确认、关闭可达，选择状态经过旋转仍保留。
3. Web 320–844px 播放器底部五个触控按钮不重叠，下一集位于播放按钮右侧；Web/App 锁定、解锁与底部播放布局按反馈调整。
4. 浏览器真实目录输入递归选取两个子目录的同名视频，分别保留路径，并提示跳过非视频文件；服务端落盘不插入日期/哈希层级。
5. 收藏等筛选列表按当前已加载列表顺序切换，到列表末尾禁用下一集；合集使用完整合集目录。

截图证据位于 `dist/feedback-20261024`、`dist/mobile-player-controls`、`dist/oidc-preview`。历史失败日志保留，不能把它们单独当成最终通过日志。

`source-hashes.json` 记录本轮包构建输入，完成构建后已再次核对，185 项输入均一致。安装包验证结果单独存入对应的 `.verification.json` 与本轮发布清单。

构建依赖下载缓存已保存在 `.tools/android-native-deps/media-kit-1.1.7/`（本地忽略目录）。`native-dependency-provenance.json` 记录官方 URL、原版本校验值与 SHA-256；四份依赖均匹配声明值，新 APK 三种架构的 mpv 库也与已验证旧包逐字节一致。首次构建在下载处暂停后补齐缓存，成功构建见 `mobile-build-accepted.log`，初始日志不作为构建成功依据。

代码仓库保留整改文档、结构化验证结果与复验代码；原始运行日志、截图、构建符号映射及安装包作为本地验收产物保留，不随源代码提交。本文日志名用于对应本地留存证据。
