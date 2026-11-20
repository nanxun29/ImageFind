from __future__ import annotations

import hashlib
import json
import os
import shutil
import threading
import time
from dataclasses import dataclass
from pathlib import Path

import httpx

from .jobs import JobCancelled
from .tls import tls_verify


class RemoteMediaSpaceUnavailable(RuntimeError):
    pass


@dataclass(slots=True)
class RemoteMediaLease:
    path: Path
    cache_key: str
    _cache: RemoteMediaCache
    _closed: bool = False

    def close(self) -> None:
        if self._closed:
            return
        self._closed = True
        self._cache.release(self.cache_key)

    def __enter__(self) -> Path:
        return self.path

    def __exit__(self, *_args) -> None:
        self.close()


class RemoteMediaCache:
    """Materialize remote media once for background analysis.

    Interactive playback deliberately bypasses this cache.  A complete file is
    shared by every analysis job for the same video, while partial downloads
    remain resumable after an application restart.
    """

    _CHUNK_BYTES = 1024 * 1024
    _RETRY_DELAYS = (0.5, 1.0, 2.0)

    def __init__(self, settings, sources, governor=None):
        self.settings = settings
        self.sources = sources
        self.governor = governor
        self.root = settings.remote_media_cache_dir
        self.root.mkdir(parents=True, exist_ok=True)
        os.chmod(self.root, 0o700)
        self._guard = threading.RLock()
        self._locks: dict[str, threading.Lock] = {}
        self._pins: dict[str, int] = {}
        self._usage_at = 0.0
        self._usage: dict | None = None
        self._remove_stale_partials()

    @property
    def limit_bytes(self) -> int:
        return max(0, int(float(self.settings.remote_cache_gb) * 1024**3))

    def _key(self, video: dict) -> str:
        identity = "\0".join(
            str(video.get(name) or "") for name in ("source_id", "source_key", "fingerprint", "size_bytes")
        )
        return hashlib.sha256(identity.encode("utf-8")).hexdigest()

    @staticmethod
    def _suffix(video: dict) -> str:
        suffix = Path(str(video.get("source_key") or "")).suffix.lower()
        return suffix if 1 < len(suffix) <= 12 and suffix[1:].isalnum() else ".media"

    def _paths(self, video: dict) -> tuple[str, Path, Path, Path]:
        key = self._key(video)
        data = self.root / f"{key}{self._suffix(video)}"
        return key, data, self.root / f"{key}.part", self.root / f"{key}.json"

    def _lock_for(self, key: str) -> threading.Lock:
        with self._guard:
            return self._locks.setdefault(key, threading.Lock())

    def _invalidate_usage(self) -> None:
        with self._guard:
            self._usage_at = 0.0
            self._usage = None

    def _pin(self, key: str) -> None:
        with self._guard:
            self._pins[key] = self._pins.get(key, 0) + 1

    def _unpin(self, key: str) -> None:
        with self._guard:
            count = self._pins.get(key, 0)
            if count <= 1:
                self._pins.pop(key, None)
            else:
                self._pins[key] = count - 1

    @staticmethod
    def _atomic_json(path: Path, value: dict) -> None:
        temporary = path.with_suffix(path.suffix + ".tmp")
        temporary.write_text(json.dumps(value, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
        os.chmod(temporary, 0o600)
        temporary.replace(path)

    def _valid(self, data: Path, metadata: Path, video: dict) -> bool:
        try:
            record = json.loads(metadata.read_text(encoding="utf-8"))
            expected = int(video.get("size_bytes") or 0)
            return (
                data.is_file()
                and (not expected or data.stat().st_size == expected)
                and record.get("source_id") == video.get("source_id")
                and record.get("source_key") == video.get("source_key")
                and record.get("fingerprint") == video.get("fingerprint")
            )
        except (OSError, ValueError, TypeError, json.JSONDecodeError):
            return False

    def _check_space(self, remaining: int, *, scratch: int = 0) -> None:
        remaining += scratch
        self.cleanup(force=False, required_bytes=max(0, remaining))
        available = shutil.disk_usage(self.root).free
        reserve = int(float(self.settings.resource_disk_reserve_gb) * 1024**3)
        missing = reserve + max(0, remaining) - available
        if missing > 0:
            raise RemoteMediaSpaceUnavailable(f"等待磁盘空间：还需要 {(missing + 1048575) // 1048576} MiB")


    def _download(
        self,
        video: dict,
        part: Path,
        *,
        progress=None,
        cancelled=None,
    ) -> None:
        expected = int(video.get("size_bytes") or 0)
        current = part.stat().st_size if part.is_file() else 0
        if expected and current > expected:
            part.unlink(missing_ok=True)
            current = 0
        self._check_space(max(0, expected - current), scratch=256 * 1024**2)
        opener = getattr(self.sources, "open_remote_access", None)
        access = opener(video["source_id"], video["source_key"]) if opener is not None else None
        if access is None:
            url, username, password, verify_tls = self.sources.remote_access(video["source_id"], video["source_key"])
        else:
            url, username, password, verify_tls = access.as_tuple()
        timeout = httpx.Timeout(
            connect=max(10.0, float(self.settings.remote_timeout_seconds)),
            read=max(300.0, float(self.settings.remote_timeout_seconds)),
            write=max(300.0, float(self.settings.remote_timeout_seconds)),
            pool=30.0,
        )
        last_error: Exception | None = None
        try:
            verify = tls_verify(verify_tls)
            for attempt in range(len(self._RETRY_DELAYS) + 1):
                if cancelled and cancelled():
                    raise JobCancelled("任务已取消")
                current = part.stat().st_size if part.is_file() else 0
                headers = {"Range": f"bytes={current}-"} if current else {}
                try:
                    with httpx.Client(
                        auth=httpx.BasicAuth(username, password),
                        verify=verify,
                        timeout=timeout,
                        follow_redirects=True,
                        trust_env=False,
                    ) as client:
                        with client.stream("GET", url, headers=headers) as response:
                            if response.status_code == 416 and expected and current == expected:
                                return
                            response.raise_for_status()
                            append = bool(current and response.status_code == 206)
                            if append:
                                content_range = str(response.headers.get("content-range") or "")
                                if not content_range.startswith(f"bytes {current}-"):
                                    raise RuntimeError("远程服务器返回了无效的断点续传区间")
                            if current and not append:
                                current = 0
                            mode = "ab" if append else "wb"
                            with part.open(mode) as output:
                                os.chmod(part, 0o600)
                                received = current
                                for chunk in response.iter_bytes(self._CHUNK_BYTES):
                                    if cancelled and cancelled():
                                        raise JobCancelled("任务已取消")
                                    if self.governor is not None:
                                        self.governor.throttle_io(len(chunk), lane="ai")
                                    output.write(chunk)
                                    received += len(chunk)
                                    if progress:
                                        progress(received, expected or received)
                    size = part.stat().st_size
                    if expected and size != expected:
                        raise RuntimeError(f"远程媒体下载不完整：{size}/{expected} 字节")
                    return
                except JobCancelled:
                    raise
                except OSError as exc:
                    raise RuntimeError("远程媒体缓存文件写入失败，请检查缓存目录与磁盘空间") from exc
                except Exception as exc:
                    last_error = exc
                    if attempt >= len(self._RETRY_DELAYS):
                        break
                    time.sleep(self._RETRY_DELAYS[attempt])
            raise RuntimeError("远程媒体下载失败，请检查来源连接后重试") from last_error
        finally:
            if access is not None:
                access.close()

    def acquire(self, video: dict, *, progress=None, cancelled=None) -> RemoteMediaLease:
        key, data, part, metadata = self._paths(video)
        with self._lock_for(key):
            # Pin before opening or creating the .part file. The settings-page
            # cleanup endpoint runs on a different thread and must never unlink
            # a download that is currently being written.
            self._pin(key)
            try:
                if not self._valid(data, metadata, video):
                    data.unlink(missing_ok=True)
                    metadata.unlink(missing_ok=True)
                    self._download(video, part, progress=progress, cancelled=cancelled)
                    part.replace(data)
                    os.chmod(data, 0o600)
                    self._atomic_json(
                        metadata,
                        {
                            "cache_key": key,
                            "video_id": video.get("id"),
                            "source_id": video.get("source_id"),
                            "source_key": video.get("source_key"),
                            "fingerprint": video.get("fingerprint"),
                            "size_bytes": data.stat().st_size,
                            "filename": data.name,
                            "created_at": time.time(),
                        },
                    )
                self._check_space(0, scratch=256 * 1024**2)
                now = time.time()
                os.utime(data, (now, now))
                self._invalidate_usage()
                return RemoteMediaLease(data, key, self)
            except Exception:
                self._unpin(key)
                self._invalidate_usage()
                raise

    def release(self, key: str) -> None:
        self._unpin(key)
        self.cleanup(force=False)

    def _records(self) -> list[tuple[str, Path, Path, int, float, dict]]:
        records = []
        for metadata in self.root.glob("*.json"):
            try:
                value = json.loads(metadata.read_text(encoding="utf-8"))
                key = str(value["cache_key"])
                data = self.root / str(value["filename"])
                stat = data.stat()
                if data.is_symlink() or not data.is_file():
                    raise OSError
                records.append((key, data, metadata, stat.st_size, stat.st_mtime, value))
            except (OSError, KeyError, TypeError, ValueError, json.JSONDecodeError):
                metadata.unlink(missing_ok=True)
        return records

    def cleanup(self, *, force: bool = False, required_bytes: int = 0) -> dict[str, int]:
        now = time.time()
        idle_seconds = int(self.settings.remote_cache_idle_seconds)
        records = self._records()
        total = sum(item[3] for item in records)
        target = max(0, self.limit_bytes - max(0, required_bytes))
        freed = 0
        removed = 0
        skipped = 0
        for key, data, metadata, size, accessed, _value in sorted(records, key=lambda item: item[4]):
            with self._guard:
                pinned = self._pins.get(key, 0) > 0
            if pinned:
                skipped += 1
                continue
            expired = now - accessed >= idle_seconds
            if not force and not expired and total - freed <= target:
                continue
            data.unlink(missing_ok=True)
            metadata.unlink(missing_ok=True)
            freed += size
            removed += 1
        if force:
            for part in self.root.glob("*.part"):
                key = part.stem
                with self._guard:
                    pinned = self._pins.get(key, 0) > 0
                if pinned:
                    skipped += 1
                    continue
                try:
                    size = part.stat().st_size
                except OSError:
                    size = 0
                part.unlink(missing_ok=True)
                freed += size
                removed += 1
        self._invalidate_usage()
        return {"freed_bytes": freed, "removed": removed, "skipped_active": skipped}

    def invalidate_video(self, video_id: str) -> None:
        for key, data, metadata, _size, _accessed, value in self._records():
            if value.get("video_id") != video_id:
                continue
            with self._guard:
                if self._pins.get(key, 0):
                    continue
            data.unlink(missing_ok=True)
            metadata.unlink(missing_ok=True)
        self._invalidate_usage()

    def _remove_stale_partials(self) -> None:
        cutoff = time.time() - int(self.settings.remote_cache_partial_hours) * 3600
        for path in self.root.iterdir():
            if path.is_symlink():
                path.unlink(missing_ok=True)
                continue
            if path.name.endswith(".tmp"):
                path.unlink(missing_ok=True)
            elif path.name.endswith(".part"):
                try:
                    if path.stat().st_mtime < cutoff:
                        path.unlink(missing_ok=True)
                except OSError:
                    continue

    def status(self) -> dict:
        now = time.monotonic()
        with self._guard:
            if self._usage is not None and now - self._usage_at < 5:
                return dict(self._usage)
        used = active = entries = 0
        for key, _data, _metadata, size, _accessed, _value in self._records():
            used += size
            entries += 1
            with self._guard:
                if self._pins.get(key, 0):
                    active += size
        partial = 0
        for path in self.root.glob("*.part"):
            try:
                partial += path.stat().st_size
            except OSError:
                pass
        value = {
            "limit_bytes": self.limit_bytes,
            "used_bytes": used + partial,
            "active_bytes": active + partial,
            "evictable_bytes": max(0, used - active),
            "entries": entries,
            "downloading": int(bool(partial)),
        }
        with self._guard:
            self._usage = value
            self._usage_at = now
        return dict(value)
