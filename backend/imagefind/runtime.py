from __future__ import annotations

import hashlib
import importlib
import json
import os
import shutil
import subprocess
import sys
import sysconfig
import tarfile
import tempfile
import threading
import time
import zipfile
from collections.abc import Callable
from pathlib import Path
from typing import cast

import httpx

from . import __version__
from .config import Settings

ProgressCallback = Callable[[float, str], None]
ClientFactory = Callable[..., httpx.Client]

AI_IMPORTS = {
    "visual": ("numpy", "openvino", "optimum.intel", "sentence_transformers", "torch", "transformers"),
    "ocr": ("numpy", "openvino", "rapidocr_onnxruntime"),
    "faces": ("cv2", "numpy", "openvino"),
    "audio": ("numpy", "openvino", "optimum.intel", "torch", "transformers", "webrtcvad"),
}

# RapidOCR declares the desktop opencv-python distribution even though the
# server only needs cv2. Install its fully locked dependencies first, then the
# package itself without dependencies so fnOS never receives two conflicting
# cv2 wheels or an unnecessary GUI runtime.
AI_NO_DEPENDENCIES = {"ocr": ("rapidocr-onnxruntime==1.4.4",)}
AI_RUNTIME_SCHEMA = 3
AI_RUNTIME_DIGEST_FORMAT = "requirements-v1"

# 0.3.16-0.3.19 changed only the release number in the first comment of the
# shared constraints file.  Schema 2 hashed the raw file, so those harmless
# comment edits made every installed component look stale.  Keep the known raw
# digests readable during the schema-3 migration; the semantic digest below is
# still checked, so an actual dependency change cannot be accepted by mistake.
LEGACY_CONSTRAINT_DIGESTS = {
    "1756445d1c3705b156f7b238251c43dfb32c5bc9d4bc06c8d45bb1e5ffe7a6ca": {
        "7d8c9d26b04ec56a35137ee52e40b231120824f1ff70ecb87da037fd77731b10",
        "c381fe04ecce1bb887e7a41966d9ab0e3b61739066a3e064af3177b807ba7289",
        "cbf305260f58761eb2d889b3601398777abbc95399dd52eb8fb9c0a43b4e2f78",
        "3783e4c32c75147d20888ad3c3739d1a4662e5b7cd889b192c0ec3d77ca0d458",
        "3f27c2db264cd09307ec97c53ce0b0464acb3982cd9eb48c52ddde15d8061f80",
    },
    "bdb17c6dc232377b377ad8560143fee85938660e1272b8d2ad0993a898b6153a": {
        "c381fe04ecce1bb887e7a41966d9ab0e3b61739066a3e064af3177b807ba7289",
        "cbf305260f58761eb2d889b3601398777abbc95399dd52eb8fb9c0a43b4e2f78",
        "3783e4c32c75147d20888ad3c3739d1a4662e5b7cd889b192c0ec3d77ca0d458",
        "3f27c2db264cd09307ec97c53ce0b0464acb3982cd9eb48c52ddde15d8061f80",
    }
}

# 0.5.17 adds only the audio-specific WebRTC VAD wheel to the shared pin
# file. Existing schema-3 visual/OCR/faces records remain valid when their own
# requirements and the exact previous constraints digest still match. Audio
# deliberately isn't listed and receives the small incremental dependency.
COMPATIBLE_COMPONENT_CONSTRAINT_DIGESTS = {
    "1756445d1c3705b156f7b238251c43dfb32c5bc9d4bc06c8d45bb1e5ffe7a6ca": {
        "visual": {"bdb17c6dc232377b377ad8560143fee85938660e1272b8d2ad0993a898b6153a"},
        "ocr": {"bdb17c6dc232377b377ad8560143fee85938660e1272b8d2ad0993a898b6153a"},
        "faces": {"bdb17c6dc232377b377ad8560143fee85938660e1272b8d2ad0993a898b6153a"},
    }
}

