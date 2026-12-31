# ImageFind 自动化 API

在 Web 的「设置 → 访问凭据」创建自动化 Token，按脚本所需操作勾选权限。通过现有直连地址发送 `Authorization: Bearer <token>`。令牌只在创建时显示一次，可以从同一页面撤销。

访问 `/api/docs` 获取交互文档，或读取 `/api/openapi.json` 生成客户端。开放路由的 OpenAPI 操作包含 `x-automation-scope`，请求体、查询参数及响应状态以对应操作为准。管理员还可从 `GET /api/v1/tokens/automation-scopes` 读取机器可读清单。

## 调用约定

- 业务 ID 从列表或创建响应读取。列表分页使用接口返回的游标。后台搜索结果的 `next_cursor` 是整数，`null` 表示结束。
- 附带标签、演员或合集的复合写入需要相应权限。例如编辑视频资料中的 `tag_ids` 同时需要 `catalog:write` 和 `tags:write`。加入合集时可传 `unassigned_only: true`，遇到已有归属返回 `409`。解散合集会解除成员关系并保留原件。
- 回收站查询、移入及恢复各按读取或写入权限授权。永久清理另需 `trash:purge`。已有部分批量接口逐项执行并返回结果，客户端应按响应重试失败项。
- 搜索提交、合集创建与成员加入、合集复制或移动、时间点创建、来源扫描、服务端目录入库和标签分析接受 `Idempotency-Key`。键为 8–128 个 ASCII 字母、数字、下划线或连字符。相同令牌用同一键重试同一请求时返回已保存响应，改用其他请求返回 `409`。成功回执保留 24 小时。
- 分块上传建议使用固定 `client_task_id`。已知整文件 `sha256` 时可在创建任务时提供。恢复时查询 `GET /api/v1/uploads/{id}`，跳过 `received_chunks` 中的编号，用 `PUT` 发送剩余块，每块附 `X-Chunk-Sha256`。完成后调用 `POST /api/v1/uploads/{id}/complete`，再查询上传及索引任务。
- 自动化 Token 可读取允许的缩略图和封面。下载视频原件需要单独勾选 `media:download`，默认关闭。播放流、云盘直连、WebDAV、下载队列以及运维接口继续使用原有凭据。业务任务查询和批量操作仅涉及已开放的任务类型。来源列表返回 ID、名称、类型、状态和是否可写。

## 流式上传已知大小的视频

使用具备 `uploads:read` 和 `uploads:write` 的专用令牌。下载器在客户端访问源站，ImageFind 只接收视频字节。客户端无需缓存完整文件，NAS 仍需足够的暂存空间。

1. 查询 `GET /api/v1/uploads/capabilities`。检查 `accepting_uploads`、`chunk_size` 和 `recommended_parallel`。这是当前进程的负载快照，不预留容量。
2. 调用 `POST /api/v1/uploads`，例如 `{"upload_mode":"stream","client_task_id":"download-0001","source_id":"目标来源ID","filename":"movie.mp4","size_bytes":104857600}`。同一任务重试时保持 ID、文件名、大小、目录、来源和模式一致。省略模式时沿用标准上传。
3. 采用创建响应中的 `chunk_size`，从编号 0 开始向 `PUT /api/v1/uploads/{id}/chunks/{index}` 发送原始二进制，每块必须附带 `X-Chunk-Sha256`。末块可以更短。只有收到 `persisted=true` 且摘要匹配才释放内存。接收期间重传相同数据返回 `duplicate=true`，不同数据返回 409。按响应的 `flow_control` 调整后续并发。
4. 遇到 429 时保留未确认块，遵循 `Retry-After` 后重试。超时或 503 可退避重试。缓冲满时停止读取上游。409 时停止并核对文件版本。源站不支持 Range 时可以从头重新读取并逐块重传校验。一次性链接断开且无法重新获取时，缺失数据无法恢复。
5. 调用 `POST /api/v1/uploads/{id}/complete`，可选 JSON 请求体 `{"sha256":"整文件的64位十六进制摘要"}`。返回 `missing_chunks` 时补传缺块。提交成功仅表示已排队，后续整文件校验、转存和索引请通过上传状态及任务接口查询。

### Python 示例

安装 httpx，设置 `IMAGEFIND_URL` 和 `IMAGEFIND_TOKEN` 后在项目根目录运行：

```bash
python scripts/stream_upload.py 'https://example.org/movie.mp4' SOURCE_ID movie.mp4 --directory 下载
```

示例串行中转带 Content-Length 的 HTTP 直链，使用输出的 `--task ID` 可重试同一文件。示例不处理网页登录、未知长度或多段合并。避免在命令行中使用带秘密参数的链接。

### 服务端调优

