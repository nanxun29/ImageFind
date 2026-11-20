from __future__ import annotations

import json
from pathlib import Path
from xml.etree import ElementTree


def has_openvino_ir(root: Path) -> bool:
    """Return true only for a matching OpenVINO XML/BIN pair."""

    return any(xml.with_suffix(".bin").is_file() for xml in root.rglob("openvino*.xml"))


def validate_openvino_ir_directory(root: Path, label: str) -> None:
    """Validate the exact persisted IR directory used for inference.

    Recursive IR discovery is useful for model status, but the runtime loader
    must receive one unambiguous XML/BIN pair plus the Transformers config that
    Optimum inspects before compiling the graph.
    """

    required = ("openvino_model.xml", "openvino_model.bin", "config.json")
    missing = [name for name in required if not (root / name).is_file()]
    if missing:
        raise ValueError(f"{label} OpenVINO 模型不完整，缺少：{', '.join(missing)}")


ALLOWED_MODULES = {"Transformer", "CLIPModel", "Pooling", "Dense", "Normalize"}
BLOCKED_CONFIG_KEYS = {
    "auto_map",
    "custom_generate",
    "chat_template",
    "chat_templates",
    "_attn_implementation",
    "attn_implementation",
    "_attn_implementation_internal",
}
ALLOWED_ARCHITECTURES = {
    "CLIPModel",
    "CLIPVisionModel",
    "CLIPTextModel",
    "XLMRobertaModel",
    "XLMRobertaForMaskedLM",
    "BertModel",
    "BertForMaskedLM",
    "DistilBertModel",
}


def validate_safe_model_tree(root: Path) -> None:
    """Restrict local import/export to the encoder formats ImageFind supports.

    local_files_only alone does not validate executable module metadata or names
    written by a processor's save_pretrained implementation.
    """
    if root.is_symlink():
        raise ValueError("模型根目录不能是符号链接")
    resolved = root.resolve()

    def inspect(value, *, wrapper_config=False):
        if isinstance(value, dict):
            for key, child in value.items():
                if (key in BLOCKED_CONFIG_KEYS or key.startswith("chat_template")) and child not in (None, "", {}, []):
                    raise ValueError(f"模型包含不支持的可执行或模板配置：{key}")
                if (
                    key == "model_type"
                    and not (wrapper_config and child == "SentenceTransformer")
                    and child
                    not in {
                        "bert",
                        "distilbert",
                        "xlm-roberta",
                        "clip",
                        "clip_text_model",
                        "clip_vision_model",
                    }
                ):
                    raise ValueError("模型类型不在受支持的编码器范围内")
                if key == "architectures" and child is not None and (
                    not isinstance(child, list) or any(name not in ALLOWED_ARCHITECTURES for name in child)
                ):
                    raise ValueError("模型架构不在受支持的编码器范围内")
                if key == "activation_function" and child not in {
                    "torch.nn.modules.activation.Tanh",
                    "torch.nn.Tanh",
                    "torch.nn.modules.linear.Identity",
                    "torch.nn.Identity",
                    "torch.nn.modules.activation.ReLU",
                    "torch.nn.ReLU",
                }:
                    raise ValueError("模型包含不支持的动态激活函数")
                inspect(child, wrapper_config=wrapper_config)
        elif isinstance(value, list):
            for child in value:
                inspect(child, wrapper_config=wrapper_config)

    count = 0
    for path in root.rglob("*"):
        count += 1
        if count > 10000:
            raise ValueError("模型文件数量超出检查上限")
        if path.is_symlink() or not path.resolve().is_relative_to(resolved):
            raise ValueError("模型文件不能通过符号链接引用目录外内容")
        if path.is_file() and path.suffix.lower() in {
            ".py",
            ".pyc",
            ".pkl",
            ".pickle",
            ".pt",
            ".pth",
            ".pt2",
            ".jinja",
            ".jinja2",
        }:
            raise ValueError("模型包包含不支持的脚本或序列化文件")
        if path.is_file() and path.suffix.lower() == ".json":
            if path.stat().st_size > 32 * 1024 * 1024:
                raise ValueError("模型配置文件过大")
            try:
                inspect(
                    json.loads(path.read_text(encoding="utf-8")),
                    wrapper_config=path.name == "config_sentence_transformers.json",
                )
            except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
                raise ValueError("模型配置不是有效的 JSON") from exc


