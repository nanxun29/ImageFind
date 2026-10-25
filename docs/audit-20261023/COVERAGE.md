# 功能与验证覆盖矩阵

“已运行”表示相关自动测试执行过，不等同于该模块所有行为通过。详细单例结果以原始日志为准。以下均未在用户 NAS 上执行业务写入。

|用户流程 / 子系统|后端证据|Web 证据|App 证据|结论与缺口|
|---|---|---|---|---|
|首次配置、密码登录、会话、Token|test_api、test_database_and_auth；401/403 探针|登录表单回归；切换壳层测试存在旧 DOM 断言失败|session_persistence、app_boot、api_contract|基础自动化覆盖；NAS HTTP 登录/读取/退出成功，HTTPS 未验；F06/F15|
|OIDC、设备续期与撤销|test_identity、test_identity_options|OIDC 登录/设置测试|会话恢复与服务切换测试|mock 身份提供方；真实 IdP 未验收|
|来源接入与权限|test_sources、test_openlist_client、test_direct_access|来源管理与资料库测试|storage_locations、library_workflows|本地/远端桩覆盖；真实 WebDAV/AList 内容操作未验|
|扫描与索引安全|test_scan_safety、test_inference_recovery、test_jobs_uploads_maintenance|任务中心测试，部分文案/结构断言失败|工作台及任务相关组件测试|空扫描/异常恢复有测试；真实 AI、大库扫描吞吐未测|
|目录浏览、分页与内存|test_catalog_pagination；10k/100k 实测|auto-load 等；旧加载更多断言失败|paged_catalog、catalog_memory、catalog_optimization|确认深分页性能缺陷；F01|
|文字、图片、人物搜索|test_text_and_subtitles、test_search_scheduling、test_tags_and_state|首次/追加搜索恢复、图片重试；重复重试按钮|home_feed、tag_ai、person_management|真实图像模型质量未评；图片真实格式缺陷 F05|
|播放、跳转、画质与 Range|test_api、test_playback_quality、test_download_proxy|播放器 mock 及真实 VP8；桌面真实帧超时待查|player_surface、media_engine、direct_playback_worker|后端真实 FFmpeg 测试跳过；真机解码、HLS 与公网网络未验|
|封面与视频资料|test_recognition_and_covers（通道旧断言失败）、test_cover_workflow、test_mobile_video_details|封面、资料编辑及局部刷新测试|video_details、bulk_cover、video_organize；大字截图|现有功能有较多覆盖；失败断言后续流程未完成|
|上传、转存、去重、恢复|test_uploads_and_storage、test_upload_transfer_regressions、test_upload_history_cleanup；一个硬编码目标路径测试失败|upload-reliability、transfer-metrics；旧文案/指标断言有失败|upload_engine、upload_store、background_transfer；原生调度与哈希 8 测试|真实锁屏/系统回收/大视频未测；去重失败用真实 key 复核后才闭环|
|下载、暂停、续传与离线|test_resources_downloads_delete、test_direct_access、test_transfer_history|传输中心与播放器测试|download_controller、download_validation 相关测试、offline_database|本地和服务桩覆盖；真实下载吞吐未测|
|合集、标签、人物整理|test_library_workflows、test_upload_collections_markers_webdav、test_tags_and_state|library-workflows、person-category-corrections；选择器旧名称失败|library_workflows、person_management、video_organize|部分 Web 失败未闭环；不能宣称双端全部通过|
|收藏、历史、进度|test_tags_and_state、test_profile_series_models_usage|个人页、播放恢复、收藏回归|favorites、home_feed、catalog_views|mock 状态覆盖；生产一致性未验|
|删除、回收站与存储|test_resources_downloads_delete、test_storage_locations_content、test_io_governor_remote_cache（旧桩失败）|storage-locations；旧设置入口断言失败|storage_locations、video_details 删除确认|危险操作测试仅合成数据；真实库未操作|
|备份与恢复|test_backups 全组通过，包括错误密码、篡改、部分插入回滚、非空恢复保护|Web 表单/下载相关测试|backup_download|核心自动化覆盖；跨实际 fnOS 版本恢复未验|
|资源治理、诊断、缓存|test_resource_pause_lanes、test_job_lanes、test_runtime；SSE p95 探针|任务/资源设置测试有漂移|transfer_progress、update_coalescing 等|F07；生产后台负载争用未测|
|安装、升级与依赖|test_fnos_lifecycle、test_fnos_dependency_script、test_runtime；依赖扫描|构建通过，npm 扫描|Flutter analyze/test，Android 编译及原生测试|glibc2.28/Python3.12/PG17、正式签名及 iOS 构建仍需验收|

## 安全检查边界

已查阅认证依赖、网关 UDS 身份边界、Token scope、会话撤销、CSRF、OIDC 签名/issuer/audience/nonce/允许名单、路径规范化、本地路径越界保护、上传配额、备份完整性与事务回滚。部分由现有自动测试验证，部分为代码审查，不是覆盖所有输入组合的渗透测试。

`routes.json` 的 handler_mentions_auth 只是静态文本线索：路由级 Depends、自定义 WebDAV 验证、内部媒体令牌、公开登录端点均需另行分析。false **不代表未授权漏洞**。直传 App 不在范围内，但共享后端的路由声明仍列在清单中。

没有把管理员配置本地目录/内网远端来源的正常能力直接报告成 SSRF。未验证未知来源攻击、真实 IdP、生产代理和网盘的全部信任边界。

## 视觉证据

- Web：五种宽度、深浅主题首页，共 10 张合成数据截图；浏览器测量未发现这些首页的横向溢出。
- App：手机/平板、深浅主题，搜索外壳与双倍字号编辑页，共 8 张测试渲染图。编辑页中文及图标可读；搜索底栏子主题的测试字体仍不完整，不用于判断真实设备中文显示。
- 未开展真人易用性研究、完整屏幕阅读器验收或 iOS 真机检查。单上下文审计也不能替代独立设计评审。

## 验证环境故障处理

- Flutter 初次测试与 Playwright 首次启动受代理/本地连接环境影响；清除对应进程代理后重新完整执行，初次日志保留但不计作产品失败。
- Android 首次 offline 构建缺少 JUnit；联网取得依赖后 8 项测试通过。
- npm 镜像的安全接口返回 NOT_IMPLEMENTED，官方源扫描成功。
- 本轮中临时目录与审计 Docker 容器在环境切换后已不存在；报告与测量文件保存在仓库中。再次运行性能探针需重新建立隔离容器和合成数据，不能连接生产数据库。

## NAS 最终只读抽查

公开状态接口返回 0.5.68/direct。一次登录后顺序读取 auth/me、sources、videos?limit=24、collections、tag-groups，均 200，最后退出 200。仅保存返回数量与耗时：来源 1、视频页 24、合集 18、分类组 1；不保存名称、ID、真实路径或响应正文。没有搜索、播放、下载封面、扫描或修改资料。见 nas-readonly-results.json。
