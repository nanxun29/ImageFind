from __future__ import annotations

import copy
import hashlib
import json
import os
import shutil
import tarfile
import tempfile
import threading
import time
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path, PurePosixPath
from urllib.parse import quote, urlsplit, urlunsplit

import httpx

from .ai import EmbeddingService, FaceService, OcrService
from .config import Settings
from .model_validation import (
    has_openvino_ir,
    sentence_transformer_module_path,
    validate_face_model_file,
    validate_face_model_root,
    validate_openvino_ir_directory,
    validate_sentence_transformer_root,
)
from .runtime import AIDependencyManager
from .security import SecretStore
from .speech import SpeechService

ProgressCallback = Callable[[float, str], None]

HF_IMAGE_REPOSITORY = "sentence-transformers/clip-ViT-B-32"
HF_TEXT_REPOSITORY = "sentence-transformers/clip-ViT-B-32-multilingual-v1"
AUDIO_REPOSITORY = "OpenVINO/whisper-small-fp16-ov"
AUDIO_MEDIUM_REPOSITORY = "OpenVINO/whisper-medium-int8-ov"
AUDIO_OPENVINO_VARIANT = "openvino-fp16-v2"
RAPIDOCR_SOURCE = (
    "https://github.com/RapidAI/RapidOCR/tree/main/python/rapidocr_onnxruntime/rapidocr_onnxruntime/models"
)
MODEL_ZOO_VERSION = "2022.3"
MODEL_ZOO_SOURCE = f"https://storage.openvinotoolkit.org/repositories/open_model_zoo/{MODEL_ZOO_VERSION}/models_bin/1"
VISUAL_SNAPSHOT_IGNORE_PATTERNS = [
    "onnx/**",
    "openvino/**",
    "*.onnx",
    # Both fixed SentenceTransformer repositories publish safetensors. Avoid
    # retaining equivalent PyTorch/TensorFlow copies beside the persisted IR.
    "pytorch_model.bin",
    "tf_model.h5",
]


class ModelBusyError(RuntimeError):
    pass


