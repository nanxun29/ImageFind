# AI 依赖与模型导入安全验收

本轮将视觉运行时更新到 Torch 2.14.1+cpu、Transformers 5.5.0、SentenceTransformers 5.6.1、Optimum 2.3.0、Optimum Intel 2.2.0、Filelock 4.2.1。核心 Python 锁与 AI 约束保持一致，避免 AI 环境覆盖核心依赖版本。

## 实测范围

Python 3.12 隔离容器断网加载本地初始化的 BERT、XLM-R 和 CLIP，执行实际 OpenVINO 导出、重新加载与归一化推理。文本结果与导出前向量点积均大于 0.99；图像向量有限且范数约为 1。此验证使用微型模型，不代表生产权重、GPU/NPU 或完整模型下载已验收。结果与日志见 `closeout-ai-encoder-result.json`、`closeout-ai-encoders.log`。

## 剩余上游通告与产品防护

扫描结果仍有 2 项 Transformers 通告，详见 `closeout-ai-audit.json`；不宣称“零漏洞”。

| 通告 | 上游受影响路径 | 本产品防护 |
| --- | --- | --- |
| PYSEC-2026-3929 | tokenizer/processor 保存时通过 chat_template 键穿越目录；修复版本 5.10.0 | 在加载及导出前检查本地整个模型树，拒绝所有非空 chat_template 前缀配置及模板文件，限制支持的编码器类型 |
| PYSEC-2026-4174 | GenerativePreTrainedModel.load_custom_generate 在信任检查前下载远程脚本 | 产品只加载白名单编码器，不调用生成接口；拒绝 custom_generate、auto_map、外部动态模块和脚本；加载与导出均 local_files_only 且 trust_remote_code=False |

当前 Optimum Intel 2.2.0 要求 Transformers <5.6，因此直接升级到 5.10 以上不能视为已验证的兼容方案。后续上游放宽兼容范围时，仍需升级并重做编码器回归；现有防护不等于上游库本身已修复。

模型检查还拒绝符号链接、模块路径逃逸、不支持的序列化格式和动态激活函数，并限制 JSON 大小与文件数量。`tests/test_model_security.py` 覆盖上述拒绝路径及合法旧/新 SentenceTransformer 模块格式。
