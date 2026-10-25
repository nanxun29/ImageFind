# AI 运行时安全补充（2026-10-24）

## 扫描范围与结论

核心 API 锁文件的扫描已清零，但这不能代表独立 AI 运行时。对 `requirements/runtime-ai/constraints-cp312.txt` 另扫，得到 Transformers 4.57.6 的 **9 条原始结果、6 个独立公告 ID**。工具无法识别 PyTorch 的 `2.7.1+cpu` 发行版本，因此又对对应上游 `torch==2.7.1` 扫描，得到 **10 条原始结果、9 个独立 ID**。后者不是 CPU 定制包已验证存在 9 个可利用漏洞的结论；需要逐条核对组件、平台、模型加载路径与补丁差异。

原始机器结果：

- `remediation-python-audit.json`：核心锁文件，0 命中。
- `remediation-ai-audit.json`：独立 AI 锁文件，包含明确的 torch 跳过原因。
- `remediation-torch-upstream-audit.json`：规范化上游版本的补充筛查。

## Transformers 命中与当前调用路径

|独立公告|触发条件／涉及路径|整改状态|
|---|---|---|
|PYSEC-2025-217 / CVE-2025-14929|X-CLIP checkpoint conversion 的不可信反序列化|本项目未直接调用 X-CLIP 转换；需连同 Optimum 传递调用复核。|
|PYSEC-2026-2288 / GHSA-69w3-r845-3855|Trainer 恢复 RNG 状态，部分影响取决于 PyTorch 版本|项目未直接使用 Trainer；公告还要求 PyTorch <2.6，本锁的 2.7.1+cpu 不满足该版本条件。保留原始命中，按此组合初步判为不适用。|
|PYSEC-2026-2289 / GHSA-29pf-2h5f-8g72|模型配置中的内部 attention 实现引入远程内核|需核查 OpenVINO 导出和可配置模型仓库的传递路径。|
|PYSEC-2026-2290 / GHSA-fgcw-684q-jj6r|LightGlue 嵌套配置绕过远程代码信任限制|项目未直接使用 LightGlue；需核查工具数据库版本范围及实际传递调用。|
|PYSEC-2026-3929 / GHSA-xrqw-3rrv-vx5w|tokenizer/processor 保存 chat_template 时路径穿越|需核查 Optimum 导出保存 tokenizer/processor 的调用及模型元数据。|
|PYSEC-2026-4174 / GHSA-x9r9-c232-4q39|custom_generate 在检查信任前缓存远程代码|项目未直接调用生成模型接口；需核查实际依赖路径后结项。|

项目的运行推理路径以本地 OpenVINO 和本地 processor 为主；`local_files_only=True` 不能单独证明所有“已下载模型元数据”相关问题不适用。不能仅凭没有直接函数调用就统一忽略所有公告，也不能未经验证把 Transformers 升到新主版本。

## 后续验证要求

1. 对每个独立 ID 查阅维护者原始公告，确认受影响范围，区分重复记录和条件不适用，并记录依据。
2. 在独立测试 AI 环境解析兼容的 PyTorch CPU / Transformers / Optimum / sentence-transformers 组合；验证 fnOS 的 Python 3.12、glibc 2.28 wheel 与导出兼容性。
3. 验证本地视觉和文本模型的下载、导出、OCR／人物推理、索引重建及旧索引搜索；同时验证不可信配置、checkpoint 和 tokenizer 写入边界。
4. 对不能即时升级的实际可达路径，提供经过负向测试的隔离或输入约束；未经验证的“仅本地文件”“默认不信任远程代码”不能代替修复。

本次已更新 AI 锁中的 Pillow、urllib3，并保留真实依赖变化会使旧 AI 运行时重新进入待修复状态的校验。**AI 安全整改仍未完成；不应据核心扫描为零就宣布可发布。**

公告入口为工具结果中的别名，例如 [Transformers attention 配置公告](https://github.com/advisories/GHSA-29pf-2h5f-8g72)、[tokenizer 路径公告](https://github.com/advisories/GHSA-xrqw-3rrv-vx5w)。已查阅上述两条及 Trainer、LightGlue 的 GitHub 公告记录；维护者专属 advisory URL 返回 404，未将其当作修复证据。表中“待核查”不表示已完成传递调用与模型导出适用性评审。