每个 API 进程默认使用 4 个专用线程、8 个并发请求名额、每任务 2 个名额和 128 MiB 分块预算。对应配置为 `IMAGEFIND_UPLOAD_WORKERS`、`IMAGEFIND_UPLOAD_MAX_INFLIGHT`、`IMAGEFIND_UPLOAD_MAX_INFLIGHT_PER_TASK`、`IMAGEFIND_UPLOAD_MEMORY_BUDGET_MB`。预算至少应容纳一个配置分块。多进程部署需合计所有进程的预算，并另计网络、反向代理和框架缓冲。检查代理是否启用了请求体预缓存。

## 示例

以下示例用 `curl` 和 `jq`。先设置 `IMAGEFIND_URL` 为直连地址，设置 `IMAGEFIND_TOKEN` 为专用令牌。

### 机器人下载已选视频

搜索及显示封面使用 `search:run`、`catalog:read`，发送原件时另加 `media:download`。机器人从搜索结果读取 `video_id`，先用 `HEAD` 读取文件大小，再用 `GET` 流式保存原件。云盘来源由 ImageFind 转发文件内容。对机器人私聊按 Telegram 用户 ID 授权，再响应发送按钮。

```sh
url="$IMAGEFIND_URL/api/v1/videos/$VIDEO_ID/download"
curl -fsSI -H "Authorization: Bearer $IMAGEFIND_TOKEN" "$url"
curl -fsS -H "Authorization: Bearer $IMAGEFIND_TOKEN" "$url" -o video.mp4
```

`200` 返回文件或 HEAD 响应头。支持 Range 的来源返回 `206`。令牌缺少权限返回 `403`，凭据撤销后返回 `401`，视频不可用返回 `404`，远程读取失败返回 `502`。例如只有搜索权限时会返回 `{"detail":"API Token 缺少下载视频原件的权限"}`。

### 后台以图搜索

```sh
base="$IMAGEFIND_URL/api/v1"
auth="Authorization: Bearer $IMAGEFIND_TOKEN"

# 使用 search:run 提交图片搜索。
image=$(curl -fsS -H "$auth" -F 'file=@scene.png' "$base/query-images" | jq -r .id)
task=$(curl -fsS -H "$auth" -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: image-search-example-01' \
  -d "$(jq -nc --arg image "$image" '{image_id:$image}')" "$base/search-tasks")
id=$(printf '%s' "$task" | jq -r .id)
curl -fsS -H "$auth" "$base/search-tasks/$id"
# 状态变为 completed 后读取第一页。
curl -fsS -H "$auth" "$base/search-tasks/$id/results?limit=24"

# 使用 collections:write 将结果中的 video_id 加入目标合集。
curl -fsS -H "$auth" -H 'Content-Type: application/json' \
  -H 'Idempotency-Key: collection-append-example-01' \
  -d "$(jq -nc --arg video "$VIDEO_ID" '{video_ids:[$video],unassigned_only:true}')" \
  "$base/collections/$COLLECTION_ID/videos"
```

提交后台搜索返回 `202` 和 `Location`。响应示例为 `{"id":"task-id","status":"queued","status_url":"/api/v1/search-tasks/task-id"}`。状态依次为排队、运行及终态。可以用 `POST /api/v1/search-tasks/{id}/cancel` 请求取消。终态后 24 小时内可以查找结果，只有创建任务的令牌或登录身份可以读取对应任务。

常见响应包括 `401` 凭据不可用、`403` 权限不足、`404` 对象不存在或无权查看任务、`409` 状态或幂等键冲突、`422` 参数校验失败及 `429` 该身份已有五个待执行或运行中的搜索。错误体使用 `detail`。收到 `429` 可按 `Retry-After` 等待。

## 按方法和路由划分的权限

下列路由都以 `/api` 为前缀。读取和写入权限分别授予。

### catalog:read

- `GET /v1/duplicate-suggestions`
- `GET /v1/faces/{face_id}/thumbnail`
- `GET /v1/frames/{frame_id}/thumbnail`
- `GET /v1/videos`
- `GET /v1/videos/page`
- `GET /v1/videos/{video_id}`
- `GET /v1/videos/{video_id}/cover`
- `GET /v1/videos/{video_id}/cover/candidates`
- `GET /v1/videos/{video_id}/cover/pending`
- `GET /v1/videos/{video_id}/markers`
- `GET /v1/videos/{video_id}/reference-frames`

### catalog:write

- `DELETE /v1/videos/{video_id}/cover`
- `DELETE /v1/videos/{video_id}/markers/{marker_id}`
- `PATCH /v1/videos/{video_id}/markers/{marker_id}`
- `PATCH /v1/videos/{video_id}/metadata`
- `POST /v1/duplicate-suggestions/analyze`
- `POST /v1/duplicate-suggestions/{suggestion_id}/dismiss`
- `POST /v1/videos/{video_id}/cover`
- `POST /v1/videos/{video_id}/cover/preview`
- `POST /v1/videos/{video_id}/markers`

### collections:read

