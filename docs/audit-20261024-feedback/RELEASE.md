# 本轮安装包与交付结果

本轮 15 项已完成代码整改、本地回归和新包校验。新包包含历史整改及此次截图反馈。

| 产物 | 版本 | 文件 | 大小 |
|---|---|---|---|
| FPK | FPK 0.5.7000000 / 后端、Web 0.5.70 | [imagefind-0.5.7000000-x86_64.fpk](../../dist/imagefind-0.5.7000000-x86_64.fpk) | 44,783,526 字节 |
| 主 App | 1.0.22+25 | [imagefind-mobile-1.0.22-25.apk](../../dist/imagefind-mobile-1.0.22-25.apk) | 49,066,804 字节 |
| 独立传输 App | 0.1.4+5（沿用已验收版本） | [imagefind-transfer-0.1.4-5.apk](../../dist/transfer-app/imagefind-transfer-0.1.4-5.apk) | 27,065,789 字节 |

主 App 沿用原 Android 签名证书，属于兼容测试版；包内签名、版本号、三种 ABI、SQLite/Sodium/mpv 原生库、ZIP 校验及对齐均已验证。FPK 的前端、后端源文件、42 个核心依赖轮包及生命周期脚本已逐项核对。

安装顺序：先升级 FPK，再安装主 App。独立传输 App 本轮源码未变，沿用已有验收包。

完整的 15 项整改对应关系见 [整改清单](REMEDIATION.md)，回归证据见 [验证记录](VALIDATION.md)，逐包 SHA-256、证书与验证元数据见 [发布清单](RELEASE.json)。

本轮没有执行用户设备、iOS 或生产 NAS 实装验证。播放器原始设备场景仍需安装新包后验证。
