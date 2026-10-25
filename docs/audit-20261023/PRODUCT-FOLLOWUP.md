# 产品整改复核与首批修复

> 2026-10-24 整改进展见 [IMPLEMENTATION.md](IMPLEMENTATION.md)。本文保留原始审计／首次复核时的事实与要求，不能据此判断当前代码仍未修复。

本记录补充原始审计，不覆盖原报告的测试基线。范围为主系统后端、Web 和 Flutter 媒体 App，独立 transfer-app 不在本轮范围。未修改生产数据、未部署。

## 本轮已修改

|问题|改动|范围|
|---|---|---|
|F09 搜索重复重试|首次/重新搜索失败只保留结果区重试；追加加载失败只保留列表底部重试，并说明已有结果可继续使用。保留原查询、图片和游标。|Web|
|整理弹窗恢复动作错误|读取失败提供重新加载并禁止保存；保存失败保留选择，主按钮改为重试保存；增加同步防重复提交保护。|VideoCard 使用的 VideoOrganizeDialog|
|来源扫描缺少结果反馈|显示提交中、提交失败或任务已创建；提交期间禁止同一来源重复请求；失败可就地重试。任务创建不表示扫描完成。|Web 媒体来源管理|

## 仍需整改（按优先级）

1. **发布前：性能与安全底线。** F01 深分页查询需要先截取本页 ID 再加载详情；F02 依赖公告需去重并按实际调用核定兼容升级；F03 Android release 仍使用 debug signing。原始证据和验收条件见 REMEDIATION.md。
2. **接口输入与诊断。** 登录密码仍无长度上限；上传搜索图片需校验实际解码格式；诊断 p95 应区分 SSE 生命周期与普通请求；静态资源缓存及 HTTPS cookie 策略需要落实。
3. **整理入口一致性。** VideoOrganizeDialog 的空分类/合集仍只有“请先创建”，需要创建并返回原操作的闭环。注意播放器中已有支持“创建并加入”的另一套合集弹窗，不能把它记录为全系统缺失，也不应再实现第三套独立流程。
4. **来源管理的可达性与状态关联。** 来源管理区当前接在媒体浏览器之后，长列表下需要额外滚动才能找到；本轮整页截图也被媒体列表占据。后续应使管理入口直接聚焦管理区，或复用现有独立面板，避免媒体列表自动追加推动管理内容。 来源、传输、入库、播放可用性、AI 可检索性应分别表达；复用现有任务中心，未知状态不推断为完成。需要核对后端关联字段后实施。
5. **App 身份与触控。** 首页头像仍固定“南”；自定义按钮需按 Android 48dp/iOS 44pt 核验。Web 721px 以上触屏控件也需要修正。
6. **回归与真实使用验收。** 旧审计中未归因的 Web 测试、桌面解码超时、后端失败用例仍待处理；真实设备后台传输、真实 AI/FFmpeg、读屏和用户任务完成率未验证。

## 验证记录

生产构建通过；针对性浏览器回归 **10/10 通过（21.3 秒）**；`git diff --check` 通过。新增 product-recovery.spec.ts 覆盖整理读取/保存错误、搜索追加失败、来源扫描失败与重复提交保护；沿用原有四个视口的搜索保留结果测试及图片搜索重试测试。

全量 lint 发现 5 个原有错误、7 个警告。App.tsx 中 3 个错误已对 HEAD 原文件复跑确认；另 2 个位于未修改的 PlaybackInformation.tsx、TagExamplesEditor.tsx。不可将本轮构建成功解释为全量 lint 或原审计所有测试通过。

复现命令（在 frontend 目录执行）：

```sh
NO_PROXY=127.0.0.1,localhost PLAYWRIGHT_BROWSERS_PATH=/tmp/imagefind-playwright-browsers npx --no-install playwright test tests/product-recovery.spec.ts tests/media-player-fixes.spec.ts --grep 'recovery|append failure|source scan|search keeps results|image search retry' --workers=2
```

本环境初次启动被沙箱端口限制拦截；授权运行后又遇到回环请求经过代理、浏览器缺失。为回环地址设置 NO_PROXY 并安装临时 Chromium 后测试通过。截图输出在 dist/ux-refinement，未更改原有视觉快照。生产构建仍有既有大包体积提示。

补充：来源扫描用例单独复跑 1/1 通过（6.9 秒）。整理弹窗手机/桌面截图已检查；来源卡片截图受长列表自动追加及滚动位置影响，未得到有效视觉证据，不将其计入视觉验收通过。来源扫描请求与状态断言通过不等同于管理入口可达性已经解决。

## 2026-10-24 实施结果索引

原“仍需整改”列表保留为历史优先级。当前完成项、部分完成项和发布阻碍以 [IMPLEMENTATION.md](IMPLEMENTATION.md) 的逐项台账为准；独立 AI 依赖的新命中见 [AI-SECURITY-FOLLOWUP.md](AI-SECURITY-FOLLOWUP.md)。