TOOL_RELEASES = {
    "ffmpeg": {
        "version": "7.0.2",
        "url": "https://johnvansickle.com/ffmpeg/old-releases/ffmpeg-7.0.2-amd64-static.tar.xz",
        "files": {
            "ffmpeg": "e7e7fb30477f717e6f55f9180a70386c62677ef8a4d4d1a5d948f4098aa3eb99",
            "ffprobe": "4f231a1960d83e403d08f7971e271707bec278a9ae18e21b8b5b03186668450d",
        },
    },
    "rclone": {
        "version": "1.74.4",
        "url": "https://downloads.rclone.org/v1.74.4/rclone-v1.74.4-linux-amd64.zip",
        "files": {"rclone": "9f56ca5edfac24a3ed37226c2ba1de69f1ec9e05fa2526cddee5cd97e202be6b"},
    },
}


def _directory_size(path: Path) -> int:
    total = 0
    if not path.exists():
        return 0
    for root, directories, files in os.walk(path, followlinks=False):
        directories[:] = [name for name in directories if not (Path(root) / name).is_symlink()]
        for name in files:
            try:
                total += (Path(root) / name).lstat().st_size
            except OSError:
                continue
    return total


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        while chunk := handle.read(1024 * 1024):
            digest.update(chunk)
    return digest.hexdigest()


def _requirements_lines(path: Path) -> tuple[str, ...]:
    effective = []
    for line in path.read_text(encoding="utf-8").splitlines():
        normalized = line.strip()
        if not normalized or normalized.startswith("#"):
            continue
        effective.append(normalized)
    return tuple(effective)


def _requirements_sha256(path: Path) -> str:
    """Hash effective requirement lines, independent of comments/whitespace."""

    effective = _requirements_lines(path)
    content = "\n".join(effective)
    if effective:
        content += "\n"
    return hashlib.sha256(content.encode()).hexdigest()


