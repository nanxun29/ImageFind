from __future__ import annotations

import hashlib
import json
import os
import secrets
import shutil
import signal
import socket
import subprocess
import tempfile
import threading
import time
import uuid
from collections.abc import Iterable
from dataclasses import dataclass, field
from datetime import UTC, datetime
from pathlib import Path, PurePosixPath
from urllib.parse import quote, unquote, urlencode, urljoin, urlsplit, urlunsplit

import httpx

from .config import Settings
from .runtime import RuntimeToolManager


def safe_relative_path(value: str, *, allow_empty: bool = True) -> str:
    value = value.replace("\\", "/").strip("/")
    if not value:
        if allow_empty:
            return ""
        raise ValueError("路径不能为空")
    path = PurePosixPath(value)
    if path.is_absolute() or any(part in {"", ".", ".."} for part in path.parts):
        raise ValueError("路径无效")
    if any("\x00" in part for part in path.parts):
        raise ValueError("路径包含无效字符")
    return path.as_posix()


class PermanentTransferError(RuntimeError):
    """Retrying the same input/configuration cannot repair this failure."""


def crypt_safe_filename(name: str, limit: int = 143) -> str:
    """Standard crypt pads UTF-8 to AES blocks then base32 encodes it.

    At most 143 plaintext bytes fit in a 255-byte local name. Keep the
    extension and a stable digest so two long names never collapse together.
    """
    if len(name.encode("utf-8")) <= limit:
        return name
    suffix = PurePosixPath(name).suffix
    digest = hashlib.sha256(name.encode("utf-8")).hexdigest()[:12]
    ending = f"~{digest}{suffix}"
    budget = limit - len(ending.encode("utf-8"))
    if budget < 1:
        raise PermanentTransferError("文件扩展名过长，请缩短文件名后重试")
    prefix = name[: -len(suffix)] if suffix else name
    prefix = prefix.encode("utf-8")[:budget].decode("utf-8", errors="ignore")
    return prefix + ending


def crypt_safe_key(key: str) -> str:
    parts = safe_relative_path(key, allow_empty=False).split("/")
    if any(len(part.encode("utf-8")) > 143 for part in parts[:-1]):
        raise PermanentTransferError("目标目录名称过长，无法加密，请选择名称较短的目录")
    return "/".join([*parts[:-1], crypt_safe_filename(parts[-1])])


def quoted_path(value: str) -> str:
    key = safe_relative_path(value)
    return "/".join(quote(part, safe="") for part in PurePosixPath(key).parts)


def alist_webdav_url(base_url: str, root_path: str = "") -> str:
    base = base_url.rstrip("/") + "/dav/"
    root = safe_relative_path(root_path)
    return urljoin(base, quoted_path(root).rstrip("/") + "/") if root else base


def openlist_endpoint_from_webdav_url(webdav_url: str) -> tuple[str, str] | None:
    """Infer an OpenList API origin/root from an explicit ``/dav/...`` URL.

    This is only a candidate. Callers must authenticate and probe the API
    before treating an ordinary WebDAV source as OpenList-compatible.
    """

    parsed = urlsplit(webdav_url)
    if parsed.scheme not in {"http", "https"} or not parsed.netloc:
        return None
    raw_parts = [part for part in parsed.path.strip("/").split("/") if part]
    decoded_parts = [unquote(part) for part in raw_parts]
    try:
        dav_index = next(index for index, part in enumerate(decoded_parts) if part.lower() == "dav")
    except StopIteration:
        return None
    prefix = "/" + "/".join(raw_parts[:dav_index]) if dav_index else ""
    api_base = urlunsplit((parsed.scheme, parsed.netloc, prefix, "", "")).rstrip("/")
    root_path = safe_relative_path("/".join(decoded_parts[dav_index + 1 :]))
    return api_base, root_path


