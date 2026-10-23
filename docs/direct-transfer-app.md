# 独立 App 直传协调接口

新增接口位于 `/api/v1/direct-transfers`，全部要求现有管理员登录；Cookie 写请求仍需 CSRF。网盘凭据保留在 App，不提交后端。接口仅接收元数据。

| 方法与路径 | 作用 |
| --- | --- |
| GET `/libraries` | 可用可写数据源、模式、物理根目录、密钥版本；不包含密钥 |
| GET `/libraries/{source_id}/crypto` | 派生内容密钥、名称密钥及 tweak；`Cache-Control: no-store` |
| POST `/paths` | 兼容路径编码辅助接口；正式 App 在手机完成名称加密 |
| POST `/bindings` | 提交 source_id、cloud_root_id、cloud_account，取得一次性验证文件内容 |
| POST `/bindings/{id}/verify` | 后端读取 64 字节验证文件，确认实际目录；验证挑战一小时有效 |
| POST `/prepare` | client_id、binding_id、source_id、directory、filename、plaintext_sha256、plaintext_size；返回重复位置、等待占用或登记编号与目标路径 |
| POST `/{id}/heartbeat` | 续期同内容及目标路径占用，默认一小时 |
| POST `/{id}/complete` | 提交 cloud_file_id、ciphertext_sha256；校验对象及长度，记录设备声明哈希并排队 refresh_path |
| GET `/{id}` | 查询登记和媒体解析状态；也可修复提交后未成功排队的扫描任务 |
| DELETE `/{id}` | 取消尚未登记任务占用；网盘暂存对象由 App 清理 |

数据库增加 `direct_transfer_bindings` 与 `direct_transfer_records`。派生密钥不进入任务表。设备明文哈希与服务器完整校验的 `videos.content_sha256` 分开保存；去重前检查远端对象版本。

原有数据源、分块上传、媒体扫描和播放接口保持兼容。为路径加密命令增加标准 rclone 文本输出支持，并保留 JSON 包装输出兼容。既有直链播放仍只返回内容密钥，新的 App 配置接口才提供名称密钥。

这些表由服务构造时通过幂等 DDL 建立。回退旧后端时可保留表；旧版本不会使用它们。App 需要匹配的新后端，缺少接口时应显示连接错误。

测试入口：`tests/test_direct_transfers.py`；数据库集成测试使用现有 `IMAGEFIND_TEST_POSTGRES_ADMIN_DSN` 隔离数据库机制。
