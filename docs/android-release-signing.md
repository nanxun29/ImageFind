# Android 发布签名

正式发布必须使用已有发布身份。`assembleRelease`、`bundleRelease` 和相关签名任务缺少配置时会失败；debug 测试仍可正常运行。

可在未跟踪的 `mobile/android/key.properties` 中提供以下字段，或使用对应 CI 环境变量。环境变量优先；密钥路径相对于 `mobile/android` 解析，也支持绝对路径。

|properties 字段|CI 环境变量|
|---|---|
|storeFile|IMAGEFIND_ANDROID_STORE_FILE|
|storePassword|IMAGEFIND_ANDROID_STORE_PASSWORD|
|keyAlias|IMAGEFIND_ANDROID_KEY_ALIAS|
|keyPassword|IMAGEFIND_ANDROID_KEY_PASSWORD|

配置文件和 keystore 已被 gitignore 排除，不应进入构建日志或仓库。没有发布密钥时，不生成替代密钥。配置后需使用 Android SDK 的 apksigner 验证证书，并在测试设备验证使用同一发布身份原位升级。

当前已按用户明确授权，沿用原 Android debug 身份构建兼容测试版 APK，并校验证书一致、签名有效及非 debuggable。当前主 App 为 1.0.22+25；详情见 [本轮交付记录](audit-20261024-feedback/RELEASE.md)。这不属于生产密钥签名，尚未执行用户设备原位升级测试。未来切换正式密钥时仍需单独制定迁移方案。