class AlistClient:
    """AList/OpenList v3 control-plane client.

    Besides resolving direct links this client owns the native server-side
    copy contract used by uploads.  Credentials and tokens never leave the
    backend process; a 401 response refreshes the in-memory token once.
    """

    def __init__(
        self,
        base_url: str,
        username: str,
        password: str,
        *,
        root_path: str = "",
        verify_tls: bool = True,
        timeout: float = 30,
    ):
        self.base_url = base_url.rstrip("/") + "/"
        self.username = username
        self.password = password
        self.root_path = safe_relative_path(root_path)
        self.client = httpx.Client(verify=verify_tls, timeout=timeout, follow_redirects=False)
        self._token = ""

    def close(self) -> None:
        self.client.close()

    def _api(self, path: str) -> str:
        return urljoin(self.base_url, "api/" + path.lstrip("/"))

    @staticmethod
    def _payload(response: httpx.Response) -> dict:
        response.raise_for_status()
        try:
            payload = response.json()
        except json.JSONDecodeError as exc:
            raise RuntimeError("AList 返回了无效 JSON") from exc
        code = payload.get("code", response.status_code)
        try:
            code = int(code)
        except (TypeError, ValueError):
            code = response.status_code
        if code not in {200, 201}:
            raise RuntimeError(payload.get("message") or f"AList API 错误：{code}")
        return payload.get("data") or {}

    def login(self) -> None:
        data = self._payload(
            self.client.post(
                self._api("auth/login"),
                json={"username": self.username, "password": self.password},
            )
        )
        self._token = str(data.get("token") or "")
        if not self._token:
            raise RuntimeError("AList 登录响应中没有 Token")

    def _post(self, path: str, body: dict, *, retry: bool = True) -> dict:
        if not self._token:
            self.login()
        response = self.client.post(
            self._api(path),
            json=body,
            headers={"Authorization": self._token},
        )
        # OpenList normally uses HTTP 401, while some reverse proxies return
        # HTTP 200 with an application-level code=401.  Treat both forms as
        # an expired token and retry exactly once.
        app_code: int | None = None
        try:
            raw_code = response.json().get("code")
            app_code = int(raw_code) if raw_code is not None else None
        except (ValueError, TypeError, json.JSONDecodeError):
            pass
        if (response.status_code == 401 or app_code == 401) and retry:
            self._token = ""
            return self._post(path, body, retry=False)
        return self._payload(response)

    def _post_optional(self, path: str, body: dict) -> dict | None:
        try:
            return self._post(path, body)
        except RuntimeError as exc:
            message = str(exc).lower()
            if any(marker in message for marker in ("not found", "object not found", "does not exist", "不存在")):
                return None
            raise

    @staticmethod
    def _absolute_path(path: str) -> str:
        return "/" + safe_relative_path(path)

    def object_info(self, path: str, *, refresh: bool = False) -> dict | None:
        """Return an OpenList object or ``None`` when it is absent."""

        return self._post_optional("fs/get", {"path": self._absolute_path(path), "password": "", "refresh": refresh})

    def refresh_directory(self, path: str) -> None:
        """Invalidate the directory cache used by providers' object lookups."""
        self._post(
            "fs/list",
            {
                "path": self._absolute_path(path),
                "password": "",
                "page": 1,
                "per_page": 1,
                "refresh": True,
            },
        )

    def ensure_directory(self, path: str) -> None:
        current = ""
        for part in PurePosixPath(safe_relative_path(path)).parts:
            current = "/".join(value for value in (current, part) if value)
            existing = self.object_info(current)
            if existing is not None:
                if not bool(existing.get("is_dir")):
                    raise RuntimeError("OpenList 目标路径已存在且不是目录")
                continue
            try:
                self._post("fs/mkdir", {"path": self._absolute_path(current)})
            except RuntimeError as exc:
                if not any(marker in str(exc).lower() for marker in ("exist", "已存在")):
                    raise

    def copy_file(self, source_path: str, target_path: str) -> list[str]:
        source = safe_relative_path(source_path, allow_empty=False)
        target = safe_relative_path(target_path, allow_empty=False)
        if posix_name(source) != posix_name(target):
            raise ValueError("OpenList 复制的源文件名与目标暂存文件名必须一致")
        data = self._post(
            "fs/copy",
            {
                "src_dir": self._absolute_path(str(PurePosixPath(source).parent)),
                "dst_dir": self._absolute_path(str(PurePosixPath(target).parent)),
                "names": [posix_name(source)],
                "overwrite": False,
                "skip_existing": False,
                "merge": False,
            },
        )
        tasks = data.get("tasks") if isinstance(data, dict) else None
        return [str(item.get("id")) for item in tasks or [] if isinstance(item, dict) and item.get("id")]

    def copy_task_info(self, task_id: str) -> dict | None:
        if not task_id:
            return None
        path = "task/copy/info?" + urlencode({"tid": task_id})
        return self._post_optional(path, {})

    def cancel_copy_task(self, task_id: str) -> bool:
        if not task_id:
            return True
        path = "task/copy/cancel?" + urlencode({"tid": task_id})
        try:
            self._post(path, {})
            return True
        except RuntimeError as exc:
            return any(marker in str(exc).lower() for marker in ("not found", "finished", "不存在", "已完成"))

    def move_file(self, source_path: str, target_directory: str, *, overwrite: bool = False) -> None:
        source = safe_relative_path(source_path, allow_empty=False)
        target = safe_relative_path(target_directory)
        self._post(
            "fs/move",
            {
                "src_dir": self._absolute_path(str(PurePosixPath(source).parent)),
                "dst_dir": self._absolute_path(target),
                "names": [posix_name(source)],
                "overwrite": bool(overwrite),
            },
        )

    def rename(self, path: str, new_name: str) -> None:
        if not new_name or "/" in new_name or "\\" in new_name:
            raise ValueError("OpenList 新文件名无效")
        self._post("fs/rename", {"path": self._absolute_path(path), "name": new_name})

    def remove(self, path: str) -> None:
        key = safe_relative_path(path, allow_empty=False)
        try:
            self._post(
                "fs/remove",
                {
                    "dir": self._absolute_path(str(PurePosixPath(key).parent)),
                    "names": [posix_name(key)],
                },
            )
        except RuntimeError as exc:
            if not any(marker in str(exc).lower() for marker in ("not found", "不存在")):
                raise

    def raw_url(self, relative_path: str) -> str:
        return self.raw_access(relative_path)["url"]

    def raw_access(self, relative_path: str) -> dict:
        """Resolve one object without exposing the OpenList login token.

        Newer OpenList releases may attach driver-specific request headers to
        the object response. Necessary provider headers may leave the backend,
        while ImageFind/OpenList credentials and hop-by-hop headers may not.
        """

        key = safe_relative_path(relative_path, allow_empty=False)
        full = "/" + "/".join(part for part in (self.root_path, key) if part)
        data = self._post("fs/get", {"path": full, "password": ""})
        raw = str(data.get("raw_url") or "")
        if not raw:
            raise RuntimeError("AList 驱动没有提供可用直链")
        source_headers = data.get("header") or data.get("headers") or {}
        if not isinstance(source_headers, dict):
            source_headers = {}
        blocked = {"connection", "content-length", "host", "proxy-authorization", "range", "set-cookie"}
        headers: dict[str, str] = {}
        for name, value in source_headers.items():
            if not isinstance(value, (str, int, float)):
                continue
            header_name = str(name)
            header_value = str(value)
            lowered_value = header_value.lower()
            if header_name.lower() in blocked:
                continue
            if self._token and self._token in header_value:
                continue
            if self.password and self.password in header_value:
                continue
            if "imagefind_session=" in lowered_value or "imagefind_gateway_session=" in lowered_value:
                continue
            headers[header_name] = header_value
        try:
            size = int(data.get("size")) if data.get("size") is not None else None
        except (TypeError, ValueError):
            size = None
        return {"url": urljoin(self.base_url, raw), "headers": headers, "size": size}

    def put_stream(
        self,
        relative_path: str,
        content: Iterable[bytes],
        *,
        size_bytes: int,
        content_sha256: str,
        timeout: httpx.Timeout | float,
    ) -> dict:
        """Upload through OpenList's streaming API with a trusted SHA-256.

        OpenList's WebDAV endpoint does not copy digest headers into its
        FileStreamer. Drivers such as 139Yun then cache the entire request to
        calculate SHA-256 before uploading any parts, which can consume one
        file's worth of memory/disk. The native streaming API accepts the
        digest explicitly and can pass the body straight to the driver.
        """

        key = safe_relative_path(relative_path, allow_empty=False)
        full_path = "/" + "/".join(part for part in (self.root_path, key) if part)
        if not self._token:
            self.login()
        response = self.client.put(
            self._api("fs/put"),
            headers={
                "Authorization": self._token,
                "File-Path": quote(full_path, safe="/"),
                "Content-Length": str(size_bytes),
                "Content-Type": "application/octet-stream",
                "X-File-Sha256": content_sha256,
                "As-Task": "false",
                "Overwrite": "true",
            },
            content=content,
            timeout=timeout,
        )
        return self._payload(response)

    def probe(self) -> None:
        self._post("fs/list", {"path": "/" + self.root_path, "password": "", "page": 1, "per_page": 1})