def validate_sentence_transformer_root(root: Path, label: str = "画面语义") -> None:
    """Validate a local SentenceTransformer snapshot without contacting Hugging Face."""

    validate_safe_model_tree(root)
    modules_path = root / "modules.json"
    if not modules_path.is_file():
        raise ValueError(f"{label}模型不完整，缺少 modules.json")
    try:
        modules = json.loads(modules_path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError(f"{label}模型的 modules.json 无效") from exc
    if not isinstance(modules, list) or not modules:
        raise ValueError(f"{label}模型的 modules.json 无效")
    for module in modules:
        if not isinstance(module, dict):
            raise ValueError(f"{label}模型的 modules.json 无效")
        module_type = module.get("type")
        allowed_types = (
            ALLOWED_MODULES
            | {f"sentence_transformers.models.{name}" for name in ALLOWED_MODULES}
            | {
                "sentence_transformers.base.modules.transformer.Transformer",
                "sentence_transformers.base.modules.dense.Dense",
                "sentence_transformers.sentence_transformer.modules.pooling.Pooling",
                "sentence_transformers.sentence_transformer.modules.normalize.Normalize",
                "sentence_transformers.sentence_transformer.modules.clip_model.CLIPModel",
            }
        )
        if module_type not in allowed_types:
            raise ValueError(f"{label}模型包含不支持的动态模块")
        relative = module.get("path")
        if (
            not isinstance(relative, str)
            or Path(relative).is_absolute()
            or ".." in Path(relative).parts
            or "\\" in relative
        ):
            raise ValueError(f"{label}模型模块路径必须位于模型目录内")
        if relative and not (root / relative).exists():
            raise ValueError(f"{label}模型不完整，缺少模块 {relative}")


def sentence_transformer_module_path(root: Path, module_name: str) -> Path:
    """Resolve a module directory from a local SentenceTransformer snapshot."""

    validate_sentence_transformer_root(root)
    try:
        modules = json.loads((root / "modules.json").read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as exc:
        raise ValueError("画面语义模型的 modules.json 无效") from exc
    for module in modules:
        module_type = str(module.get("type") or "").rsplit(".", 1)[-1]
        if module_type != module_name:
            continue
        relative = str(module.get("path") or "")
        path = root / relative if relative else root
        if not (path / "config.json").is_file():
            raise ValueError(f"画面语义 {module_name} 模块缺少 config.json")
        return path
    raise ValueError(f"画面语义模型缺少 {module_name} 模块")


def validate_face_model_root(root: Path) -> None:
    """Reject missing/truncated IR files and HTTP error pages returned with status 200."""

    required = ("detector.xml", "detector.bin", "reidentification.xml", "reidentification.bin")
    missing = [name for name in required if not (root / name).is_file()]
    if missing:
        raise ValueError(f"人物模型不完整，缺少：{', '.join(missing)}")
    for name in ("detector.xml", "reidentification.xml"):
        validate_face_model_file(root / name)
    for name in ("detector.bin", "reidentification.bin"):
        validate_face_model_file(root / name)


def validate_face_model_file(
    path: Path,
    *,
    expected_suffix: str | None = None,
    display_name: str | None = None,
) -> None:
    name = display_name or path.name
    suffix = expected_suffix or path.suffix
    if suffix == ".xml":
        try:
            document = ElementTree.parse(path)
        except (OSError, ElementTree.ParseError) as exc:
            raise ValueError(f"人物模型文件 {name} 不是有效的 OpenVINO XML") from exc
        root_tag = document.getroot()
        if root_tag.tag.rsplit("}", 1)[-1] != "net" or root_tag.find("layers") is None:
            raise ValueError(f"人物模型文件 {name} 不是有效的 OpenVINO IR")
        return
    if suffix == ".bin":
        try:
            size = path.stat().st_size
        except OSError as exc:
            raise ValueError(f"人物模型文件 {name} 无法读取") from exc
        if size < 64 * 1024:
            raise ValueError(f"人物模型文件 {name} 过小，下载内容可能是错误页面")
        return
    raise ValueError(f"无法识别的人物模型文件：{name}")