- `GET /v1/collections`
- `GET /v1/collections/{collection_id}`
- `GET /v1/collections/{collection_id}/tags`
- `GET /v1/collections/{collection_id}/unassigned-videos`

### collections:write

- `DELETE /v1/collections/{collection_id}`
- `DELETE /v1/collections/{collection_id}/groups/{group_id}`
- `DELETE /v1/collections/{collection_id}/videos/{video_id}`
- `PATCH /v1/collections/{collection_id}`
- `PATCH /v1/collections/{collection_id}/groups/{group_id}`
- `PATCH /v1/collections/{collection_id}/items/{item_id}/move`
- `PATCH /v1/collections/{collection_id}/videos/order`
- `POST /v1/collections`
- `POST /v1/collections/operations`
- `POST /v1/collections/{collection_id}/groups`
- `POST /v1/collections/{collection_id}/videos`
- `PUT /v1/collections/{collection_id}/tags`

### jobs:read

- `GET /v1/jobs`
- `GET /v1/jobs/{job_id}`

### jobs:write

- `DELETE /v1/jobs/{job_id}`
- `POST /v1/index/reconcile`
- `POST /v1/jobs/bulk-actions`
- `POST /v1/jobs/purge`
- `POST /v1/jobs/retry-failed`
- `POST /v1/jobs/{job_id}/cancel`
- `POST /v1/jobs/{job_id}/retry`
- `POST /v1/sources/{source_id}/scan`
- `POST /v1/videos/{video_id}/reference-frames/index`

### people:read

- `GET /v1/actors`
- `GET /v1/actors/page`
- `GET /v1/people`
- `GET /v1/people/page`
- `GET /v1/people/{person_id}`
- `GET /v1/people/{person_id}/faces`
- `GET /v1/people/{person_id}/videos/page`

### people:write

- `DELETE /v1/actors/{actor_id}`
- `DELETE /v1/people/{person_id}/reference-samples`
- `PATCH /v1/actors/{actor_id}`
- `PATCH /v1/people/{person_id}`
- `POST /v1/actors`
- `POST /v1/actors/{target_id}/merge`
- `POST /v1/people/{person_id}/split`
- `POST /v1/people/{target_id}/merge`

### search:run

- `GET /v1/search-tasks`
- `GET /v1/search-tasks/{task_id}`
- `GET /v1/search-tasks/{task_id}/results`
- `POST /v1/query-images`
- `POST /v1/search`
- `POST /v1/search-tasks`
- `POST /v1/search-tasks/{task_id}/cancel`

### state:write

- `PATCH /v1/videos/state/bulk`
- `PATCH /v1/videos/{video_id}/state`

### tags:read

- `GET /v1/tag-groups`
- `GET /v1/tag-suggestions`
- `GET /v1/tags`
- `GET /v1/tags/{tag_id}/examples`
- `GET /v1/videos/{video_id}/tag-suggestions`

### tags:write

- `DELETE /v1/tag-groups/{group_id}`
- `DELETE /v1/tags/{tag_id}`
- `PATCH /v1/tag-groups/{group_id}`
- `PATCH /v1/tags/{tag_id}`
- `POST /v1/tag-groups`
- `POST /v1/tag-suggestions/analyze`
- `POST /v1/tag-suggestions/decide`
- `POST /v1/tags`
- `POST /v1/tags/{tag_id}/examples/preview`
- `POST /v1/tags/{target_id}/merge`
- `POST /v1/videos/tags/bulk`
- `PUT /v1/tags/{tag_id}/examples`

### trash:purge

- `DELETE /v1/trash/{trash_id}`

### trash:read

- `GET /v1/trash`

### trash:write

- `POST /v1/files/trash`
- `POST /v1/trash/{trash_id}/restore`

### uploads:read

- `GET /v1/uploads/capabilities`
- `GET /v1/files`
- `GET /v1/sources`
- `GET /v1/uploads`
- `GET /v1/uploads/server-directory/batches`
- `GET /v1/uploads/server-directory/browse`
- `GET /v1/uploads/server-directory/{batch_id}`
- `GET /v1/uploads/{upload_id}`

### uploads:write

- `DELETE /v1/uploads/{upload_id}`
- `DELETE /v1/uploads/{upload_id}/recovery`
- `PATCH /v1/uploads/{upload_id}`
- `POST /v1/files/directories`
- `POST /v1/files/move`
- `POST /v1/uploads`
- `POST /v1/uploads/bulk-actions`
- `POST /v1/uploads/purge`
- `POST /v1/uploads/recovery/cleanup`
- `POST /v1/uploads/server-directory`
- `POST /v1/uploads/server-directory/preview`
- `POST /v1/uploads/{upload_id}/cleanup`
- `POST /v1/uploads/{upload_id}/complete`
- `POST /v1/uploads/{upload_id}/retry`
- `PUT /v1/uploads/{upload_id}/chunks/{index}`