def posix_name(path: str) -> str:
    return PurePosixPath(path).name


@dataclass(slots=True)
class RcloneEndpoint:
    url: str
    username: str
    password: str
    process: subprocess.Popen
    config_path: Path
    instance_dir: Path
    registry_path: Path
    source_id: str = ""
    active_refs: int = 0
    last_access_at: float = field(default_factory=time.time)
    retired: bool = False


@dataclass(slots=True)
class RcloneLease:
    """Keep a managed rclone endpoint alive for one consumer."""

    endpoint: RcloneEndpoint
    manager: RcloneManager
    _closed: bool = False

    @property
    def url(self) -> str:
        return self.endpoint.url

    @property
    def username(self) -> str:
        return self.endpoint.username

    @property
    def password(self) -> str:
        return self.endpoint.password

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        self.manager.release(self.endpoint)

    def __enter__(self) -> RcloneLease:
        return self

    def __exit__(self, *_args) -> None:
        self.close()


class RcloneManager:
    """Runs a private loopback WebDAV endpoint for each rclone crypt source."""

    def __init__(self, settings: Settings, tools: RuntimeToolManager | None = None):
        self.settings = settings
        self.tools = tools
        self._lock = threading.RLock()
        self._reconcile_lock = threading.Lock()
        self._endpoints: dict[str, RcloneEndpoint] = {}
        self._retired_endpoints: list[RcloneEndpoint] = []
        self._orphaned_instances = 0
        self._draining_instances = 0
        self._reclaimed_instances = 0
        self._orphan_observations: dict[tuple[int, int], dict] = {}
        self._last_reconcile_at: str | None = None
        self._orphan_reasons: dict[str, int] = {}
        self._status_cache_at = 0.0
        self._status_cache: dict = {}
        self.reconcile_orphans()

    @staticmethod
    def _process_identity(pid: int) -> tuple[int, int] | None:
        try:
            status = Path(f"/proc/{pid}/status").read_text(encoding="utf-8")
            ppid = int(next(line.split()[1] for line in status.splitlines() if line.startswith("PPid:")))
            stat = Path(f"/proc/{pid}/stat").read_text(encoding="utf-8").split()
            return ppid, int(stat[21])
        except (OSError, ValueError, IndexError, StopIteration):
            return None

    @staticmethod
    def _io_bytes(pid: int) -> tuple[int, int] | None:
        try:
            values = {}
            for line in Path(f"/proc/{pid}/io").read_text(encoding="utf-8").splitlines():
                name, _, value = line.partition(":")
                if name in {"read_bytes", "write_bytes"}:
                    values[name] = int(value.strip())
            return values.get("read_bytes", 0), values.get("write_bytes", 0)
        except (OSError, ValueError):
            return None

    def _managed_command(self, pid: int) -> bool:
        try:
            arguments = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")
        except OSError:
            return False
        decoded = [value.decode("utf-8", errors="replace") for value in arguments if value]
        if not decoded or Path(decoded[0]).name != "rclone" or "serve" not in decoded or "webdav" not in decoded:
            return False
        roots = []
        for option in ("--config", "--cache-dir"):
            try:
                roots.append(Path(decoded[decoded.index(option) + 1]).resolve())
            except (ValueError, IndexError, OSError):
                return False
        root = self.settings.rclone_dir.resolve()
        return all(path == root or root in path.parents for path in roots)

    def _cache_dir_for_pid(self, pid: int) -> Path | None:
        """Return the cache directory of a managed rclone process.

        This is deliberately read from procfs instead of trusting a registry:
        old releases used a shared ``data/rclone/cache`` directory and did not
        leave an instance registry behind.
        """
        try:
            arguments = Path(f"/proc/{pid}/cmdline").read_bytes().split(b"\0")
        except OSError:
            return None
        decoded = [value.decode("utf-8", errors="replace") for value in arguments if value]
        if not decoded or Path(decoded[0]).name != "rclone" or "serve" not in decoded or "webdav" not in decoded:
            return None
        try:
            cache = Path(decoded[decoded.index("--cache-dir") + 1]).resolve()
            config = Path(decoded[decoded.index("--config") + 1]).resolve()
        except (ValueError, IndexError, OSError):
            return None
        root = self.settings.rclone_dir.resolve()
        if not (config == root or root in config.parents):
            return None
        return cache

    def _cache_dir_in_use(self, cache_dir: Path) -> bool:
        """Check managed rclone processes before touching a cache directory."""
        target = cache_dir.resolve()
        proc_root = Path("/proc")
        try:
            pids = [entry.name for entry in proc_root.iterdir() if entry.name.isdigit()]
        except OSError:
            return True
        for value in pids:
            cache = self._cache_dir_for_pid(int(value))
            if cache == target:
                return True
        return False

    def _registry_matches(self, pid: int, start_ticks: int) -> bool | None:
        instances = self.settings.rclone_dir / "instances"
        found = False
        for registry in instances.glob("*/*/instance.json") if instances.is_dir() else ():
            try:
                value = json.loads(registry.read_text(encoding="utf-8"))
            except (OSError, ValueError, TypeError, json.JSONDecodeError):
                continue
            if int(value.get("pid") or 0) != pid:
                continue
            found = True
            return int(value.get("start_ticks") or -1) == start_ticks
        return None if not found else False

    def _cleanup_registered_instance(self, pid: int, start_ticks: int) -> None:
        """Remove only the generated instance directory owned by this PID."""

        instances = self.settings.rclone_dir / "instances"
        for registry in instances.glob("*/*/instance.json") if instances.is_dir() else ():
            try:
                value = json.loads(registry.read_text(encoding="utf-8"))
                matches = int(value.get("pid") or 0) == pid and int(value.get("start_ticks") or -1) == start_ticks
            except (OSError, ValueError, TypeError, json.JSONDecodeError):
                continue
            if matches:
                shutil.rmtree(registry.parent, ignore_errors=True)

    def _has_open_cache_file(self, pid: int) -> bool:
        root = self.settings.rclone_dir.resolve()
        descriptors = Path(f"/proc/{pid}/fd")
        try:
            entries = list(descriptors.iterdir())
        except OSError:
            return True
        for descriptor in entries:
            try:
                target = Path(os.readlink(descriptor)).resolve()
            except (OSError, ValueError):
                continue
            if root in target.parents and "cache" in target.parts:
                return True
        return False

    @staticmethod
    def _has_established_connection(pid: int) -> bool:
        try:
            descriptors = list(Path(f"/proc/{pid}/fd").iterdir())
        except OSError:
            return True
        socket_inodes: set[str] = set()
        for descriptor in descriptors:
            try:
                target = os.readlink(descriptor)
            except OSError:
                # File descriptors can disappear while /proc is inspected.
                # One racing descriptor is not proof that the process is busy.
                continue
            if target.startswith("socket:[") and target.endswith("]"):
                socket_inodes.add(target[8:-1])
        if not socket_inodes:
            return False
        for table in (Path("/proc/net/tcp"), Path("/proc/net/tcp6")):
            try:
                lines = table.read_text(encoding="utf-8").splitlines()[1:]
            except OSError:
                return True
            for line in lines:
                fields = line.split()
                if len(fields) > 9 and fields[3] == "01" and fields[9] in socket_inodes:
                    return True
        return False

    @staticmethod
    def _terminate_pid(pid: int) -> None:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            return
        deadline = time.monotonic() + 5
        while time.monotonic() < deadline:
            if not Path(f"/proc/{pid}").exists():
                return
            time.sleep(0.1)
        try:
            os.kill(pid, signal.SIGKILL)
        except ProcessLookupError:
            pass

    def reconcile_orphans(self) -> dict[str, int]:
        """Reap identity-checked orphans after three idle samples over two minutes."""

        # A manual check can coincide with the periodic maintenance task.
        # Serialize the observation series so one process never receives two
        # artificial idle samples in the same instant.
        with self._reconcile_lock:
            return self._reconcile_orphans_locked()

    def _reconcile_orphans_locked(self) -> dict[str, int]:

        matched = reaped = verifying = unresolved = 0
        reasons: dict[str, int] = {}
        now = time.monotonic()
        live: set[tuple[int, int]] = set()
        proc = Path("/proc")
        try:
            candidates = [int(path.name) for path in proc.iterdir() if path.name.isdigit()]
        except OSError:
            candidates = []
        for pid in candidates:
            identity = self._process_identity(pid)
            if not identity or identity[0] != 1 or not self._managed_command(pid):
                continue
            registry_match = self._registry_matches(pid, identity[1])
            if registry_match is False:
                unresolved += 1
                reasons["registry_mismatch"] = reasons.get("registry_mismatch", 0) + 1
                continue
            matched += 1
            key = (pid, identity[1])
            live.add(key)
            io_bytes = self._io_bytes(pid)
            connected = self._has_established_connection(pid)
            previous = self._orphan_observations.get(key)
            if connected or io_bytes is None:
                reason = "active_connection" if connected else "io_unavailable"
                self._orphan_observations[key] = {
                    "io": io_bytes,
                    "idle_samples": 0,
                    "idle_since": now,
                    "reason": reason,
                }
                verifying += 1
                reasons[reason] = reasons.get(reason, 0) + 1
                continue
            unchanged = previous is not None and previous.get("io") == io_bytes
            idle_samples = int(previous.get("idle_samples") or 0) + 1 if unchanged else 1
            idle_since = float(previous.get("idle_since") or now) if unchanged else now
            open_cache = self._has_open_cache_file(pid)
            self._orphan_observations[key] = {
                "io": io_bytes,
                "idle_samples": idle_samples,
                "idle_since": idle_since,
                "reason": "open_cache_idle" if open_cache else "observing_idle",
            }
            if idle_samples < 3 or now - idle_since < 120:
                verifying += 1
                reason = "open_cache_idle" if open_cache else "observing_idle"
                reasons[reason] = reasons.get(reason, 0) + 1
                continue
            self._terminate_pid(pid)
            self._cleanup_registered_instance(pid, identity[1])
            self._orphan_observations.pop(key, None)
            reaped += 1
        for key in set(self._orphan_observations) - live:
            self._orphan_observations.pop(key, None)
        with self._lock:
            self._orphaned_instances = unresolved
            self._draining_instances = verifying
            self._reclaimed_instances += reaped
            self._last_reconcile_at = datetime.now(UTC).isoformat()
            self._orphan_reasons = reasons
        return {
            "matched": matched,
            "reaped": reaped,
            "verifying": verifying,
            "unresolved": unresolved,
        }

    def _binary(self) -> str:
        if self.tools is not None:
            return self.tools.rclone()
        candidate = shutil.which(self.settings.rclone_path)
        if not candidate and Path(self.settings.rclone_path).is_file():
            candidate = str(Path(self.settings.rclone_path).resolve())
        if not candidate:
            raise RuntimeError("缺少 rclone，无法打开加密媒体库")
        return candidate

    def _obscure(self, value: str) -> str:
        result = subprocess.run(
            [self._binary(), "obscure", value],
            check=True,
            capture_output=True,
            text=True,
            timeout=15,
        )
        return result.stdout.strip()

    @staticmethod
    def crypt_key_material(password: str, salt: str) -> bytes:
        """Derive content, name and tweak keys for rclone-crypt."""

        if not password:
            raise RuntimeError("加密媒体库缺少 rclone-crypt 密码")
        salt_bytes = salt.encode() if salt else bytes.fromhex("a80df43a8fbd0308a7cab83e581f86b1")
        material = bytearray(
            hashlib.scrypt(
                password.encode(),
                salt=salt_bytes,
                n=16384,
                r=8,
                p=1,
                dklen=80,
            )
        )
        try:
            return bytes(material)
        finally:
            material[:] = b"\0" * len(material)

    @staticmethod
    def crypt_data_key(password: str, salt: str) -> bytes:
        """The existing playback API only exposes the content key."""
        return RcloneManager.crypt_key_material(password, salt)[:32]

    def encode_crypt_path(self, source: dict, logical_path: str) -> str:
        """Ask the bundled rclone crypt backend for the physical object path."""

        logical_path = safe_relative_path(logical_path, allow_empty=False)
        config = source.get("config", {})
        secret = source.get("secrets", {})
        if config.get("driver") != "alist" or config.get("mode") != "encrypted":
            raise ValueError("数据源不是 AList 加密库")
        if not secret.get("crypt_password") or not secret.get("crypt_salt"):
            raise PermanentTransferError("加密媒体库缺少 rclone-crypt 密钥")
        self.settings.rclone_dir.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="direct-access-", dir=self.settings.rclone_dir))
        config_path = work / "rclone.conf"
        try:
            config_path.write_text(
                "[physical]\n"
                "type = local\n\n"
                "[crypt_path]\n"
                "type = crypt\n"
                f"remote = physical:{work / 'unused'}\n"
                f"password = {self._obscure(str(secret['crypt_password']))}\n"
                f"password2 = {self._obscure(str(secret['crypt_salt']))}\n"
                "filename_encryption = standard\n"
                "directory_name_encryption = true\n",
                encoding="utf-8",
            )
            os.chmod(config_path, 0o600)
            result = subprocess.run(
                [
                    self._binary(),
                    "--config",
                    str(config_path),
                    "backend",
                    "encode",
                    "crypt_path:",
                    logical_path,
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )
            output = result.stdout.strip()
            try:
                payload = json.loads(output)
            except json.JSONDecodeError:
                # Stock rclone emits one encoded path per line; retain support
                # for JSON output produced by older bundled wrappers.
                payload = None
            encoded = payload.get(logical_path) if isinstance(payload, dict) else None
            if not encoded and isinstance(payload, list) and payload:
                encoded = payload[0]
            if not encoded and payload is None and output and "\n" not in output:
                encoded = output
            if not isinstance(encoded, str) or not encoded:
                raise RuntimeError("rclone 没有返回密文路径")
            return safe_relative_path(encoded, allow_empty=False)
        except (subprocess.CalledProcessError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
            raise RuntimeError("rclone 无法解析加密文件的物理路径") from exc
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def about(self, source: dict) -> dict[str, int]:
        """Query a remote quota without mounting it or scanning media."""

        if source.get("kind") != "webdav":
            raise ValueError("远端容量仅适用于 WebDAV 来源")
        config = source.get("config", {})
        secret = source.get("secrets", {})
        driver = str(config.get("driver") or "webdav")
        if driver == "alist":
            url = alist_webdav_url(str(config.get("base_url") or ""))
            root = safe_relative_path(str(config.get("openlist_target_path") or config.get("root_path") or ""))
        else:
            url = str(config.get("base_url") or "")
            root = ""
        username = str(config.get("username") or "")
        password = str(secret.get("password") or "")
        self.settings.rclone_dir.mkdir(parents=True, exist_ok=True)
        work = Path(tempfile.mkdtemp(prefix="capacity-", dir=self.settings.rclone_dir))
        conf = work / "rclone.conf"
        try:
            conf.write_text(
                "[capacity]\n"
                "type = webdav\n"
                f"url = {url.rstrip('/')}/\n"
                "vendor = other\n"
                f"user = {username}\n"
                f"pass = {self._obscure(password)}\n",
                encoding="utf-8",
            )
            os.chmod(conf, 0o600)
            result = subprocess.run(
                [
                    self._binary(),
                    "--config",
                    str(conf),
                    "about",
                    f"capacity:{root}",
                    "--json",
                ],
                capture_output=True,
                text=True,
                timeout=45,
            )
            if result.returncode:
                raise RuntimeError("rclone 无法读取远端配额")
            payload = json.loads(result.stdout or "{}")
            total = int(payload.get("total") or 0)
            used = int(payload.get("used") or 0)
            free = int(payload.get("free") or max(0, total - used))
            if total <= 0 and free <= 0:
                raise NotImplementedError("远端未提供容量配额")
            return {"total_bytes": total, "used_bytes": used, "available_bytes": free}
        except (json.JSONDecodeError, ValueError) as exc:
            raise RuntimeError("rclone 返回了无效容量数据") from exc
        finally:
            shutil.rmtree(work, ignore_errors=True)

    def encrypt_to_local(self, source: dict, input_path: Path, logical_key: str, output_root: Path) -> Path:
        """Write one file through rclone-crypt to a local staging directory.

        The crypt parameters are exactly the ones used by the existing remote
        library, so files produced here remain readable by old recovery files
        and by the normal rclone-backed playback connector.  The temporary
        rclone configuration is kept outside the OpenList-visible staging
        directory and is removed immediately after the command exits.
        """

        if source.get("config", {}).get("mode") != "encrypted":
            raise ValueError("数据源不是加密媒体库")
        logical_key = safe_relative_path(logical_key, allow_empty=False)
        if crypt_safe_key(logical_key) != logical_key:
            raise PermanentTransferError("文件名称过长，无法在本地生成加密文件")
        output_root = output_root.resolve()
        output_root.mkdir(parents=True, exist_ok=True)
        if any(output_root.iterdir()):
            raise OSError("加密中转目录不是空目录")
        secret = source.get("secrets", {})
        if not secret.get("crypt_password") or not secret.get("crypt_salt"):
            raise PermanentTransferError("加密媒体库缺少 rclone-crypt 密钥")
        work_root = self.settings.rclone_dir / "local-encryption"
        work_root.mkdir(parents=True, exist_ok=True)
        instance = Path(tempfile.mkdtemp(prefix="crypt-", dir=work_root))
        config_path = instance / "rclone.conf"
        try:
            config_path.write_text(
                "[local_stage]\n"
                "type = local\n\n"
                "[crypt_stage]\n"
                f"remote = local_stage:{output_root}\n"
                "type = crypt\n"
                f"password = {self._obscure(secret['crypt_password'])}\n"
                f"password2 = {self._obscure(secret['crypt_salt'])}\n"
                "filename_encryption = standard\n"
                "directory_name_encryption = true\n",
                encoding="utf-8",
            )
            os.chmod(config_path, 0o600)
            result = subprocess.run(
                [
                    self._binary(),
                    "--config",
                    str(config_path),
                    "copyto",
                    str(input_path),
                    f"crypt_stage:{logical_key}",
                    "--transfers",
                    "1",
                    "--checkers",
                    "1",
                    "--log-level",
                    "ERROR",
                ],
                capture_output=True,
                text=True,
                timeout=24 * 60 * 60,
            )
            if result.returncode:
                detail = (result.stderr or "").lower()
                reasons = (
                    ("file name too long", "文件名加密后超过文件系统限制"),
                    ("permission denied", "中转目录没有写入权限"),
                    ("no space left", "中转目录剩余空间不足"),
                    ("failed to decrypt", "加密配置无效"),
                )
                for marker, reason in reasons:
                    if marker in detail:
                        raise PermanentTransferError(f"rclone 本地加密失败：{reason}（退出码 {result.returncode}）")
                # Do not expose raw rclone output: it may include remote paths or credentials.
                raise RuntimeError(f"rclone 本地加密失败（退出码 {result.returncode}），请检查中转目录与加密配置")
            files = [path for path in output_root.rglob("*") if path.is_file() and not path.is_symlink()]
            if len(files) != 1:
                raise RuntimeError("rclone 本地加密没有生成唯一文件")
            return files[0]
        finally:
            shutil.rmtree(instance, ignore_errors=True)

    @staticmethod
    def _free_port() -> int:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as probe:
            probe.bind(("127.0.0.1", 0))
            return int(probe.getsockname()[1])

    def ensure(self, source: dict) -> RcloneEndpoint:
        source_id = source["id"]
        with self._lock:
            existing = self._endpoints.get(source_id)
            if existing and existing.process.poll() is None:
                return existing
            if existing:
                self._endpoints.pop(source_id, None)

            config = source["config"]
            secret = source["secrets"]
            if config.get("driver") != "alist" or config.get("mode") != "encrypted":
                raise ValueError("数据源不是 AList 加密库")
            self.settings.rclone_dir.mkdir(parents=True, exist_ok=True)
            instance_id = uuid.uuid4().hex
            instance_dir = self.settings.rclone_dir / "instances" / source_id / instance_id
            instance_dir.mkdir(parents=True, exist_ok=False)
            os.chmod(instance_dir, 0o700)
            process = None
            try:
                remote_name = "alist_" + source_id.replace("-", "")[:16]
                crypt_name = "crypt_" + source_id.replace("-", "")[:16]
                config_path = instance_dir / "rclone.conf"
                content = (
                    f"[{remote_name}]\n"
                    "type = webdav\n"
                    f"url = {alist_webdav_url(config['base_url'])}\n"
                    "vendor = other\n"
                    f"user = {config.get('username', '')}\n"
                    f"pass = {self._obscure(secret.get('password', ''))}\n\n"
                    f"[{crypt_name}]\n"
                    "type = crypt\n"
                    f"remote = {remote_name}:"
                    f"{safe_relative_path(config.get('openlist_target_path') or config.get('root_path', ''))}\n"
                    f"password = {self._obscure(secret['crypt_password'])}\n"
                    f"password2 = {self._obscure(secret['crypt_salt'])}\n"
                    "filename_encryption = standard\n"
                    "directory_name_encryption = true\n"
                )
                temporary_config = config_path.with_suffix(".tmp")
                temporary_config.write_text(content, encoding="utf-8")
                os.chmod(temporary_config, 0o600)
                temporary_config.replace(config_path)
                os.chmod(config_path, 0o600)
                port = self._free_port()
                username = "imagefind"
                password = secrets.token_urlsafe(32)
                process = subprocess.Popen(
                    [
                        self._binary(),
                        "--config",
                        str(config_path),
                        "serve",
                        "webdav",
                        f"{crypt_name}:",
                        "--read-only",
                        "--addr",
                        f"127.0.0.1:{port}",
                        "--user",
                        username,
                        "--pass",
                        password,
                        "--vfs-cache-mode",
                        "off",
                        "--cache-dir",
                        str(instance_dir / "cache"),
                        "--buffer-size",
                        "4M",
                        "--dir-cache-time",
                        "5m",
                        "--poll-interval",
                        "0",
                        "--log-level",
                        "ERROR",
                    ],
                    stdin=subprocess.DEVNULL,
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
                identity = self._process_identity(process.pid)
                registry_path = instance_dir / "instance.json"
                registry_path.write_text(
                    json.dumps(
                        {
                            "instance_id": instance_id,
                            "source_id": source_id,
                            "pid": process.pid,
                            "start_ticks": identity[1] if identity else None,
                            "created_at": time.time(),
                        },
                        separators=(",", ":"),
                    ),
                    encoding="utf-8",
                )
                os.chmod(registry_path, 0o600)
                endpoint = RcloneEndpoint(
                    f"http://127.0.0.1:{port}/",
                    username,
                    password,
                    process,
                    config_path,
                    instance_dir,
                    registry_path,
                    source_id,
                )
                deadline = time.monotonic() + 12
                while time.monotonic() < deadline:
                    if process.poll() is not None:
                        raise RuntimeError("rclone 加密服务启动失败")
                    try:
                        with socket.create_connection(("127.0.0.1", port), timeout=0.25):
                            self._endpoints[source_id] = endpoint
                            return endpoint
                    except OSError:
                        time.sleep(0.1)
                raise RuntimeError("rclone 加密服务启动超时")
            except Exception:
                if process is not None:
                    self._terminate(process)
                shutil.rmtree(instance_dir, ignore_errors=True)
                raise

    def acquire(self, source: dict) -> RcloneLease:
        """Acquire a reference-counted endpoint for a scan, stream or download."""

        with self._lock:
            endpoint = self.ensure(source)
            endpoint.active_refs += 1
            endpoint.last_access_at = time.time()
            self._status_cache_at = 0.0
            return RcloneLease(endpoint, self)

    def release(self, endpoint: RcloneEndpoint) -> None:
        dispose = False
        with self._lock:
            endpoint.active_refs = max(0, endpoint.active_refs - 1)
            endpoint.last_access_at = time.time()
            if endpoint.retired and endpoint.active_refs == 0:
                if endpoint in self._retired_endpoints:
                    self._retired_endpoints.remove(endpoint)
                dispose = True
            self._status_cache_at = 0.0
        if dispose:
            self._dispose_endpoint(endpoint)

    @staticmethod
    def _terminate(process: subprocess.Popen) -> None:
        """Stop and reap a child so exited rclone processes never become zombies."""
        if process.poll() is not None:
            return
        process.terminate()
        try:
            process.wait(timeout=5)
        except subprocess.TimeoutExpired:
            process.kill()
            process.wait(timeout=5)

    def _dispose_endpoint(self, endpoint: RcloneEndpoint) -> None:
        self._terminate(endpoint.process)
        shutil.rmtree(endpoint.instance_dir, ignore_errors=True)

    def stop(self, source_id: str, *, force: bool = False) -> None:
        with self._lock:
            endpoint = self._endpoints.pop(source_id, None)
        if not endpoint:
            return
        endpoint.retired = True
        if endpoint.active_refs and not force:
            with self._lock:
                self._retired_endpoints.append(endpoint)
                self._status_cache_at = 0.0
            return
        self._dispose_endpoint(endpoint)
        with self._lock:
            self._status_cache_at = 0.0

    def stop_all(self) -> None:
        with self._lock:
            ids = list(self._endpoints)
            retired = list(self._retired_endpoints)
            self._retired_endpoints.clear()
        for source_id in ids:
            self.stop(source_id, force=True)
        for endpoint in retired:
            self._dispose_endpoint(endpoint)

    @staticmethod
    def _directory_size(root: Path) -> int:
        total = 0
        if not root.is_dir():
            return 0
        for directory, directories, files in os.walk(root, followlinks=False):
            directories[:] = [name for name in directories if not (Path(directory) / name).is_symlink()]
            for name in files:
                path = Path(directory) / name
                try:
                    if not path.is_symlink():
                        total += path.stat().st_size
                except OSError:
                    pass
        return total

    def _storage_snapshot(self) -> dict:
        instances_root = self.settings.rclone_dir / "instances"
        with self._lock:
            live = {
                endpoint.instance_dir.resolve(): endpoint
                for endpoint in [*self._endpoints.values(), *self._retired_endpoints]
                if endpoint.process.poll() is None
            }
        rows = []
        vfs_total = active = reclaimable = 0
        for instance_dir in instances_root.glob("*/*") if instances_root.is_dir() else ():
            if instance_dir.is_symlink() or not instance_dir.is_dir():
                continue
            resolved = instance_dir.resolve()
            cache_bytes = self._directory_size(instance_dir / "cache")
            runtime_bytes = max(0, self._directory_size(instance_dir) - cache_bytes)
            endpoint = live.get(resolved)
            source_id = instance_dir.parent.name
            state = "stale"
            refs = 0
            last_access_at = None
            if endpoint is not None:
                refs = endpoint.active_refs
                last_access_at = datetime.fromtimestamp(endpoint.last_access_at, UTC).isoformat()
                state = "active" if refs else "idle"
                if refs:
                    active += cache_bytes
                else:
                    reclaimable += cache_bytes
            else:
                registry = instance_dir / "instance.json"
                try:
                    value = json.loads(registry.read_text(encoding="utf-8"))
                    pid = int(value.get("pid") or 0)
                    ticks = int(value.get("start_ticks") or -1)
                    identity = self._process_identity(pid)
                    if identity and identity[1] == ticks and self._managed_command(pid):
                        state = "orphan"
                        active += cache_bytes
                    else:
                        reclaimable += cache_bytes
                except (OSError, TypeError, ValueError, json.JSONDecodeError):
                    reclaimable += cache_bytes
            vfs_total += cache_bytes
            rows.append(
                {
                    "source_id": source_id,
                    "instance_id": instance_dir.name,
                    "state": state,
                    "active_refs": refs,
                    "cache_bytes": cache_bytes,
                    "runtime_bytes": runtime_bytes,
                    "last_access_at": last_access_at,
                }
            )
        # Releases before per-instance cache directories used one shared
        # ``rclone/cache`` root. Keep it visible in accounting so those files
        # are not misreported as runtime binaries, and make them eligible for
        # the same guarded cleanup action once no managed process references
        # the directory.
        legacy_cache = self.settings.rclone_cache_dir
        legacy_bytes = self._directory_size(legacy_cache)
        if legacy_bytes:
            legacy_active = self._cache_dir_in_use(legacy_cache)
            if legacy_active:
                active += legacy_bytes
            else:
                reclaimable += legacy_bytes
            vfs_total += legacy_bytes
            rows.append(
                {
                    "source_id": "legacy",
                    "instance_id": "legacy-cache",
                    "state": "active" if legacy_active else "stale",
                    "active_refs": 0,
                    "cache_bytes": legacy_bytes,
                    "runtime_bytes": 0,
                    "last_access_at": None,
                }
            )
        encryption_bytes = self._directory_size(self.settings.rclone_dir / "local-encryption")
        total = self._directory_size(self.settings.rclone_dir)
        if not self.settings.rclone_cache_dir.resolve().is_relative_to(self.settings.rclone_dir.resolve()):
            total += self._directory_size(self.settings.rclone_cache_dir)
        return {
            "cache_bytes": total,
            "vfs_cache_bytes": vfs_total,
            "active_cache_bytes": active,
            "reclaimable_cache_bytes": reclaimable,
            "runtime_bytes": max(0, total - vfs_total - encryption_bytes),
            "encryption_staging_bytes": encryption_bytes,
            "instances": rows,
        }

    def cleanup_vfs_cache(self) -> dict[str, int]:
        """Remove only verified idle/stale VFS cache owned by ImageFind."""

        snapshot = self._storage_snapshot()
        freed = removed = skipped = 0
        idle_sources = {
            row["source_id"] for row in snapshot["instances"] if row["state"] == "idle" and row["cache_bytes"]
        }
        for source_id in idle_sources:
            row = next(
                (item for item in snapshot["instances"] if item["source_id"] == source_id and item["state"] == "idle"),
                None,
            )
            self.stop(str(source_id))
            if row is not None:
                freed += int(row["cache_bytes"] or 0)
                removed += int(bool(row["cache_bytes"]))

        instances_root = self.settings.rclone_dir / "instances"
        for instance_dir in instances_root.glob("*/*") if instances_root.is_dir() else ():
            if instance_dir.is_symlink() or not instance_dir.is_dir():
                continue
            cache_dir = instance_dir / "cache"
            size = self._directory_size(cache_dir)
            if not size:
                continue
            with self._lock:
                endpoint = next(
                    (
                        item
                        for item in [*self._endpoints.values(), *self._retired_endpoints]
                        if item.instance_dir == instance_dir and item.process.poll() is None
                    ),
                    None,
                )
            if endpoint is not None:
                skipped += 1
                continue
            registry = instance_dir / "instance.json"
            live_process = False
            try:
                value = json.loads(registry.read_text(encoding="utf-8"))
                pid = int(value.get("pid") or 0)
                ticks = int(value.get("start_ticks") or -1)
                identity = self._process_identity(pid)
                live_process = bool(identity and identity[1] == ticks and self._managed_command(pid))
            except (OSError, TypeError, ValueError, json.JSONDecodeError):
                pass
            if live_process:
                skipped += 1
                continue
            shutil.rmtree(cache_dir, ignore_errors=True)
            if not cache_dir.exists():
                freed += size
                removed += 1
        legacy_cache = self.settings.rclone_cache_dir
        legacy_size = self._directory_size(legacy_cache)
        if legacy_size:
            if self._cache_dir_in_use(legacy_cache):
                skipped += 1
            else:
                shutil.rmtree(legacy_cache, ignore_errors=True)
                if not legacy_cache.exists():
                    freed += legacy_size
                    removed += 1
        with self._lock:
            self._status_cache_at = 0.0
            self._status_cache = {}
        return {"freed_bytes": freed, "removed": removed, "skipped_active": skipped}

    def status(self) -> dict:
        with self._lock:
            managed = sum(1 for endpoint in self._endpoints.values() if endpoint.process.poll() is None)
            now = time.monotonic()
            if now - self._status_cache_at >= 30 or not self._status_cache:
                self._status_cache = self._storage_snapshot()
                self._status_cache_at = now
            storage = dict(self._status_cache)
            return {
                "managed": managed,
                "orphaned": self._orphaned_instances,
                "draining": self._draining_instances,
                "verifying": self._draining_instances,
                "unresolved": self._orphaned_instances,
                "reclaimed": self._reclaimed_instances,
                "last_checked_at": self._last_reconcile_at,
                "next_check_seconds": 60,
                "reasons": dict(self._orphan_reasons),
                **storage,
            }
