# 主 App 多层级合集

主 App 按“合集 → 多级分组 → 图片／视频”逐层展示。页面提供路径、新建分组、添加媒体、移动、重命名和封面入口；删除分组提升其子项，移除媒体只解除该合集引用。

排序是客户端显示偏好，使用 SharedPreferences 按服务器、账号和节点 ID 保存。合集列表提供顶层默认值，各层继承父层，也可独立覆盖或恢复继承。支持默认位置顺序、名称自然排序、加入时间和更新时间；自动排序分组在前、媒体在后。排序参数随目录请求发送，不修改服务器位置或保存排序偏好。

图片切换与视频连续播放限定当前层级。媒体队列覆盖当前层全部分页，视频播放队列排除图片。

## 新接口

- `GET /api/v1/collections/{id}/directory`：`parent_id`、`sort=default|name|added|updated`、`descending`、`media_type=all|video|image`、`cursor`、`limit`（1–100）。返回 `collection`、`breadcrumbs`、直属 `items`、`total` 和 `next_cursor`。媒体节点附带 `video` 兼容记录，分组带子树媒体数量与封面。目录内容或排序变化使旧游标返回 409，客户端刷新后重试。
- `GET /api/v1/collections/{id}/cover/candidates`：可选 `group_id`、`cursor`、`limit`，分页展示该层及后代媒体中的人物完整画面。
- `POST /api/v1/collections/{id}/cover`：可选查询参数 `group_id`，multipart 文件 `file` 或字段 `frame_id` 二选一，返回 202 和封面任务 ID。上传限制沿用视频封面校验。
- `GET /api/v1/collections/{id}/cover/pending`：恢复未结束的任务，通用 `jobs/{id}` 接口查询处理结果。
- `GET` / `DELETE /api/v1/collections/{id}/cover`：读取自定义 WebP 封面或恢复默认，同样使用可选 `group_id`。

封面生成复用现有 cover 任务队列及资源调度，失败保留原封面。已提交封面是独立快照，不随来源媒体删除或重新识别而失效。复制分组保留已提交封面；同一张不可变图片可被多个分组引用。

数据库 schema 升至 36，新增 `collection_covers`，不重建层级关系或改写既有顺序。完整备份逻辑 schema 升至 9，保留旧版恢复支持；封面路径纳入存储迁移。旧合集详情和视频列表接口继续保留兼容语义。

## 验证

后端回归覆盖层级、620 项目录全量分页、自然排序、旧游标失效、人物候选范围、封面版本竞争与取消、分组复制、来源删除、旧版及完整备份恢复。主 App 测试覆盖逐层导航、排序继承及本地隔离、当前层图片队列、移动目标排除、合集编辑与删除、图片查看器及 320／390／840 宽度的深浅主题和大字体布局。

本地界面渲染截图输出到 `.artifacts/collections/`；真实 Android 设备、NAS 升级及账号环境仍需实装验收。本次源码变更未推送远程仓库。