class AIDependencyManager:
    """Installs component-specific AI packages outside the core virtualenv."""

    def __init__(
        self,
        settings: Settings,
        proxy_config: Callable[..., dict] | None = None,
    ):
        self.settings = settings
        self.proxy_config = proxy_config
        self.current = settings.ai_site_path
        self.bundled = settings.bundled_ai_runtime
        self.managed = settings.runtime_requirements_dir is not None
        self._lock = threading.Lock()
        self._size_lock = threading.Lock()
        self._size_cached_at = 0.0
        self._size_cached_bytes = 0
        self._states: dict[str, dict[str, str]] = {}
        self._ensure_import_path()

    def _ensure_import_path(self) -> None:
        value = str(self.current)
        if value not in sys.path:
            sys.path.insert(0, value)

    @property
    def stamp_path(self) -> Path:
        return self.current / ".imagefind-runtime.json"

    def _stamp(self) -> dict:
        try:
            value = json.loads(self.stamp_path.read_text(encoding="utf-8"))
            return value if isinstance(value, dict) else {}
        except (OSError, json.JSONDecodeError):
            return {}

    def _requirements(self, component: str) -> Path:
        root = self.settings.runtime_requirements_dir
        if root is None:
            root = Path(__file__).resolve().parents[2] / "requirements" / "runtime-ai"
        path = root / f"{component}.txt"
        if not path.is_file():
            raise RuntimeError(f"缺少 {component} AI 运行时锁文件，请升级 ImageFind")
        return path

    def _constraints(self) -> Path:
        root = self.settings.runtime_requirements_dir
        if root is None:
            root = Path(__file__).resolve().parents[2] / "requirements" / "runtime-ai"
        path = root / "constraints-cp312.txt"
        if not path.is_file():
            raise RuntimeError("缺少 AI 运行时约束锁文件，请升级 ImageFind")
        return path

    @staticmethod
    def _python_abi() -> str:
        return str(sysconfig.get_config_var("SOABI") or f"cp{sys.version_info.major}{sys.version_info.minor}")

    def _component_lock(self, component: str) -> dict[str, str]:
        requirements = self._requirements(component)
        constraints = self._constraints()
        requirement_digest = _requirements_sha256(requirements)
        constraints_digest = _requirements_sha256(constraints)
        combined = hashlib.sha256()
        combined.update(self._python_abi().encode())
        combined.update(requirement_digest.encode())
        combined.update(constraints_digest.encode())
        for value in AI_NO_DEPENDENCIES.get(component, ()):
            combined.update(value.encode())
        return {
            "digest_format": AI_RUNTIME_DIGEST_FORMAT,
            "python_abi": self._python_abi(),
            "requirements_sha256": requirement_digest,
            "constraints_sha256": constraints_digest,
            "digest": combined.hexdigest(),
        }

    def _installed_record(self, component: str) -> dict:
        stamp = self._stamp()
        if stamp.get("schema") not in {2, AI_RUNTIME_SCHEMA}:
            return {}
        components = stamp.get("components")
        if not isinstance(components, dict):
            return {}
        record = components.get(component)
        return record if isinstance(record, dict) else {}

    def _legacy_ready(self, component: str, record: dict, expected: dict[str, str]) -> bool:
        """Accept a schema-2 stamp when only the version comment changed."""

        if self._stamp().get("schema") != 2:
            return False
        legacy_constraints = str(record.get("constraints_sha256") or "")
        if legacy_constraints not in LEGACY_CONSTRAINT_DIGESTS.get(
            expected["constraints_sha256"], set()
        ):
            return False
        legacy_requirements = _sha256(self._requirements(component))
        if (
            record.get("python_abi") != expected["python_abi"]
            or record.get("requirements_sha256") != legacy_requirements
        ):
            return False
        combined = hashlib.sha256()
        combined.update(expected["python_abi"].encode())
        combined.update(legacy_requirements.encode())
        combined.update(legacy_constraints.encode())
        for value in AI_NO_DEPENDENCIES.get(component, ()):
            combined.update(value.encode())
        return record.get("digest") == combined.hexdigest()

    def _compatible_component_ready(self, component: str, record: dict, expected: dict[str, str]) -> bool:
        if self._stamp().get("schema") != AI_RUNTIME_SCHEMA:
            return False
        prior_constraints = str(record.get("constraints_sha256") or "")
        allowed = COMPATIBLE_COMPONENT_CONSTRAINT_DIGESTS.get(
            expected["constraints_sha256"], {}
        ).get(component, set())
        if (
            prior_constraints not in allowed
            or record.get("digest_format") != expected["digest_format"]
            or record.get("python_abi") != expected["python_abi"]
            or record.get("requirements_sha256") != expected["requirements_sha256"]
        ):
            return False
        combined = hashlib.sha256()
        combined.update(expected["python_abi"].encode())
        combined.update(expected["requirements_sha256"].encode())
        combined.update(prior_constraints.encode())
        for value in AI_NO_DEPENDENCIES.get(component, ()):
            combined.update(value.encode())
        return record.get("digest") == combined.hexdigest()

    def _record_ready(self, component: str, expected: dict[str, str] | None = None) -> bool:
        expected = expected or self._component_lock(component)
        record = self._installed_record(component)
        return (
            all(record.get(key) == expected[key] for key in expected)
            or self._legacy_ready(component, record, expected)
            or self._compatible_component_ready(component, record, expected)
        )

    def _covered_by(self, component: str, providers: list[str]) -> bool:
        """Return whether installed providers already contain a component runtime."""

        if not providers:
            return False
        requirements = {
            line for provider in providers for line in _requirements_lines(self._requirements(provider))
        }
        no_dependencies = {
            value for provider in providers for value in AI_NO_DEPENDENCIES.get(provider, ())
        }
        return (
            set(_requirements_lines(self._requirements(component))).issubset(requirements)
            and set(AI_NO_DEPENDENCIES.get(component, ())).issubset(no_dependencies)
        )

    def _ready(self, component: str) -> bool:
        if not self.current.is_dir():
            return False
        try:
            expected = self._component_lock(component)
        except RuntimeError:
            return False
        if self._record_ready(component, expected):
            return True
        providers = [
            candidate
            for candidate in AI_IMPORTS
            if candidate != component and self._record_ready(candidate)
        ]
        return self._covered_by(component, providers)

    def _current_size(self) -> int:
        now = time.monotonic()
        with self._size_lock:
            if now - self._size_cached_at < 30:
                return self._size_cached_bytes
            self._size_cached_bytes = _directory_size(self.current)
            self._size_cached_at = now
            return self._size_cached_bytes

    def _invalidate_size(self) -> None:
        with self._size_lock:
            self._size_cached_at = 0.0

    def status(self) -> dict[str, dict]:
        if self.bundled:
            return {
                component: {"state": "ready", "version": __version__, "size_bytes": 0, "source": "bundled"}
                for component in AI_IMPORTS
            }
        if not self.managed:
            return {
                component: {"state": "external", "version": None, "size_bytes": 0}
                for component in AI_IMPORTS
            }
        result = {}
        shared_size = self._current_size()
        for component in AI_IMPORTS:
            ready = self._ready(component)
            record = self._installed_record(component)
            transient = self._states.get(component, {})
            expected = self._component_lock(component)
            result[component] = {
                "state": transient.get("state") or ("ready" if ready else "missing"),
                "version": (record.get("runtime_version") or self._stamp().get("runtime_version"))
                if ready
                else None,
                "digest": (record.get("digest") or expected["digest"]) if ready else expected["digest"],
                "python_abi": (record.get("python_abi") or expected["python_abi"])
                if ready
                else self._python_abi(),
                "size_bytes": shared_size if ready else 0,
                "error": transient.get("error"),
            }
        return result

    def environment_status(self, component_status: dict[str, dict] | None = None) -> dict:
        if self.bundled:
            return {
                "state": "ready",
                "version": __version__,
                "size_bytes": 0,
                "components": list(AI_IMPORTS),
                "source": "bundled",
            }
        if not self.managed:
            return {"state": "external", "version": None, "size_bytes": 0, "components": list(AI_IMPORTS)}
        component_status = component_status or self.status()
        installed = sorted(
            component
            for component in AI_IMPORTS
            if component_status.get(component, {}).get("state") in {"ready", "external"}
        )
        states = {value.get("state") for value in self._states.values()}
        return {
            "state": "installing" if "installing" in states else ("ready" if installed else "missing"),
            "version": __version__ if installed else None,
            "size_bytes": self._current_size() if installed else 0,
            "components": installed,
            "source": "on_demand",
        }

    @staticmethod
    def _copy_link(source: str, destination: str) -> str:
        try:
            os.link(source, destination)
        except OSError:
            shutil.copy2(source, destination)
        return destination

    def _proxy_environment(self) -> tuple[dict[str, str], list[str]]:
        environment = dict(os.environ)
        secrets: list[str] = []
        if self.proxy_config is None:
            for name in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
                environment.pop(name, None)
            return environment, secrets
        config = self.proxy_config(include_password=True)
        if not config.get("enabled"):
            for name in ("HTTP_PROXY", "HTTPS_PROXY", "http_proxy", "https_proxy", "ALL_PROXY", "all_proxy"):
                environment.pop(name, None)
            return environment, secrets
        proxy_url = str(config.get("url") or "")
        if not proxy_url:
            return environment, secrets
        username = str(config.get("username") or "")
        password = str(config.get("password") or "")
        if username or password:
            from urllib.parse import quote, urlsplit, urlunsplit

            parsed = urlsplit(proxy_url)
            host = parsed.hostname or ""
            if ":" in host and not host.startswith("["):
                host = f"[{host}]"
            encoded_password = quote(password, safe="")
            netloc = f"{quote(username, safe='')}:{encoded_password}@{host}"
            if parsed.port:
                netloc += f":{parsed.port}"
            proxy_url = urlunsplit((parsed.scheme, netloc, parsed.path, parsed.query, ""))
            if password:
                secrets.extend((password, encoded_password))
        environment.update(HTTP_PROXY=proxy_url, HTTPS_PROXY=proxy_url, http_proxy=proxy_url, https_proxy=proxy_url)
        return environment, secrets

    @staticmethod
    def _redact(value: str, secrets: list[str]) -> str:
        for secret in secrets:
            if secret:
                value = value.replace(secret, "***")
        return value[-1600:]

    def _validate(self, target: Path, component: str, environment: dict[str, str]) -> None:
        imports = ";".join(f"import {name}" for name in AI_IMPORTS[component])
        validation_environment = dict(environment)
        prior = validation_environment.get("PYTHONPATH", "")
        validation_environment["PYTHONPATH"] = str(target) + (os.pathsep + prior if prior else "")
        subprocess.run(
            [sys.executable, "-I", "-c", f"import sys;sys.path.insert(0,{str(target)!r});{imports}"],
            check=True,
            capture_output=True,
            text=True,
            timeout=120,
            env=validation_environment,
        )

    @staticmethod
    def _install_with_heartbeat(
        command: list[str],
        *,
        component: str,
        phase_start: float,
        phase_end: float,
        progress: ProgressCallback | None,
        environment: dict[str, str],
    ) -> subprocess.CompletedProcess[str]:
        outcome: dict[str, object] = {}

        def install() -> None:
            try:
                outcome["result"] = subprocess.run(
                    command,
                    capture_output=True,
                    text=True,
                    timeout=3600,
                    env=environment,
                )
            except BaseException as exc:  # propagated on the calling job thread
                outcome["error"] = exc

        if progress:
            progress(phase_start, f"开始下载并安装 {component} AI 依赖")
        started = time.monotonic()
        worker = threading.Thread(target=install, name=f"imagefind-pip-{component}", daemon=True)
        worker.start()
        while worker.is_alive():
            worker.join(timeout=5)
            if worker.is_alive() and progress:
                elapsed = max(1, round(time.monotonic() - started))
                # pip does not expose a stable aggregate byte count. Advance
                # conservatively for five minutes, then keep the elapsed-time
                # heartbeat visible until validation can confirm completion.
                fraction = min(0.9, elapsed / 300)
                value = phase_start + (phase_end - phase_start) * fraction
                minutes, seconds = divmod(elapsed, 60)
                waited = f"{minutes} 分 {seconds} 秒" if minutes else f"{seconds} 秒"
                progress(value, f"正在下载并安装 {component} AI 依赖 · 已等待 {waited}")
        error = outcome.get("error")
        if isinstance(error, BaseException):
            raise error
        result = cast(subprocess.CompletedProcess[str], outcome["result"])
        if progress:
            progress(phase_end, f"{component} AI 依赖安装完成")
        return result

    def ensure(self, component: str, progress: ProgressCallback | None = None) -> None:
        if component not in AI_IMPORTS:
            raise ValueError("AI 运行时组件无效")
        if self.bundled:
            imports = AI_IMPORTS[component]
            for index, name in enumerate(imports, start=1):
                if progress:
                    progress((index - 1) / len(imports), f"校验内置 {component} AI 运行环境")
                try:
                    importlib.import_module(name)
                except Exception as exc:
                    raise RuntimeError(f"内置 {component} AI 运行环境不可用：{type(exc).__name__}: {exc}") from exc
            if progress:
                progress(1, "内置 AI 运行环境已就绪")
            return
        if not self.managed:
            if progress:
                progress(1, "使用外部 AI 运行环境")
            return
        if self._ready(component):
            if progress:
                progress(1, "AI 运行依赖已就绪")
            return
        with self._lock:
            if self._ready(component):
                return
            self.settings.runtime_dir.mkdir(parents=True, exist_ok=True)
            self._requirements(component)
            constraints = self._constraints()
            stage = Path(tempfile.mkdtemp(prefix="ai-runtime-", dir=self.settings.runtime_dir))
            backup = self.current.with_name(f"{self.current.name}.previous-{os.getpid()}-{time.time_ns()}")
            environment, secret_values = self._proxy_environment()
            environment["PIP_INDEX_URL"] = self.settings.pip_index_url
            if self.settings.pytorch_index_url:
                environment["PIP_EXTRA_INDEX_URL"] = self.settings.pytorch_index_url
            else:
                environment.pop("PIP_EXTRA_INDEX_URL", None)
            environment["PIP_DEFAULT_TIMEOUT"] = "60"
            environment["PIP_RETRIES"] = "3"
            self._states[component] = {"state": "installing", "error": ""}
            try:
                preserved = [name for name in AI_IMPORTS if name != component and self._ready(name)]
                desired = [name for name in AI_IMPORTS if name == component or name in preserved]
                if progress:
                    progress(0.05, f"准备 {component} AI 运行环境")
                if preserved:
                    shutil.copytree(
                        self.current,
                        stage,
                        copy_function=self._copy_link,
                        symlinks=True,
                        dirs_exist_ok=True,
                    )
                commands = []
                commands.append(
                    [
                        sys.executable,
                        "-m",
                        "pip",
                        "install",
                        "--disable-pip-version-check",
                        "--no-input",
                        "--upgrade",
                        "--target",
                        str(stage),
                        "--constraint",
                        str(constraints),
                        "--requirement",
                        str(self._requirements(component)),
                    ]
                )
                for requirement in AI_NO_DEPENDENCIES.get(component, ()):
                    commands.append(
                        [
                            sys.executable,
                            "-m",
                            "pip",
                            "install",
                            "--disable-pip-version-check",
                            "--no-input",
                            "--upgrade",
                            "--no-deps",
                            "--target",
                            str(stage),
                            requirement,
                        ]
                    )
                for index, install_command in enumerate(commands):
                    span = 0.68 / len(commands)
                    result = self._install_with_heartbeat(
                        install_command,
                        component=component,
                        phase_start=0.1 + index * span,
                        phase_end=0.1 + (index + 1) * span,
                        progress=progress,
                        environment=environment,
                    )
                    if result.returncode:
                        detail = self._redact(result.stderr or result.stdout, secret_values)
                        raise RuntimeError(f"AI 运行依赖安装失败：{detail.strip() or 'pip 返回错误'}")
                if progress:
                    progress(0.86, "校验 AI 运行依赖")
                for target_component in desired:
                    self._validate(stage, target_component, environment)
                installed_at = time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())
                component_records = {
                    target_component: {
                        **self._component_lock(target_component),
                        "runtime_version": __version__,
                        "installed_at": installed_at,
                    }
                    for target_component in desired
                }
                # The preserved layer uses hard links for an atomic, space-
                # efficient stage. Break the old stamp link before replacing
                # it so a failed activation cannot mutate the active record.
                (stage / self.stamp_path.name).unlink(missing_ok=True)
                (stage / ".imagefind-runtime.json").write_text(
                    json.dumps(
                        {
                            "schema": AI_RUNTIME_SCHEMA,
                            "runtime_version": __version__,
                            "python_abi": self._python_abi(),
                            "components": component_records,
                        },
                        ensure_ascii=False,
                        indent=2,
                    ),
                    encoding="utf-8",
                )
                if self.current.exists():
                    self.current.rename(backup)
                try:
                    stage.rename(self.current)
                except Exception:
                    if backup.exists():
                        backup.rename(self.current)
                    raise
                shutil.rmtree(backup, ignore_errors=True)
                importlib.invalidate_caches()
                self._ensure_import_path()
                self._invalidate_size()
                self._states.pop(component, None)
                if progress:
                    progress(1, "AI 运行依赖安装完成")
            except subprocess.TimeoutExpired as exc:
                self._states[component] = {"state": "error", "error": "AI 运行依赖安装超时"}
                raise RuntimeError("AI 运行依赖安装超时，请检查网络或代理后重试") from exc
            except Exception as exc:
                detail = self._redact(str(exc), secret_values)
                self._states[component] = {"state": "error", "error": detail[-300:]}
                raise
            finally:
                shutil.rmtree(stage, ignore_errors=True)