class ModelManager:
    def __init__(
        self,
        settings: Settings,
        embeddings: EmbeddingService,
        ocr: OcrService,
        faces: FaceService,
        db=None,
        secrets: SecretStore | None = None,
        speech=None,
    ):
        self.settings = settings
        self.embeddings = embeddings
        self.ocr = ocr
        self.faces = faces
        self.speech = speech
        self.db = db
        self.secrets = secrets
        self._mutation_lock = threading.Lock()
        self._size_lock = threading.Lock()
        self._component_sizes_cached_at = 0.0
        self._component_sizes_cached: dict[str, int] = {}
        self._manifest_cached_mtime_ns = -1
        self._manifest_cached: dict = {}
        self._cleanup_cached_at = 0.0
        self._cleanup_cached: dict = {}
        self.runtime_dependencies = AIDependencyManager(settings, self.proxy_config)
        # The managed AI site is added to sys.path by AIDependencyManager.
        # Refresh only afterwards so an already-installed OpenVINO layer is
        # discovered immediately after an application restart or upgrade.
        self.embeddings.accelerator.refresh()
        self._recover_visual_cleanup()

    def ensure_runtime(self, component: str, progress: ProgressCallback | None = None) -> None:
        self.runtime_dependencies.ensure(component, progress)
        services = {
            "visual": self.embeddings,
            "ocr": self.ocr,
            "faces": self.faces,
            "audio": self.speech,
        }
        reset = getattr(services.get(component), "reset", None)
        if callable(reset):
            reset()
        else:
            reset_accelerator = getattr(self.embeddings.accelerator, "reset", None)
            if callable(reset_accelerator):
                reset_accelerator(component)
        self.embeddings.accelerator.refresh()

    def missing_runtime_components(self) -> list[str]:
        versions = self.component_versions()
        runtime = self.runtime_dependencies.status()
        return [
            component
            for component, version in versions.items()
            if version
            and (
                runtime.get(component, {}).get("state") not in {"ready", "external"}
                or (component == "visual" and not self.embeddings.status().get("openvino_exported"))
            )
        ]

    def operational_components(
        self,
        versions: dict[str, str | None] | None = None,
        runtime: dict[str, dict] | None = None,
        health: dict[str, dict[str, str | None]] | None = None,
        accelerator: dict | None = None,
    ) -> dict[str, bool]:
        versions = versions or self.component_versions()
        runtime = runtime or self.runtime_dependencies.status()
        health = health or self.component_health()
        if accelerator is None:
            status_reader = getattr(self.embeddings.accelerator, "status", None)
            accelerator = status_reader() if callable(status_reader) else {}
        acceleration = accelerator.get("components", {}) if isinstance(accelerator, dict) else {}
        result: dict[str, bool] = {}
        for component, version in versions.items():
            if component == "visual" and self.settings.embedding_backend == "hash":
                result[component] = bool(version)
                continue
            runtime_ready = runtime.get(component, {}).get("state") in {"ready", "external"}
            result[component] = bool(
                version
                and runtime_ready
                and health.get(component, {}).get("state") == "ready"
                and acceleration.get(component, {}).get("state") != "unavailable"
            )
        return result

    def runnable_component_versions(self) -> dict[str, str | None]:
        versions = self.component_versions()
        operational = self.operational_components()
        return {component: version if operational.get(component) else None for component, version in versions.items()}

    @staticmethod
    def _has_openvino_ir(root: Path) -> bool:
        return has_openvino_ir(root)

    @staticmethod
    def _visual_openvino_ready(root: Path, tower: str) -> bool:
        try:
            if tower == "image":
                export = root / "openvino"
            else:
                export = sentence_transformer_module_path(root, "Transformer") / "openvino"
            validate_openvino_ir_directory(export, f"画面语义{'图像' if tower == 'image' else '文本'}")
            return True
        except ValueError:
            return False

    def _export_visual_image_openvino(self, source: Path, destination: Path) -> None:
        """Export the CLIP image tower with its image-aware Optimum task."""

        try:
            from optimum.exporters.openvino import main_export
            from optimum.intel.openvino.configuration import OVConfig
        except ImportError as exc:
            raise RuntimeError("画面语义图像转换阶段失败：缺少 CLIP OpenVINO 导出运行时") from exc
        shutil.copytree(source, destination)
        export = destination / "openvino"
        shutil.rmtree(export, ignore_errors=True)
        # sentence-transformers/clip-ViT-B-32 is a SentenceTransformer wrapper;
        # its Transformers CLIPModel (config and weights) lives in the module
        # directory declared by modules.json, currently ``0_CLIPModel``.
        # Passing the wrapper root makes Optimum try to infer a remote repo and
        # fails before a valid OpenVINO graph can be produced.
        transformer_source = sentence_transformer_module_path(source, "CLIPModel")
        main_export(
            model_name_or_path=str(transformer_source.resolve()),
            output=export,
            task="zero-shot-image-classification",
            library_name="transformers",
            local_files_only=True,
            ov_config=OVConfig(),
        )

    def _export_visual_text_openvino(self, source: Path, destination: Path) -> None:
        """Export the CLIP text tower via its Transformers feature-extraction task."""

        try:
            from optimum.exporters.openvino import main_export
            from optimum.intel.openvino.configuration import OVConfig
        except ImportError as exc:
            raise RuntimeError("画面语义文本转换阶段失败：缺少 CLIP OpenVINO 导出运行时") from exc
        shutil.copytree(source, destination)
        # clip-ViT-B-32-multilingual-v1 is a SentenceTransformer wrapper whose
        # Transformers XLM-Roberta encoder lives in the module directory declared
        # by modules.json (currently ``0_Transformer``). Exporting the wrapper
        # root leaves Optimum unable to infer the library; exporting the module
        # path with an explicit feature-extraction task produces the IR it needs.
        transformer_source = sentence_transformer_module_path(source, "Transformer")
        transformer_relative = transformer_source.relative_to(source)
        export = destination / transformer_relative / "openvino"
        shutil.rmtree(export, ignore_errors=True)
        main_export(
            model_name_or_path=str(transformer_source.resolve()),
            output=export,
            task="feature-extraction",
            library_name="transformers",
            local_files_only=True,
            ov_config=OVConfig(),
        )

    def _prepare_visual_openvino(
        self,
        visual_root: Path,
        progress: ProgressCallback | None = None,
    ) -> None:
        if self.settings.embedding_backend == "hash":
            return

        towers = (("image", "图像"), ("text", "文本"))
        for index, (name, label) in enumerate(towers):
            source = visual_root / name
            validate_sentence_transformer_root(source, f"画面语义{label}")
            if self._visual_openvino_ready(source, name):
                continue
            self._report(progress, 0.72 + index * 0.08, f"转换画面语义{label} OpenVINO 模型")
            destination = visual_root / f".{name}-openvino-export"
            backup = visual_root / f".{name}-original"
            shutil.rmtree(destination, ignore_errors=True)
            try:
                if name == "image":
                    self._export_visual_image_openvino(source, destination)
                else:
                    self._export_visual_text_openvino(source, destination)
            except Exception as exc:
                detail = " ".join(str(exc).split())[:240]
                suffix = f"：{detail}" if detail else ""
                raise RuntimeError(f"画面语义{label} OpenVINO 导出失败：{type(exc).__name__}{suffix}") from exc
            validate_sentence_transformer_root(destination, f"画面语义{label}")
            if not self._visual_openvino_ready(destination, name):
                raise RuntimeError(f"画面语义{label} OpenVINO 导出结果不完整")
            source.rename(backup)
            try:
                destination.rename(source)
            except Exception:
                backup.rename(source)
                raise
            shutil.rmtree(backup, ignore_errors=True)

    def repair_component(self, component: str, progress: ProgressCallback | None = None) -> dict:
        """Repair preserved model formats and verify their actual accelerator."""

        if component == "visual":
            if self.settings.embedding_backend == "hash":
                return {}
            root = self.settings.models_dir / "visual"
            if not root.is_dir():
                return {}
            if not self.embeddings.status().get("openvino_exported"):
                temporary = Path(tempfile.mkdtemp(prefix="visual-repair-", dir=self.settings.data_dir))
                staged = temporary / "visual"
                try:
                    shutil.copytree(root, staged, symlinks=True)
                    self._prepare_visual_openvino(staged, progress)
                    metadata = dict((self._manifest().get("components") or {}).get("visual") or {})
                    metadata.setdefault(
                        "version",
                        f"{self._repo_id(self.settings.visual_image_model)}+{self._repo_id(self.settings.visual_text_model)}",
                    )
                    self._activate_component("visual", staged, metadata)
                finally:
                    shutil.rmtree(temporary, ignore_errors=True)
            self._report(progress, 0.9, "验证画面语义 Intel GPU")
            return self.embeddings.verify_acceleration()
        if component == "audio":
            root = self.settings.models_dir / "audio"
            if not root.is_dir() or not any(root.iterdir()):
                return {}
            health = self.component_health().get("audio", {})
            if health.get("state") != "ready":
                raise RuntimeError(str(health.get("error") or "音频识别模型不可用，请重新安装音频模型"))
            if self.speech is not None and self.speech.ready():
                self._report(progress, 0.9, "验证音频识别 Intel GPU")
                if self.settings.audio_model_variant == "medium":
                    return self.speech.verify_acceleration_isolated()
                return self.speech.verify_acceleration()
        return {}

    @staticmethod
    def _directory_size(path: Path) -> int:
        total = 0
        if not path.exists():
            return 0
        for root, directories, files in os.walk(path, followlinks=False):
            directories[:] = [name for name in directories if not (Path(root) / name).is_symlink()]
            for name in files:
                candidate = Path(root) / name
                try:
                    total += candidate.lstat().st_size
                except OSError:
                    continue
        return total

    def _component_sizes(self) -> dict[str, int]:
        now = time.monotonic()
        with self._size_lock:
            if now - self._component_sizes_cached_at < 30:
                return dict(self._component_sizes_cached)
            self._component_sizes_cached = {
                name: self._directory_size(self.settings.models_dir / name)
                for name in ("visual", "ocr", "faces", "audio")
            }
            self._component_sizes_cached_at = now
            return dict(self._component_sizes_cached)

    def _invalidate_component_sizes(self) -> None:
        with self._size_lock:
            self._component_sizes_cached_at = 0.0

    def proxy_config(self, *, include_password: bool = False) -> dict:
        value = self.db.setting("model_proxy_config", {}) if self.db is not None else {}
        if not isinstance(value, dict):
            value = {}
        url = str(value.get("url") or "")
        result = {
            # Configurations written before 0.3.12 did not have a separate
            # switch. Keep those enabled after an upgrade when an URL exists.
            "enabled": bool(value.get("enabled", bool(url))) and bool(url),
            "url": url,
            "username": str(value.get("username") or ""),
            "has_password": bool(value.get("password_blob")),
        }
        if include_password and value.get("password_blob") and self.secrets is not None:
            try:
                result["password"] = str(self.secrets.decrypt_json(value["password_blob"]).get("password") or "")
            except ValueError:
                result["password"] = ""
        return result

    def set_proxy_config(
        self,
        url: str,
        username: str = "",
        password: str | None = None,
        *,
        enabled: bool = False,
        clear_password: bool = False,
    ) -> dict:
        if self.db is None:
            raise ValueError("模型代理配置不可用")
        previous = self.db.setting("model_proxy_config", {})
        if not isinstance(previous, dict):
            previous = {}
        value = {"enabled": bool(enabled and url), "url": url, "username": username}
        if password is not None:
            if self.secrets is None:
                raise ValueError("模型代理密码加密不可用")
            value["password_blob"] = self.secrets.encrypt_json({"password": password}) if password else ""
        elif not clear_password:
            value["password_blob"] = previous.get("password_blob", "")
        self.db.set_setting("model_proxy_config", value)
        return self.proxy_config()

    def _httpx_proxy(self):
        config = self.proxy_config(include_password=True)
        if not config["enabled"] or not config["url"]:
            return None
        auth = None
        if config["username"] or config.get("password"):
            auth = (config["username"], config.get("password", ""))
        return httpx.Proxy(config["url"], auth=auth)

    def _client(self, **kwargs) -> httpx.Client:
        # The application proxy switch, rather than inherited service
        # environment variables, is authoritative for AI downloads.
        kwargs.setdefault("trust_env", False)
        proxy = self._httpx_proxy()
        if proxy is not None:
            kwargs["proxy"] = proxy
        return httpx.Client(**kwargs)

    def _hf_proxies(self) -> dict[str, str] | None:
        if urlsplit(self.settings.model_hf_endpoint).hostname == "hf-mirror.com":
            # The domestic mirror is deliberately direct. Do not consume a
            # user's overseas proxy bandwidth for multi-gigabyte snapshots.
            return None
        config = self.proxy_config(include_password=True)
        if not config["enabled"] or not config["url"]:
            return None
        parsed = urlsplit(config["url"])
        if config["username"] or config.get("password"):
            username = quote(config["username"], safe="")
            password = quote(config.get("password", ""), safe="")
            host = parsed.hostname or ""
            if ":" in host and not host.startswith("["):
                host = f"[{host}]"
            netloc = f"{username}:{password}@{host}"
            if parsed.port:
                netloc += f":{parsed.port}"
            proxy_url = urlunsplit((parsed.scheme, netloc, parsed.path, parsed.query, ""))
        else:
            proxy_url = config["url"]
        return {"http": proxy_url, "https": proxy_url}

    def _configure_hf_http_backend(self) -> None:
        """Make the ImageFind proxy switch authoritative for HF requests."""
        try:
            import requests
            from huggingface_hub import configure_http_backend
        except ImportError as exc:
            raise RuntimeError("安装包缺少 Hugging Face 下载运行时，请升级 ImageFind") from exc
        proxies = self._hf_proxies()

        def backend_factory():
            session = requests.Session()
            # requests otherwise reads HTTP(S)_PROXY from the fnOS service
            # environment even when the application proxy switch is off.
            session.trust_env = False
            if proxies:
                session.proxies.update(proxies)
            return session

        configure_http_backend(backend_factory=backend_factory)

    def _manifest(self) -> dict:
        path = self.settings.models_dir / "manifest.json"
        try:
            mtime = path.stat().st_mtime_ns
            if mtime != self._manifest_cached_mtime_ns:
                value = json.loads(path.read_text(encoding="utf-8"))
                self._manifest_cached = value if isinstance(value, dict) else {}
                self._manifest_cached_mtime_ns = mtime
            return copy.deepcopy(self._manifest_cached)
        except (OSError, json.JSONDecodeError):
            return {}

    def component_versions(self) -> dict[str, str | None]:
        manifest = self._manifest()
        components = manifest.get("components") if isinstance(manifest.get("components"), dict) else {}

        def version(name: str) -> str | None:
            component = components.get(name) if isinstance(components, dict) else None
            if isinstance(component, dict) and component.get("version"):
                return str(component["version"])
            return str(manifest["version"]) if manifest.get("version") else None

        visual = "hash-v1" if self.settings.embedding_backend == "hash" else version("visual")
        return {
            "visual": visual if self.embeddings.status()["visual_ready"] else None,
            "ocr": version("ocr") if self.ocr.ready() else None,
            "faces": version("faces") if self.faces.ready() else None,
            "audio": version("audio") if self.speech is not None and self.speech.ready() else None,
        }

    def audio_variants(self) -> dict[str, dict]:
        manifest = self._manifest()
        component = dict((manifest.get("components") or {}).get("audio") or {})
        declared = component.get("variants") if isinstance(component.get("variants"), dict) else {}
        result: dict[str, dict] = {}
        for variant in ("small", "medium"):
            path = (
                self.speech.variant_path(variant)
                if self.speech is not None
                else self.settings.models_dir / "audio" / variant
            )
            metadata = dict(declared.get(variant) or {})
            files_ready = path.is_dir() and not SpeechService.missing_model_files(path)
            if variant == "small" and files_ready and not metadata and component.get("version"):
                metadata = {"version": component.get("version"), "source": component.get("source")}
            expected_version = self.settings.audio_medium_model if variant == "medium" else self.settings.audio_model
            installed_version = str(metadata.get("version") or "")
            needs_update = bool(files_ready and installed_version and installed_version != expected_version)
            installed = files_ready and not needs_update
            result[variant] = {
                "installed": installed,
                "active": variant == self.settings.audio_model_variant,
                "version": metadata.get("version"),
                "expected_version": expected_version,
                "source": metadata.get("source"),
                "size_bytes": self._directory_size(path) if files_ready else 0,
                "gpu_only": variant == "medium",
                "needs_update": needs_update,
            }
        return result

    def pending_videos(self, versions: dict[str, str | None] | None = None) -> int:
        if self.db is None:
            return 0
        versions = versions or self.component_versions()
        conditions = []
        arguments: list[str] = []
        for name, version in versions.items():
            if version is not None:
                conditions.append(f"coalesce({name}_model_version,'')!=?")
                arguments.append(version)
        if not conditions:
            return 0
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT count(*) AS total FROM videos WHERE available=1 "
                "AND basic_fingerprint=fingerprint AND (" + " OR ".join(conditions) + ")",
                arguments,
            ).fetchone()
        return int(row["total"] if row else 0)

    def sources(self) -> dict:
        zoo = self.settings.model_zoo_url.rstrip("/")
        hf = self.settings.model_hf_endpoint.rstrip("/")
        return {
            "visual_image": f"{hf}/{HF_IMAGE_REPOSITORY}",
            "visual_text": f"{hf}/{HF_TEXT_REPOSITORY}",
            "ocr": RAPIDOCR_SOURCE,
            "audio": f"{hf}/{self.settings.audio_model}",
            "audio_variants": {
                "small": f"{hf}/{self.settings.audio_model}",
                "medium": f"{hf}/{self.settings.audio_medium_model}",
            },
            "faces": {
                "detector_xml": f"{zoo}/face-detection-retail-0004/FP16/face-detection-retail-0004.xml",
                "detector_bin": f"{zoo}/face-detection-retail-0004/FP16/face-detection-retail-0004.bin",
                "reidentification_xml": (
                    f"{zoo}/face-reidentification-retail-0095/FP16/face-reidentification-retail-0095.xml"
                ),
                "reidentification_bin": (
                    f"{zoo}/face-reidentification-retail-0095/FP16/face-reidentification-retail-0095.bin"
                ),
            },
        }

    def installations(self) -> dict[str, dict]:
        """Return the latest persisted install state for each component."""
        if self.db is None:
            return {}
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT id,kind,payload_json,status,progress,message,error FROM jobs "
                "WHERE kind IN ('install_models','prepare_ai_runtime') ORDER BY created_at DESC LIMIT 100"
            ).fetchall()
        result: dict[str, dict] = {}
        for row in rows:
            try:
                payload = json.loads(row["payload_json"])
            except (TypeError, json.JSONDecodeError):
                payload = {}
            if row["kind"] == "prepare_ai_runtime":
                targets = tuple(payload.get("components") or ())
            else:
                component = str(payload.get("component") or "all")
                targets = ("visual", "ocr", "faces", "audio") if component == "all" else (component,)
            queued = row["status"] == "queued"
            state = {
                "job_id": row["id"],
                "status": row["status"],
                "progress": 0 if queued else float(row["progress"] or 0),
                "message": "等待前一个 AI 任务完成" if queued else row["message"] or "",
                "error": row["error"],
            }
            for target in targets:
                if target in {"visual", "ocr", "faces", "audio"} and target not in result:
                    result[target] = state
                if target == "audio" and payload.get("variant") in {"small", "medium"}:
                    result.setdefault(f"audio:{payload['variant']}", state)
        return result

    def status(self, *, summary: bool = False) -> dict:
        visual = self.embeddings.status()
        accelerator = self.embeddings.accelerator.status()
        manifest = self._manifest()
        versions = self.component_versions()
        runtime = self.runtime_dependencies.status()
        health = self.component_health()
        return {
            **visual,
            "ocr_ready": self.ocr.ready(),
            "faces_ready": self.faces.ready(),
            "audio_ready": bool(self.speech is not None and self.speech.ready()),
            "accelerator": accelerator,
            "manifest": {key: value for key, value in manifest.items() if key != "files"} if summary else manifest,
            "online_source": "自定义模型包" if self.settings.model_bundle_url else "官方模型仓库",
            "sources": self.sources(),
            "hf_endpoint": self.settings.model_hf_endpoint,
            "pip": {
                "index_url": self.settings.pip_index_url,
                "pytorch_index_url": self.settings.pytorch_index_url,
            },
            "proxy": self.proxy_config(),
            "component_versions": versions,
            "component_sizes": self._component_sizes(),
            "runtime_dependencies": runtime,
            "runtime_environment": self.runtime_dependencies.environment_status(runtime),
            "component_health": health,
            "operational_components": self.operational_components(versions, runtime, health, accelerator),
            "pending_videos": self.pending_videos(versions),
            "installations": self.installations(),
            "visual_cleanup": self.visual_cleanup_status(),
            "audio_variants": self.audio_variants(),
            "active_audio_variant": self.settings.audio_model_variant,
        }

    def component_health(self) -> dict[str, dict[str, str | None]]:
        roots = {name: self.settings.models_dir / name for name in ("visual", "ocr", "faces", "audio")}
        result: dict[str, dict[str, str | None]] = {}
        for name, root in roots.items():
            if not root.exists() or not any(root.iterdir()):
                result[name] = {"state": "missing", "error": None}
                continue
            try:
                if name == "visual":
                    validate_sentence_transformer_root(root / "image", "画面语义图像")
                    validate_sentence_transformer_root(root / "text", "画面语义文本")
                    if self.settings.embedding_backend != "hash":
                        missing_ir = [
                            label
                            for child, label in (("image", "图像"), ("text", "文本"))
                            if not self._has_openvino_ir(root / child)
                        ]
                        if missing_ir:
                            raise ValueError(
                                f"画面语义 OpenVINO 模型不完整，缺少{'、'.join(missing_ir)} IR；请修复运行环境"
                            )
                elif name == "faces":
                    validate_face_model_root(root)
                elif name == "ocr" and not self.ocr.ready():
                    raise ValueError("OCR 模型不完整，请重新下载")
                elif name == "audio":
                    if not (self.speech is not None and self.speech.ready()):
                        raise ValueError("音频识别模型不完整，请重新下载")
                    metadata = (self._manifest().get("components") or {}).get("audio") or {}
                    version = str(metadata.get("version") or "")
                    if self.embeddings.accelerator.gpu_device and version.endswith("-openvino-int8"):
                        result[name] = {
                            "state": "outdated",
                            "error": "当前 INT8 Whisper 在部分 Intel 核显会生成空结果，请修复为 FP16 模型",
                        }
                        continue
                    if version.endswith("-openvino-fp16-v1"):
                        result[name] = {
                            "state": "outdated",
                            "error": "旧版 Whisper 为 NAS 本机导出模型，请更新为 OpenVINO 官方 FP16 模型",
                        }
                        continue
                    if not self.speech.has_decoder_cache():
                        result[name] = {
                            "state": "ready",
                            "error": None,
                            "gpu_eligible": False,
                            "warning": "缺少 Whisper decoder_with_past，音频识别将自动回退 CPU",
                        }
                        continue
            except (OSError, ValueError) as exc:
                result[name] = {"state": "damaged", "error": str(exc)[:200]}
            else:
                result[name] = {"state": "ready", "error": None}
        return result

    def _safe_extract(self, archive: tarfile.TarFile, destination: Path) -> None:
        root = destination.resolve()
        total = 0
        limit = int(self.settings.model_extract_gb * 1024**3)
        for member in archive.getmembers():
            path = PurePosixPath(member.name)
            if (
                path.is_absolute()
                or ".." in path.parts
                or member.issym()
                or member.islnk()
                or not (member.isfile() or member.isdir())
            ):
                raise ValueError(f"模型包包含不安全路径：{member.name}")
            total += member.size
            if total > limit:
                raise ValueError(f"模型包解压后超过 {self.settings.model_extract_gb:g} GiB 限制")
            target = (destination / Path(*path.parts)).resolve()
            if root not in target.parents and target != root:
                raise ValueError(f"模型包路径越界：{member.name}")
        archive.extractall(destination, filter="fully_trusted")

    @staticmethod
    def _report(progress: ProgressCallback | None, value: float, message: str) -> None:
        if progress:
            progress(value, message)

    @staticmethod
    def _sha256(path: Path) -> str:
        digest = hashlib.sha256()
        with path.open("rb") as handle:
            while chunk := handle.read(1024 * 1024):
                digest.update(chunk)
        return digest.hexdigest()

    def _validate_manifest(self, extracted: Path, manifest: dict) -> None:
        if not isinstance(manifest, dict):
            raise ValueError("模型包 manifest.json 必须是对象")
        for required in ("visual/image", "visual/text"):
            if not (extracted / required).is_dir():
                raise ValueError(f"模型包缺少 {required}")

        format_version = manifest.get("format_version")
        if format_version is not None and format_version not in {1, 2}:
            raise ValueError(f"不支持的模型包格式版本：{format_version}")
        declared = manifest.get("files")
        if declared is not None:
            if not isinstance(declared, dict) or not declared:
                raise ValueError("模型包文件清单无效")
            normalized: dict[str, str] = {}
            for name, expected in declared.items():
                path = PurePosixPath(str(name))
                if path.is_absolute() or ".." in path.parts or not isinstance(expected, str):
                    raise ValueError(f"模型包文件清单包含不安全路径：{name}")
                digest = expected.lower()
                if len(digest) != 64 or any(value not in "0123456789abcdef" for value in digest):
                    raise ValueError(f"模型包文件校验值无效：{name}")
                normalized[path.as_posix()] = digest
            actual_files = {
                path.relative_to(extracted).as_posix(): path
                for path in extracted.rglob("*")
                if path.is_file() and path.relative_to(extracted).as_posix() != "manifest.json"
            }
            missing = sorted(set(normalized) - set(actual_files))
            extra = sorted(set(actual_files) - set(normalized))
            if missing:
                raise ValueError(f"模型包缺少清单文件：{missing[0]}")
            if extra:
                raise ValueError(f"模型包包含未登记文件：{extra[0]}")
            for name, expected in normalized.items():
                if self._sha256(actual_files[name]) != expected:
                    raise ValueError(f"模型文件已损坏或被篡改：{name}")
            if format_version == 2:
                for prefix in ("visual/image/", "visual/text/"):
                    if not any(name.startswith(prefix) for name in actual_files):
                        raise ValueError(f"画面语义模型不完整，缺少：{prefix.rstrip('/')}")

        ocr_root = extracted / "ocr"
        if ocr_root.exists():
            required = {"det.onnx", "rec.onnx"}
            if format_version == 2:
                required.add("cls.onnx")
            missing = sorted(name for name in required if not (ocr_root / name).is_file())
            if missing:
                raise ValueError(f"OCR 模型不完整，缺少：{', '.join(missing)}")
        faces_root = extracted / "faces"
        if faces_root.exists():
            validate_face_model_root(faces_root)
        for name, label in (("image", "画面语义图像"), ("text", "画面语义文本")):
            visual_root = extracted / "visual" / name
            if visual_root.exists():
                validate_sentence_transformer_root(visual_root, label)
        audio_root = extracted / "audio"
        if audio_root.exists():
            missing = SpeechService.missing_model_files(audio_root)
            if missing:
                raise ValueError(f"音频识别模型不完整，缺少：{', '.join(missing)}")

    def _activate(self, extracted: Path) -> None:
        manifest_path = extracted / "manifest.json"
        if not manifest_path.is_file():
            raise ValueError("模型包缺少 manifest.json")
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as exc:
            raise ValueError("模型包 manifest.json 无效") from exc
        self._validate_manifest(extracted, manifest)
        target = self.settings.models_dir
        backup = target.with_name(target.name + ".previous")
        if backup.exists():
            if not target.exists():
                backup.rename(target)
            else:
                shutil.rmtree(backup)
        if target.exists():
            target.rename(backup)
        try:
            extracted.rename(target)
        except Exception:
            if backup.exists() and not target.exists():
                backup.rename(target)
            raise
        if backup.exists():
            shutil.rmtree(backup)
        self.embeddings.reset()
        self.ocr.reset()
        self.faces.reset()
        if self.speech is not None:
            self.speech.reset()

    def _install_archive(
        self,
        archive_path: Path,
        expected_sha256: str | None,
        progress: ProgressCallback | None,
    ) -> dict:
        self._report(progress, 0.72, "校验模型包")
        actual = self._sha256(archive_path)
        if expected_sha256 and actual.lower() != expected_sha256.lower():
            raise ValueError(f"模型包校验失败：期望 {expected_sha256}，实际 {actual}")
        temporary = Path(tempfile.mkdtemp(prefix="model-install-", dir=self.settings.data_dir))
        try:
            extracted = temporary / "extracted"
            extracted.mkdir()
            self._report(progress, 0.78, "安全解压模型包")
            try:
                with tarfile.open(archive_path, "r:gz") as archive:
                    self._safe_extract(archive, extracted)
            except (tarfile.TarError, OSError) as exc:
                raise ValueError(f"模型包无法解压：{exc}") from exc
            manifest_path = extracted / "manifest.json"
            if not manifest_path.is_file():
                raise ValueError("模型包缺少 manifest.json")
            try:
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
            except json.JSONDecodeError as exc:
                raise ValueError("模型包 manifest.json 无效") from exc
            # Validate the signed/original archive before deriving local IR,
            # then replace its file table with the atomically prepared files.
            self._validate_manifest(extracted, manifest)
            self._report(progress, 0.86, "准备本地画面语义 OpenVINO 模型")
            self._prepare_visual_openvino(extracted / "visual", progress)
            manifest["format_version"] = 2
            manifest["updated_at"] = datetime.now(UTC).isoformat()
            manifest["files"] = {
                path.relative_to(extracted).as_posix(): self._sha256(path)
                for path in sorted(extracted.rglob("*"))
                if path.is_file() and path != manifest_path
            }
            manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
            self._report(progress, 0.94, "切换到新模型")
            self._activate(extracted)
            self._report(progress, 0.97, "验证画面与音频推理设备")
            self.repair_component("visual", progress)
            self.repair_component("audio", progress)
            return {"sha256": actual, "manifest": manifest}
        finally:
            shutil.rmtree(temporary, ignore_errors=True)

    @staticmethod
    def friendly_download_error(exc: Exception) -> str:
        text = str(exc).lower()
        if isinstance(exc, (httpx.ConnectTimeout, httpx.ReadTimeout, httpx.WriteTimeout, httpx.PoolTimeout)):
            return "模型下载超时，请检查网络或改用离线模型包"
        if "proxy" in text:
            return "代理连接失败，请检查代理设置或改用离线模型包"
        dns_error = any(value in text for value in ("name resolution", "dns", "getaddrinfo"))
        if isinstance(exc, httpx.ConnectError) or dns_error:
            return "无法解析模型下载地址，请检查 DNS、网络或镜像地址"
        if any(value in text for value in ("cache", "localentrynotfound", "snapshot")):
            return "Hugging Face 缓存不完整，请重试或改用离线模型包"
        if isinstance(exc, httpx.HTTPStatusError):
            return f"模型仓库返回 HTTP {exc.response.status_code}，请检查下载地址或镜像"
        return "模型下载失败，请检查网络、DNS、代理或改用离线模型包"

    def _download_bundle(
        self,
        url: str,
        expected_sha256: str | None,
        progress: ProgressCallback | None,
    ) -> dict:
        downloads = self.settings.data_dir / "downloads"
        downloads.mkdir(parents=True, exist_ok=True)
        archive_path = downloads / "models.tar.gz.part"
        last_error: Exception | None = None
        for attempt in range(1, 4):
            try:
                digest = hashlib.sha256()
                existing = archive_path.stat().st_size if archive_path.exists() else 0
                if existing:
                    with archive_path.open("rb") as current:
                        while chunk := current.read(1024 * 1024):
                            digest.update(chunk)
                headers = {"Range": f"bytes={existing}-"} if existing else {}
                timeout = httpx.Timeout(60, connect=15)
                with self._client(follow_redirects=True, timeout=timeout) as client:
                    with client.stream("GET", url, headers=headers) as response:
                        response.raise_for_status()
                        append = existing > 0 and response.status_code == 206
                        if existing and not append:
                            digest = hashlib.sha256()
                            existing = 0
                        remaining = int(response.headers.get("content-length", "0") or 0)
                        total = existing + remaining
                        received = existing
                        with archive_path.open("ab" if append else "wb") as output:
                            for chunk in response.iter_bytes(1024 * 1024):
                                digest.update(chunk)
                                output.write(chunk)
                                received += len(chunk)
                                if total:
                                    self._report(
                                        progress,
                                        min(0.7, 0.05 + received / total * 0.65),
                                        f"下载模型包（第 {attempt}/3 次）",
                                    )
                actual = digest.hexdigest()
                if expected_sha256 and actual.lower() != expected_sha256.lower():
                    archive_path.unlink(missing_ok=True)
                    raise ValueError(f"模型包校验失败：期望 {expected_sha256}，实际 {actual}")
                result = self._install_archive(archive_path, actual, progress)
                archive_path.unlink(missing_ok=True)
                return result
            except httpx.HTTPError as exc:
                last_error = exc
                self._report(progress, 0.04, f"模型包下载失败，准备重试（{attempt}/3）")
                if attempt < 3:
                    time.sleep(0.25 * attempt)
        assert last_error is not None
        raise RuntimeError(f"模型包下载阶段失败：{self.friendly_download_error(last_error)}") from last_error

    @staticmethod
    def _repo_id(value: str) -> str:
        return value if "/" in value else f"sentence-transformers/{value}"

    def _download_file(self, url: str, destination: Path) -> None:
        destination.parent.mkdir(parents=True, exist_ok=True)
        partial = destination.with_name(destination.name + ".part")
        last_error: Exception | None = None
        for attempt in range(1, 4):
            try:
                existing = partial.stat().st_size if partial.exists() else 0
                headers = {"Range": f"bytes={existing}-"} if existing else {}
                with self._client(follow_redirects=True, timeout=httpx.Timeout(60, connect=15)) as client:
                    with client.stream("GET", url, headers=headers) as response:
                        response.raise_for_status()
                        append = existing > 0 and response.status_code == 206
                        with partial.open("ab" if append else "wb") as output:
                            for chunk in response.iter_bytes(1024 * 1024):
                                output.write(chunk)
                validate_face_model_file(
                    partial,
                    expected_suffix=destination.suffix,
                    display_name=destination.name,
                )
                os.replace(partial, destination)
                return
            except (httpx.HTTPError, ValueError) as exc:
                last_error = exc
                partial.unlink(missing_ok=True)
                if attempt < 3:
                    time.sleep(0.25 * attempt)
        assert last_error is not None
        if isinstance(last_error, ValueError):
            raise RuntimeError(f"OpenVINO 下载阶段失败：{last_error}") from last_error
        raise RuntimeError(f"OpenVINO 下载阶段失败：{self.friendly_download_error(last_error)}") from last_error

    @staticmethod
    def _audio_decoder_cache_ready(root: Path) -> bool:
        return SpeechService.decoder_cache_ready(root)

    @staticmethod
    def _audio_version(repository: str, *, preexported: bool) -> str:
        return repository if preexported else f"{repository}-{AUDIO_OPENVINO_VARIANT}"

    @classmethod
    def _activate_downloaded_audio(cls, source: Path, destination: Path) -> bool:
        """Activate a complete pre-exported OpenVINO snapshot in-place.

        Custom repositories may still contain ordinary Transformers weights;
        callers retain the local exporter as a compatibility fallback.
        """

        if SpeechService.missing_model_files(source):
            return False
        if destination.exists():
            shutil.rmtree(destination)
        source.rename(destination)
        return True

    @staticmethod
    def _compact_error(exc: BaseException, limit: int = 240) -> str:
        detail = " ".join(str(exc).split())
        suffix = f"：{detail[:limit]}" if detail else ""
        return f"{type(exc).__name__}{suffix}"

    @staticmethod
    def _export_audio_model(source: Path, destination: Path) -> None:
        try:
            from optimum.exporters.openvino import main_export
            from optimum.intel.openvino.configuration import OVConfig
            from transformers import AutoProcessor
        except ImportError as exc:
            raise RuntimeError("音频模型转换阶段失败：缺少 OpenVINO Whisper 导出运行时") from exc

        def save_processor(target: Path) -> None:
            processor = AutoProcessor.from_pretrained(source, local_files_only=True)
            processor.save_pretrained(target)

        def validate_export(target: Path) -> None:
            missing = SpeechService.missing_model_files(target)
            if missing:
                raise RuntimeError(f"音频模型转换结果不完整，缺少：{', '.join(missing)}")

        try:
            destination.mkdir(parents=True, exist_ok=True)
            # Weight-only INT8 Whisper can compile successfully on Intel N100
            # iGPUs yet generate only EOS/no-speech tokens. Persist FP16 IRs
            # for GPU reliability; bounded CPU execution remains available as
            # the runtime fallback when no compatible GPU exists.
            export_config = OVConfig(dtype="fp16")
            try:
                main_export(
                    model_name_or_path=source,
                    output=destination,
                    task="automatic-speech-recognition-with-past",
                    library_name="transformers",
                    local_files_only=True,
                    ov_config=export_config,
                )
            except Exception as exc:
                raise RuntimeError(f"音频模型转换阶段失败：{ModelManager._compact_error(exc)}") from exc
            save_processor(destination)
            validate_export(destination)
            if not ModelManager._audio_decoder_cache_ready(destination):
                try:
                    from optimum.intel.openvino import OVModelForSpeechSeq2Seq
                except ImportError:
                    pass
                else:
                    cache_export = destination.parent / f".audio-cache-export-{os.getpid()}-{time.time_ns()}"
                    backup = destination.parent / f".audio-main-export-{os.getpid()}-{time.time_ns()}"
                    shutil.rmtree(cache_export, ignore_errors=True)
                    try:
                        cache_export.mkdir(parents=True, exist_ok=True)
                        model = OVModelForSpeechSeq2Seq.from_pretrained(
                            source,
                            export=True,
                            compile=False,
                            local_files_only=True,
                            ov_config=export_config,
                        )
                        model.save_pretrained(cache_export)
                        save_processor(cache_export)
                        validate_export(cache_export)
                        if ModelManager._audio_decoder_cache_ready(cache_export):
                            destination.rename(backup)
                            try:
                                cache_export.rename(destination)
                            except Exception:
                                if destination.exists():
                                    shutil.rmtree(destination, ignore_errors=True)
                                backup.rename(destination)
                                raise
                            shutil.rmtree(backup, ignore_errors=True)
                    except Exception:
                        if backup.exists() and not destination.exists():
                            try:
                                backup.rename(destination)
                            except Exception as restore_exc:
                                raise RuntimeError("音频模型备用导出回滚失败") from restore_exc
                        # Keep the usable main_export result. The optional
                        # decoder-with-past cache only enables faster/GPU
                        # generation; runtime health already reports audio as
                        # GPU-ineligible when the pair is absent.
                        shutil.rmtree(cache_export, ignore_errors=True)
                    finally:
                        shutil.rmtree(backup, ignore_errors=True)
        except Exception as exc:
            if isinstance(exc, RuntimeError) and str(exc).startswith("音频模型"):
                raise
            raise RuntimeError(f"音频模型转换阶段失败：{ModelManager._compact_error(exc)}") from exc

    def _snapshot_with_retries(
        self,
        repository: str,
        destination: Path,
        *,
        progress: ProgressCallback | None,
        progress_value: float,
        label: str,
        ignore_patterns: list[str] | None = None,
    ) -> None:
        try:
            from huggingface_hub import snapshot_download
        except ImportError as exc:
            raise RuntimeError("安装包缺少 Hugging Face 下载运行时，请升级 ImageFind") from exc
        self._configure_hf_http_backend()
        for attempt in range(1, 4):
            try:
                snapshot_download(
                    repository,
                    local_dir=destination,
                    endpoint=self.settings.model_hf_endpoint,
                    proxies=self._hf_proxies(),
                    ignore_patterns=ignore_patterns,
                )
                return
            except Exception as exc:
                if attempt == 3:
                    raise RuntimeError(f"Hugging Face {label}下载阶段失败，请检查镜像或代理") from exc
                self._report(progress, progress_value, f"{label}下载失败，准备重试（{attempt}/3）")
                time.sleep(0.25 * attempt)

    @staticmethod
    def _validate_component_path(component: str, root: Path) -> None:
        if component == "visual":
            validate_sentence_transformer_root(root / "image", "画面语义图像")
            validate_sentence_transformer_root(root / "text", "画面语义文本")
            return
        required = {
            "ocr": ("det.onnx", "rec.onnx", "cls.onnx"),
            "faces": ("detector.xml", "detector.bin", "reidentification.xml", "reidentification.bin"),
        }
        if component == "faces":
            validate_face_model_root(root)
            return
        if component in required:
            missing = [name for name in required[component] if not (root / name).is_file()]
            if missing:
                raise ValueError(f"{component} 模型不完整，缺少：{', '.join(missing)}")
            return
        if component == "audio":
            missing = SpeechService.missing_model_files(root)
            if missing:
                raise ValueError(f"音频识别模型不完整，缺少：{', '.join(missing)}")
            return
        raise ValueError("模型组件必须是 visual、ocr、faces 或 audio")

    def _activate_component(self, component: str, staged: Path, metadata: dict) -> dict:
        self._validate_component_path(component, staged)
        target_root = self.settings.models_dir
        target_root.mkdir(parents=True, exist_ok=True)
        target = target_root / component
        backup = target_root / f".{component}.previous-{os.getpid()}-{time.time_ns()}"
        manifest_path = target_root / "manifest.json"
        previous_manifest_bytes = manifest_path.read_bytes() if manifest_path.is_file() else None
        manifest = self._manifest()
        components = dict(manifest.get("components") or {})
        components[component] = metadata
        files = {
            str(name): digest
            for name, digest in dict(manifest.get("files") or {}).items()
            if not str(name).startswith(f"{component}/")
        }
        files.update(
            {
                f"{component}/{path.relative_to(staged).as_posix()}": self._sha256(path)
                for path in sorted(staged.rglob("*"))
                if path.is_file()
            }
        )
        now = datetime.now(UTC).isoformat()
        manifest.update(
            {
                "format_version": 2,
                "version": manifest.get("version") or f"official-{datetime.now(UTC).date().isoformat()}",
                "source": manifest.get("source") or "official-repositories",
                "sources": self.sources(),
                "components": components,
                "files": files,
                "created_at": manifest.get("created_at") or now,
                "updated_at": now,
                "warnings": list(manifest.get("warnings") or []),
            }
        )
        if component == "visual":
            manifest["visual_image"] = self._repo_id(self.settings.visual_image_model)
            manifest["visual_text"] = self._repo_id(self.settings.visual_text_model)
        if target.exists():
            target.rename(backup)
        try:
            staged.rename(target)
            self._write_manifest(manifest)
        except Exception:
            if target.exists():
                shutil.rmtree(target, ignore_errors=True)
            if backup.exists():
                backup.rename(target)
            if previous_manifest_bytes is None:
                manifest_path.unlink(missing_ok=True)
            else:
                rollback = target_root / ".manifest.rollback.tmp"
                rollback.write_bytes(previous_manifest_bytes)
                os.replace(rollback, manifest_path)
            raise
        shutil.rmtree(backup, ignore_errors=True)
        self._invalidate_component_sizes()
        self._reset_component(component)
        return manifest

    def _migrate_legacy_audio_layout(self) -> None:
        root = self.settings.models_dir / "audio"
        if not (root / "config.json").is_file():
            return
        small = root / "small"
        small.mkdir(parents=True, exist_ok=True)
        moved: list[tuple[Path, Path]] = []
        try:
            for source in list(root.iterdir()):
                if source.name in {"small", "medium"}:
                    continue
                destination = small / source.name
                source.rename(destination)
                moved.append((source, destination))
            manifest = self._manifest()
            files = manifest.get("files")
            if isinstance(files, dict):
                manifest["files"] = {
                    (
                        f"audio/small/{str(name).removeprefix('audio/')}"
                        if str(name).startswith("audio/")
                        else str(name)
                    ): digest
                    for name, digest in files.items()
                }
            component = dict((manifest.get("components") or {}).get("audio") or {})
            previous = {key: value for key, value in component.items() if key not in {"variants", "active_variant"}}
            component["variants"] = {"small": previous}
            component["active_variant"] = "small"
            components = dict(manifest.get("components") or {})
            components["audio"] = component
            manifest["components"] = components
            self._write_manifest(manifest)
        except Exception:
            for source, destination in reversed(moved):
                if destination.exists() and not source.exists():
                    destination.rename(source)
            try:
                small.rmdir()
            except OSError:
                pass
            raise

    def _activate_audio_variant(self, variant: str, staged: Path, metadata: dict) -> dict:
        if variant not in {"small", "medium"}:
            raise ValueError("音频模型变体必须是 small 或 medium")
        self._validate_component_path("audio", staged)
        self._migrate_legacy_audio_layout()
        root = self.settings.models_dir / "audio"
        root.mkdir(parents=True, exist_ok=True)
        target = root / variant
        backup = root / f".{variant}.previous-{os.getpid()}-{time.time_ns()}"
        manifest_path = self.settings.models_dir / "manifest.json"
        previous_manifest_bytes = manifest_path.read_bytes() if manifest_path.is_file() else None
        manifest = self._manifest()
        components = dict(manifest.get("components") or {})
        component = dict(components.get("audio") or {})
        variants = dict(component.get("variants") or {})
        variants[variant] = metadata
        active = self.settings.audio_model_variant
        active_metadata = metadata if active == variant else dict(variants.get(active) or {})
        component.update(active_metadata)
        component["variants"] = variants
        component["active_variant"] = active
        components["audio"] = component
        files = {
            str(name): digest
            for name, digest in dict(manifest.get("files") or {}).items()
            if not str(name).startswith(f"audio/{variant}/")
        }
        files.update(
            {
                f"audio/{variant}/{path.relative_to(staged).as_posix()}": self._sha256(path)
                for path in sorted(staged.rglob("*"))
                if path.is_file()
            }
        )
        manifest.update({"components": components, "files": files, "sources": self.sources()})
        if target.exists():
            target.rename(backup)
        try:
            staged.rename(target)
            self._write_manifest(manifest)
        except Exception:
            shutil.rmtree(target, ignore_errors=True)
            if backup.exists():
                backup.rename(target)
            if previous_manifest_bytes is None:
                manifest_path.unlink(missing_ok=True)
            else:
                rollback = self.settings.models_dir / ".manifest.rollback.tmp"
                rollback.write_bytes(previous_manifest_bytes)
                os.replace(rollback, manifest_path)
            raise
        shutil.rmtree(backup, ignore_errors=True)
        self._invalidate_component_sizes()
        self._reset_component("audio")
        return manifest

    def set_audio_variant(self, variant: str) -> dict:
        variants = self.audio_variants()
        if variant not in variants or not variants[variant]["installed"]:
            raise ValueError(f"Whisper {variant.title()} 尚未安装")
        if variant == "medium" and not self.embeddings.accelerator.gpu_device:
            raise ValueError("Whisper Medium 需要可用的 Intel GPU")
        if variant == "medium":
            # Verify against an isolated Settings copy. The active global
            # variant must remain unchanged until validation succeeds, or
            # concurrent jobs and status requests can observe a half-switched
            # model while the child process is still compiling.
            self.speech.verify_variant_acceleration_isolated(variant)
        self.settings.audio_model_variant = variant
        self.speech.reset()
        manifest = self._manifest()
        components = dict(manifest.get("components") or {})
        component = dict(components.get("audio") or {})
        metadata = dict((component.get("variants") or {}).get(variant) or {})
        component.update(metadata)
        component["active_variant"] = variant
        components["audio"] = component
        manifest["components"] = components
        self._write_manifest(manifest)
        return self.audio_variants()[variant]

    def _install_official_component(
        self,
        component: str,
        progress: ProgressCallback | None,
        *,
        variant: str | None = None,
    ) -> dict:
        if component not in {"visual", "ocr", "faces", "audio"}:
            raise ValueError("模型组件必须是 visual、ocr、faces 或 audio")
        original_progress = progress
        self.ensure_runtime(
            component,
            lambda value, message: self._report(original_progress, value * 0.2, message),
        )

        def model_progress(value: float, message: str) -> None:
            self._report(original_progress, 0.2 + value * 0.8, message)

        progress = model_progress
        temporary = Path(tempfile.mkdtemp(prefix=f"model-{component}-", dir=self.settings.data_dir))
        staged = temporary / component
        try:
            if component == "visual":
                self._report(progress, 0.05, "下载画面语义图像模型")
                self._snapshot_with_retries(
                    self._repo_id(self.settings.visual_image_model),
                    staged / "image",
                    progress=progress,
                    progress_value=0.08,
                    label="画面语义图像模型",
                    ignore_patterns=VISUAL_SNAPSHOT_IGNORE_PATTERNS,
                )
                self._report(progress, 0.48, "下载多语言文本模型")
                self._snapshot_with_retries(
                    self._repo_id(self.settings.visual_text_model),
                    staged / "text",
                    progress=progress,
                    progress_value=0.5,
                    label="多语言文本模型",
                    ignore_patterns=VISUAL_SNAPSHOT_IGNORE_PATTERNS,
                )
                self._prepare_visual_openvino(staged, progress)
                metadata = {
                    "version": (
                        f"{self._repo_id(self.settings.visual_image_model)}+"
                        f"{self._repo_id(self.settings.visual_text_model)}"
                    ),
                    "sources": [
                        f"https://huggingface.co/{self._repo_id(self.settings.visual_image_model)}",
                        f"https://huggingface.co/{self._repo_id(self.settings.visual_text_model)}",
                    ],
                }
            elif component == "ocr":
                try:
                    import rapidocr_onnxruntime
                except ImportError as exc:
                    raise RuntimeError("安装包缺少 RapidOCR 模型，请升级 ImageFind") from exc
                self._report(progress, 0.2, "复制内置 RapidOCR 权重")
                rapid_root = Path(rapidocr_onnxruntime.__file__).parent / "models"
                staged.mkdir(parents=True)
                for source, target in (
                    ("ch_PP-OCRv4_det_infer.onnx", "det.onnx"),
                    ("ch_PP-OCRv4_rec_infer.onnx", "rec.onnx"),
                    ("ch_ppocr_mobile_v2.0_cls_infer.onnx", "cls.onnx"),
                ):
                    shutil.copy2(rapid_root / source, staged / target)
                metadata = {"version": "RapidOCR-PP-OCRv4", "source": RAPIDOCR_SOURCE}
            elif component == "faces":
                staged.mkdir(parents=True)
                sources = self.sources()["faces"]
                files = {
                    "detector.xml": sources["detector_xml"],
                    "detector.bin": sources["detector_bin"],
                    "reidentification.xml": sources["reidentification_xml"],
                    "reidentification.bin": sources["reidentification_bin"],
                }
                for index, (name, url) in enumerate(files.items()):
                    self._report(progress, 0.08 + index * 0.2, f"下载人物识别文件 {index + 1}/4")
                    self._download_file(url, staged / name)
                metadata = {"version": f"open-model-zoo-{MODEL_ZOO_VERSION}", "source": self.settings.model_zoo_url}
            else:
                audio_variant = variant or "small"
                if audio_variant not in {"small", "medium"}:
                    raise ValueError("音频模型变体必须是 small 或 medium")
                repository = (
                    self.settings.audio_medium_model if audio_variant == "medium" else self.settings.audio_model
                )
                audio_source = temporary / "audio-source"
                self._report(progress, 0.05, f"下载 OpenVINO Whisper {audio_variant} 音频模型")
                self._snapshot_with_retries(
                    repository,
                    audio_source,
                    progress=progress,
                    progress_value=0.08,
                    label=f"Whisper {audio_variant.title()} 音频模型",
                )
                preexported = self._activate_downloaded_audio(audio_source, staged)
                if not preexported:
                    self._report(progress, 0.7, f"转换 Whisper {audio_variant} OpenVINO FP16")
                    self._export_audio_model(audio_source, staged)
                metadata = {
                    "version": self._audio_version(repository, preexported=preexported),
                    "source": f"{self.settings.model_hf_endpoint.rstrip('/')}/{repository}",
                }
            self._report(progress, 0.9, f"校验并启用 {component} 模型")
            manifest = (
                self._activate_audio_variant(variant or "small", staged, metadata)
                if component == "audio"
                else self._activate_component(component, staged, metadata)
            )
            if component in {"visual", "audio"}:
                self._report(progress, 0.96, f"验证 {component} 推理设备")
                if component != "audio" or (variant or "small") == self.settings.audio_model_variant:
                    self.repair_component(component, progress)
            self._report(progress, 0.99, f"{component} 模型已启用")
            return {"sha256": None, "manifest": manifest, "component": component}
        except (ValueError, RuntimeError):
            raise
        except (httpx.HTTPError, OSError) as exc:
            raise RuntimeError(self.friendly_download_error(exc)) from exc
        except Exception as exc:
            raise RuntimeError(self.friendly_download_error(exc)) from exc
        finally:
            shutil.rmtree(temporary, ignore_errors=True)

    def _install_official(self, progress: ProgressCallback | None) -> dict:
        try:
            import rapidocr_onnxruntime
            from huggingface_hub import snapshot_download
        except ImportError as exc:
            raise RuntimeError("安装包缺少官方模型下载运行时，请升级 ImageFind") from exc
        self._configure_hf_http_backend()
        temporary = Path(tempfile.mkdtemp(prefix="model-official-", dir=self.settings.data_dir))
        extracted = temporary / "extracted"
        try:
            image_target = extracted / "visual" / "image"
            text_target = extracted / "visual" / "text"
            self._report(progress, 0.08, "下载画面语义模型")
            for attempt in range(1, 4):
                try:
                    snapshot_download(
                        self._repo_id(self.settings.visual_image_model),
                        local_dir=image_target,
                        endpoint=self.settings.model_hf_endpoint,
                        proxies=self._hf_proxies(),
                        ignore_patterns=VISUAL_SNAPSHOT_IGNORE_PATTERNS,
                    )
                    break
                except Exception as exc:
                    if attempt == 3:
                        raise RuntimeError("Hugging Face 画面语义下载阶段失败，请检查镜像或代理") from exc
                    self._report(progress, 0.08, f"画面语义模型下载失败，准备重试（{attempt}/3）")
                    time.sleep(0.25 * attempt)
            self._report(progress, 0.42, "下载多语言文本模型")
            for attempt in range(1, 4):
                try:
                    snapshot_download(
                        self._repo_id(self.settings.visual_text_model),
                        local_dir=text_target,
                        endpoint=self.settings.model_hf_endpoint,
                        proxies=self._hf_proxies(),
                        ignore_patterns=VISUAL_SNAPSHOT_IGNORE_PATTERNS,
                    )
                    break
                except Exception as exc:
                    if attempt == 3:
                        raise RuntimeError("Hugging Face 多语言模型下载阶段失败，请检查镜像或代理") from exc
                    self._report(progress, 0.42, f"多语言模型下载失败，准备重试（{attempt}/3）")
                    time.sleep(0.25 * attempt)
            self._report(progress, 0.58, "下载 OpenVINO Whisper small 音频模型")
            audio_source = temporary / "audio-source"
            for attempt in range(1, 4):
                try:
                    snapshot_download(
                        self.settings.audio_model,
                        local_dir=audio_source,
                        endpoint=self.settings.model_hf_endpoint,
                        proxies=self._hf_proxies(),
                    )
                    break
                except Exception as exc:
                    if attempt == 3:
                        raise RuntimeError("Hugging Face 音频模型下载阶段失败，请检查镜像或代理") from exc
                    self._report(progress, 0.58, f"音频模型下载失败，准备重试（{attempt}/3）")
                    time.sleep(0.25 * attempt)
            audio_target = extracted / "audio"
            preexported_audio = self._activate_downloaded_audio(audio_source, audio_target)
            if not preexported_audio:
                self._report(progress, 0.68, "转换 Whisper small OpenVINO FP16")
                self._export_audio_model(audio_source, audio_target)
            self._report(progress, 0.72, "安装 OCR 模型")
            rapid_root = Path(rapidocr_onnxruntime.__file__).parent / "models"
            ocr_target = extracted / "ocr"
            ocr_target.mkdir(parents=True)
            shutil.copy2(rapid_root / "ch_PP-OCRv4_det_infer.onnx", ocr_target / "det.onnx")
            shutil.copy2(rapid_root / "ch_PP-OCRv4_rec_infer.onnx", ocr_target / "rec.onnx")
            shutil.copy2(rapid_root / "ch_ppocr_mobile_v2.0_cls_infer.onnx", ocr_target / "cls.onnx")
            self._report(progress, 0.78, "下载人物识别模型")
            faces = extracted / "faces"
            base = self.settings.model_zoo_url.rstrip("/")
            files = {
                "detector.xml": f"{base}/face-detection-retail-0004/FP16/face-detection-retail-0004.xml",
                "detector.bin": f"{base}/face-detection-retail-0004/FP16/face-detection-retail-0004.bin",
                "reidentification.xml": (
                    f"{base}/face-reidentification-retail-0095/FP16/face-reidentification-retail-0095.xml"
                ),
                "reidentification.bin": (
                    f"{base}/face-reidentification-retail-0095/FP16/face-reidentification-retail-0095.bin"
                ),
            }
            for name, url in files.items():
                self._download_file(url, faces / name)
            self._report(progress, 0.84, "转换画面语义 OpenVINO 模型")
            self._prepare_visual_openvino(extracted / "visual", progress)
            components = {
                "visual": {
                    "version": (
                        f"{self._repo_id(self.settings.visual_image_model)}+"
                        f"{self._repo_id(self.settings.visual_text_model)}"
                    ),
                    "sources": [
                        f"https://huggingface.co/{self._repo_id(self.settings.visual_image_model)}",
                        f"https://huggingface.co/{self._repo_id(self.settings.visual_text_model)}",
                    ],
                },
                "ocr": {"version": "RapidOCR-PP-OCRv4", "source": RAPIDOCR_SOURCE},
                "audio": {
                    "version": self._audio_version(
                        self.settings.audio_model,
                        preexported=preexported_audio,
                    ),
                    "source": f"https://huggingface.co/{self.settings.audio_model}",
                },
            }
            if faces.exists():
                components["faces"] = {
                    "version": f"open-model-zoo-{MODEL_ZOO_VERSION}",
                    "source": self.settings.model_zoo_url,
                }
            file_paths = sorted(path for path in extracted.rglob("*") if path.is_file())
            manifest = {
                "format_version": 2,
                "version": f"official-{datetime.now(UTC).date().isoformat()}",
                "source": "official-repositories",
                "sources": self.sources(),
                "components": components,
                "visual_image": self._repo_id(self.settings.visual_image_model),
                "visual_text": self._repo_id(self.settings.visual_text_model),
                "created_at": datetime.now(UTC).isoformat(),
                "warnings": [],
                "files": {path.relative_to(extracted).as_posix(): self._sha256(path) for path in file_paths},
            }
            (extracted / "manifest.json").write_text(
                json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8"
            )
            self._report(progress, 0.94, "启用官方模型")
            self._activate(extracted)
            self._report(progress, 0.97, "验证画面与音频推理设备")
            self.repair_component("visual", progress)
            self.repair_component("audio", progress)
            return {"sha256": None, "manifest": manifest}
        except (httpx.HTTPError, OSError) as exc:
            raise RuntimeError(self.friendly_download_error(exc)) from exc
        except Exception as exc:
            if isinstance(exc, RuntimeError) and (str(exc).startswith("安装包缺少") or "下载阶段失败" in str(exc)):
                raise
            raise RuntimeError(self.friendly_download_error(exc)) from exc
        finally:
            shutil.rmtree(temporary, ignore_errors=True)

    def install(
        self,
        url: str | None = None,
        expected_sha256: str | None = None,
        *,
        archive_path: Path | None = None,
        progress: ProgressCallback | None = None,
        component: str = "all",
        variant: str | None = None,
    ) -> dict:
        if component not in {"visual", "ocr", "faces", "audio", "all"}:
            raise ValueError("模型组件必须是 visual、ocr、faces、audio 或 all")
        if component != "all" and (archive_path is not None or url):
            raise ValueError("自定义模型包只支持完整安装")
        if not self._mutation_lock.acquire(blocking=False):
            raise ModelBusyError("已有模型安装或删除任务正在进行")
        try:
            if component == "all":
                original_progress = progress
                components = ("visual", "ocr", "faces", "audio")
                for index, runtime_component in enumerate(components):
                    self.ensure_runtime(
                        runtime_component,
                        lambda value, message, offset=index: self._report(
                            original_progress,
                            (offset + value) / len(components) * 0.2,
                            message,
                        ),
                    )

                def model_progress(value: float, message: str) -> None:
                    self._report(original_progress, 0.2 + value * 0.8, message)

                progress = model_progress
            if archive_path is not None:
                return self._install_archive(archive_path, expected_sha256, progress)
            if component != "all":
                return self._install_official_component(component, progress, variant=variant)
            url = url or self.settings.model_bundle_url
            expected_sha256 = expected_sha256 or self.settings.model_bundle_sha256
            if url:
                return self._download_bundle(url, expected_sha256, progress)
            return self._install_official(progress)
        finally:
            self._mutation_lock.release()

    def _write_manifest(self, manifest: dict) -> None:
        self.settings.models_dir.mkdir(parents=True, exist_ok=True)
        temporary = self.settings.models_dir / ".manifest.json.tmp"
        temporary.write_text(json.dumps(manifest, ensure_ascii=False, indent=2), encoding="utf-8")
        os.replace(temporary, self.settings.models_dir / "manifest.json")
        self._manifest_cached_mtime_ns = -1

    def _visual_cleanup_candidates(self) -> list[Path]:
        visual = self.settings.models_dir / "visual"
        if not visual.is_dir():
            return []
        candidates: list[Path] = []
        for safetensors in visual.rglob("model.safetensors"):
            for name in ("pytorch_model.bin", "tf_model.h5"):
                candidate = safetensors.parent / name
                if candidate.is_file() and not candidate.is_symlink():
                    candidates.append(candidate)
        return sorted(set(candidates))

    def visual_cleanup_status(self) -> dict:
        now = time.monotonic()
        if now - self._cleanup_cached_at < 30 and self._cleanup_cached:
            return dict(self._cleanup_cached)
        candidates = self._visual_cleanup_candidates()
        self._cleanup_cached = {
            "available": bool(candidates),
            "candidate_count": len(candidates),
            "reclaimable_bytes": sum(path.stat().st_size for path in candidates),
        }
        self._cleanup_cached_at = now
        return dict(self._cleanup_cached)

    def _recover_visual_cleanup(self) -> None:
        manifest_files = set((self._manifest().get("files") or {}).keys())
        for quarantine in self.settings.models_dir.glob(".visual-cleanup-*"):
            metadata_path = quarantine / "cleanup.json"
            try:
                paths = json.loads(metadata_path.read_text(encoding="utf-8"))
            except (OSError, ValueError):
                shutil.rmtree(quarantine, ignore_errors=True)
                continue
            for relative in paths if isinstance(paths, list) else []:
                source = quarantine / relative
                target = self.settings.models_dir / relative
                if relative in manifest_files and source.is_file() and not target.exists():
                    target.parent.mkdir(parents=True, exist_ok=True)
                    os.replace(source, target)
            shutil.rmtree(quarantine, ignore_errors=True)

    def cleanup_visual_duplicates(self) -> dict:
        if not self._mutation_lock.acquire(blocking=False):
            raise ModelBusyError("已有模型安装或删除任务正在进行")
        try:
            candidates = self._visual_cleanup_candidates()
            if not candidates:
                return {"removed": 0, "freed_bytes": 0, **self.visual_cleanup_status()}
            manifest = self._manifest()
            quarantine = self.settings.models_dir / f".visual-cleanup-{os.getpid()}-{time.time_ns()}"
            quarantine.mkdir(parents=True)
            relatives = [path.relative_to(self.settings.models_dir).as_posix() for path in candidates]
            (quarantine / "cleanup.json").write_text(json.dumps(relatives), encoding="utf-8")
            freed = sum(path.stat().st_size for path in candidates)
            try:
                for path, relative in zip(candidates, relatives, strict=True):
                    destination = quarantine / relative
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    os.replace(path, destination)
                files = manifest.get("files")
                if isinstance(files, dict):
                    manifest["files"] = {name: digest for name, digest in files.items() if name not in relatives}
                self._write_manifest(manifest)
            except Exception:
                for relative in relatives:
                    source = quarantine / relative
                    target = self.settings.models_dir / relative
                    if source.is_file() and not target.exists():
                        target.parent.mkdir(parents=True, exist_ok=True)
                        os.replace(source, target)
                shutil.rmtree(quarantine, ignore_errors=True)
                raise
            shutil.rmtree(quarantine, ignore_errors=True)
            self._invalidate_component_sizes()
            self._cleanup_cached_at = 0
            return {"removed": len(candidates), "freed_bytes": freed, **self.visual_cleanup_status()}
        finally:
            self._mutation_lock.release()

    def _reset_component(self, component: str) -> None:
        if component in {"visual", "all"}:
            self.embeddings.reset()
        if component in {"ocr", "all"}:
            self.ocr.reset()
        if component in {"faces", "all"}:
            self.faces.reset()
        if component in {"audio", "all"} and self.speech is not None:
            self.speech.reset()

    def uninstall(self, component: str) -> dict:
        if component not in {"visual", "ocr", "faces", "audio", "all"}:
            raise ValueError("模型组件必须是 visual、ocr、faces、audio 或 all")
        if not self._mutation_lock.acquire(blocking=False):
            raise ModelBusyError("已有模型安装或删除任务正在进行")
        try:
            target = self.settings.models_dir
            before_size = self._directory_size(target)
            manifest = self._manifest()
            identifier = f".uninstall-{os.getpid()}-{time.time_ns()}"
            if component == "all":
                freed = self._directory_size(target)
                backup = target.with_name(target.name + identifier)
                if target.exists():
                    target.rename(backup)
                try:
                    target.mkdir(parents=True, exist_ok=True)
                    self._write_manifest({"format_version": 2, "version": None, "components": {}, "files": {}})
                except Exception:
                    shutil.rmtree(target, ignore_errors=True)
                    if backup.exists():
                        backup.rename(target)
                    raise
                shutil.rmtree(backup, ignore_errors=True)
            else:
                component_path = target / component
                freed = self._directory_size(component_path)
                backup = target / identifier
                if component_path.exists():
                    component_path.rename(backup)
                try:
                    components = manifest.get("components")
                    if isinstance(components, dict):
                        components.pop(component, None)
                    files = manifest.get("files")
                    if isinstance(files, dict):
                        manifest["files"] = {
                            name: digest for name, digest in files.items() if not str(name).startswith(f"{component}/")
                        }
                    self._write_manifest(manifest)
                except Exception:
                    if backup.exists() and not component_path.exists():
                        backup.rename(component_path)
                    raise
                shutil.rmtree(backup, ignore_errors=True)
            self._reset_component(component)
            self._invalidate_component_sizes()
            freed = max(0, before_size - self._directory_size(target))
            return {"component": component, "freed_bytes": freed, "component_versions": self.component_versions()}
        finally:
            self._mutation_lock.release()

    def uninstall_audio_variant(self, variant: str) -> dict:
        if variant not in {"small", "medium"}:
            raise ValueError("音频模型变体必须是 small 或 medium")
        if variant == self.settings.audio_model_variant:
            raise ValueError("不能删除正在使用的音频模型，请先切换到另一个模型")
        if not self._mutation_lock.acquire(blocking=False):
            raise ModelBusyError("已有模型安装或删除任务正在进行")
        try:
            self._migrate_legacy_audio_layout()
            path = self.settings.models_dir / "audio" / variant
            before = self._directory_size(path)
            quarantine = self.settings.models_dir / "audio" / f".{variant}.uninstall-{time.time_ns()}"
            if path.exists():
                path.rename(quarantine)
            manifest = self._manifest()
            component = dict((manifest.get("components") or {}).get("audio") or {})
            variants = dict(component.get("variants") or {})
            variants.pop(variant, None)
            component["variants"] = variants
            components = dict(manifest.get("components") or {})
            components["audio"] = component
            manifest["components"] = components
            manifest["files"] = {
                name: digest
                for name, digest in dict(manifest.get("files") or {}).items()
                if not str(name).startswith(f"audio/{variant}/")
            }
            try:
                self._write_manifest(manifest)
            except Exception:
                if quarantine.exists() and not path.exists():
                    quarantine.rename(path)
                raise
            shutil.rmtree(quarantine, ignore_errors=True)
            self._invalidate_component_sizes()
            return {"component": "audio", "variant": variant, "freed_bytes": before}
        finally:
            self._mutation_lock.release()

    def test_proxy(self) -> dict:
        targets = {
            "huggingface": f"{self.settings.model_hf_endpoint.rstrip('/')}/api/models/{HF_IMAGE_REPOSITORY}",
            "openvino": (
                f"{self.settings.model_zoo_url.rstrip('/')}/face-detection-retail-0004/FP16/"
                "face-detection-retail-0004.xml"
            ),
        }
        result: dict[str, dict] = {}
        for name, url in targets.items():
            started = time.monotonic()
            try:
                with self._client(follow_redirects=True, timeout=httpx.Timeout(10, connect=5)) as client:
                    response = client.get(url, headers={"Range": "bytes=0-4095"})
                    response.raise_for_status()
                    if name == "openvino":
                        content_type = response.headers.get("content-type", "").lower()
                        prefix = response.content[:512].lstrip().lower()
                        if "html" in content_type or prefix.startswith((b"<!doctype html", b"<html")):
                            raise ValueError("OpenVINO 地址返回了错误页面")
                result[name] = {
                    "ok": True,
                    "status_code": response.status_code,
                    "latency_ms": round((time.monotonic() - started) * 1000),
                }
            except (httpx.HTTPError, OSError, ValueError) as exc:
                result[name] = {
                    "ok": False,
                    "status_code": getattr(getattr(exc, "response", None), "status_code", None),
                    "latency_ms": round((time.monotonic() - started) * 1000),
                    "error": str(exc) if isinstance(exc, ValueError) else self.friendly_download_error(exc),
                }
        return result