class RuntimeToolManager:
    """Prefers compatible system tools and atomically installs a private fallback."""

    def __init__(self, settings: Settings, client_factory: ClientFactory | None = None):
        self.settings = settings
        self.client_factory = client_factory or httpx.Client
        self.root = settings.runtime_dir / "tools"
        self._lock = threading.Lock()
        self._resolved: dict[str, str] = {}

    def set_client_factory(self, factory: ClientFactory) -> None:
        self.client_factory = factory

    @staticmethod
    def _works(path: str, name: str) -> bool:
        try:
            result = subprocess.run(
                [path, "version"] if name == "rclone" else [path, "-version"],
                capture_output=True,
                text=True,
                timeout=10,
                check=True,
            )
            if name != "rclone":
                return bool(result.stdout.strip())
            backends = subprocess.run(
                [path, "help", "backends"],
                capture_output=True,
                text=True,
                timeout=10,
                check=True,
            ).stdout.lower()
            return "webdav" in backends and "crypt" in backends
        except (OSError, subprocess.SubprocessError):
            return False

    def _system_candidate(self, name: str, configured: str) -> str | None:
        candidates: list[str] = []
        found = shutil.which(configured)
        if found:
            candidates.append(found)
        configured_path = Path(configured)
        if configured_path.is_file():
            candidates.append(str(configured_path))
        candidates.extend(
            str(path)
            for path in (
                Path(f"/var/apps/{name}/target/bin/{name}"),
                Path(f"/usr/local/bin/{name}"),
                Path(f"/usr/bin/{name}"),
            )
            if path.is_file()
        )
        for candidate in dict.fromkeys(candidates):
            if self._works(candidate, name):
                return candidate
        return None

    def _download(self, url: str, destination: Path) -> None:
        partial = destination.with_suffix(destination.suffix + ".part")
        last_error: Exception | None = None
        for attempt in range(1, 4):
            try:
                existing = partial.stat().st_size if partial.exists() else 0
                headers = {"Range": f"bytes={existing}-"} if existing else {}
                with self.client_factory(follow_redirects=True, timeout=httpx.Timeout(120, connect=20)) as client:
                    with client.stream("GET", url, headers=headers) as response:
                        response.raise_for_status()
                        append = bool(existing and response.status_code == 206)
                        with partial.open("ab" if append else "wb") as output:
                            for chunk in response.iter_bytes(1024 * 1024):
                                output.write(chunk)
                os.replace(partial, destination)
                return
            except (httpx.HTTPError, OSError) as exc:
                last_error = exc
                if attempt < 3:
                    time.sleep(attempt * 0.5)
        raise RuntimeError("运行时工具下载失败，请检查网络或代理后重试") from last_error

    @staticmethod
    def _archive_member(archive, name: str):
        members = archive.getmembers() if isinstance(archive, tarfile.TarFile) else archive.infolist()
        return next(
            (
                member
                for member in members
                if Path(member.name if isinstance(member, tarfile.TarInfo) else member.filename).name == name
                and (member.isfile() if isinstance(member, tarfile.TarInfo) else not member.is_dir())
            ),
            None,
        )

    def _install_release(self, release_name: str) -> None:
        release = TOOL_RELEASES[release_name]
        self.settings.runtime_dir.mkdir(parents=True, exist_ok=True)
        temporary = Path(tempfile.mkdtemp(prefix=f"{release_name}-", dir=self.settings.runtime_dir))
        archive_path = temporary / ("release.zip" if release_name == "rclone" else "release.tar.xz")
        stage = temporary / "stage"
        stage.mkdir()
        try:
            if self.root.is_dir():
                shutil.copytree(self.root, stage, dirs_exist_ok=True, symlinks=True)
            self._download(str(release["url"]), archive_path)
            opener = zipfile.ZipFile if release_name == "rclone" else tarfile.open
            with opener(archive_path) as archive:
                for name, digest in dict(release["files"]).items():
                    member = self._archive_member(archive, name)
                    if member is None:
                        raise RuntimeError(f"运行时工具包缺少 {name}")
                    source = (
                        archive.extractfile(member)
                        if isinstance(archive, tarfile.TarFile)
                        else archive.open(member)
                    )
                    if source is None:
                        raise RuntimeError(f"运行时工具包无法读取 {name}")
                    target = stage / name
                    with source, target.open("wb") as output:
                        shutil.copyfileobj(source, output)
                    if _sha256(target) != digest:
                        raise RuntimeError(f"{name} SHA-256 校验失败")
                    target.chmod(0o755)
            backup = self.root.with_name(f"{self.root.name}.previous-{os.getpid()}-{time.time_ns()}")
            if self.root.exists():
                self.root.rename(backup)
            try:
                stage.rename(self.root)
            except Exception:
                if backup.exists():
                    backup.rename(self.root)
                raise
            shutil.rmtree(backup, ignore_errors=True)
        finally:
            shutil.rmtree(temporary, ignore_errors=True)

    def _resolve(self, name: str, configured: str, release_name: str) -> str:
        cached = self._resolved.get(name)
        if cached and self._works(cached, name):
            return cached
        system = self._system_candidate(name, configured)
        if system:
            self._resolved[name] = system
            return system
        bundled = self.settings.bundled_tools_dir / name if self.settings.bundled_tools_dir else None
        if bundled is not None and self._works(str(bundled), name):
            self._resolved[name] = str(bundled)
            return str(bundled)
        private = self.root / name
        if not self._works(str(private), name):
            with self._lock:
                if not self._works(str(private), name):
                    self._install_release(release_name)
        if not self._works(str(private), name):
            raise RuntimeError(f"{name} 运行时安装后兼容性检测失败")
        self._resolved[name] = str(private)
        return str(private)

    def ffmpeg(self) -> str:
        return self._resolve("ffmpeg", self.settings.ffmpeg_path, "ffmpeg")

    def ffprobe(self) -> str:
        return self._resolve("ffprobe", self.settings.ffprobe_path, "ffmpeg")

    def rclone(self) -> str:
        return self._resolve("rclone", self.settings.rclone_path, "rclone")
