from __future__ import annotations

import json
import os
import posixpath
import shutil
import threading
import time
import uuid
from collections.abc import Callable, Iterator
from datetime import UTC, datetime, timedelta
from pathlib import Path, PurePosixPath
from urllib.parse import unquote, urlparse

import httpx

from .config import Settings
from .database import Database, utcnow
from .remote import AlistClient, crypt_safe_key, openlist_endpoint_from_webdav_url, safe_relative_path
from .sources import SourceService, WebDavConnector

ProgressCallback = Callable[[int, int], None]
CancelCallback = Callable[[], bool]
CommitCallback = Callable[[str], None]


class TransferCancelled(RuntimeError):
    pass


def _target_key(directory: str, filename: str) -> str:
    directory = safe_relative_path(directory)
    filename = safe_relative_path(filename, allow_empty=False)
    if "/" in filename:
        raise ValueError("文件名不能包含目录")
    return posixpath.join(directory, filename) if directory else filename


class StorageService:
    _REMOTE_MOVE_ATTEMPTS = 4
    _REMOTE_MOVE_RETRY_DELAYS = (0.25, 0.5, 1.0)
    _REMOTE_MOVE_TIMEOUT_SECONDS = 10 * 60
    _REMOTE_PUT_TIMEOUT = httpx.Timeout(connect=30, read=30 * 60, write=10 * 60, pool=30)
    _REMOTE_CANCEL_POLL_SECONDS = 0.25
    _REMOTE_CANCEL_JOIN_SECONDS = 2

    def __init__(self, db: Database, settings: Settings, sources: SourceService, governor=None):
        self.db = db
        self.settings = settings
        self.sources = sources
        self.governor = governor
        self._write_locks_guard = threading.Lock()
        self._write_locks: dict[str, threading.RLock] = {}
        self._openlist_probe_lock = threading.Lock()
        self._openlist_compatible: set[tuple[str, str, str]] = set()
        self.openlist_native = None

    def _write_lock(self, source_id: str) -> threading.RLock:
        with self._write_locks_guard:
            return self._write_locks.setdefault(source_id, threading.RLock())

    def _openlist_upload_client(self, source_id: str, source: dict) -> AlistClient | None:
        """Return a verified hash-aware OpenList client when available.

        Users may configure OpenList through the generic WebDAV form. Detect
        only explicit same-origin ``/dav/...`` URLs and require a successful
        authenticated API probe before choosing the OpenList upload path. A
        failed probe falls back to standards-based WebDAV without consuming
        any bytes from the staged file.
        """

        config = source["config"]
        if config.get("driver") == "alist":
            if config.get("mode") != "direct":
                return None
            base_url = config["base_url"]
            root_path = config.get("root_path", "")
            verified = True
        else:
            inferred = openlist_endpoint_from_webdav_url(config.get("base_url", ""))
            if not inferred:
                return None
            base_url, root_path = inferred
            cache_key = (source_id, base_url, root_path)
            with self._openlist_probe_lock:
                verified = cache_key in self._openlist_compatible

        client = AlistClient(
            base_url,
            config.get("username", ""),
            source["secrets"].get("password", ""),
            root_path=root_path,
            verify_tls=config.get("verify_tls", True),
            timeout=self.settings.remote_timeout_seconds,
        )
        if verified:
            return client
        try:
            client.probe()
        except Exception:
            client.close()
            return None
        with self._openlist_probe_lock:
            self._openlist_compatible.add(cache_key)
        return client

    @staticmethod
    def _local_path(source: dict, key: str = "", *, must_exist: bool = False) -> Path:
        root = Path(source["config"]["path"]).resolve(strict=True)
        relative = safe_relative_path(key)
        path = root / relative
        resolved = path.resolve(strict=must_exist)
        resolved.relative_to(root)
        return resolved

    @staticmethod
    def _writable(source: dict) -> bool:
        if source["kind"] == "local":
            return bool(source["config"].get("writable", False))
        if source["config"].get("storage_backend") == "openlist_native":
            return True
        if source["config"].get("driver") == "alist":
            return True
        return bool(source["config"].get("writable", False))

    def require_writable(self, source_id: str) -> dict:
        source = self.sources.get(source_id)
        if not self._writable(source):
            raise PermissionError("该数据源是只读的，请先在数据源设置中启用写入")
        return source

    def matching_content_key(
        self,
        source_id: str,
        directory: str,
        filename: str,
        *,
        size_bytes: int,
        content_sha256: str,
    ) -> str | None:
        """Find identical verified content anywhere in this source."""
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT source_key,fingerprint,content_fingerprint,storage_backend,physical_path,"
                "physical_size_bytes,size_bytes,content_sha256,etag,modified_at,location FROM videos "
                "WHERE source_id=? AND available=1 AND size_bytes=? AND content_sha256=? "
                "ORDER BY source_key",
                (source_id, size_bytes, content_sha256),
            ).fetchall()
        source = self.sources.get(source_id)
        connector = None
        try:
            for row in rows:
                if row["storage_backend"] == "openlist_native" and self.openlist_native:
                    try:
                        item = self.openlist_native.verified_content_item(source_id, dict(row))
                    except (KeyError, OSError, RuntimeError):
                        continue
                    if item:
                        return row["source_key"]
                    continue
                if not row["content_fingerprint"] or row["fingerprint"] != row["content_fingerprint"]:
                    continue
                key = row["source_key"]
                try:
                    if connector is None:
                        connector = self.sources.connector(source_id)
                    item = connector.item(key)
                except (KeyError, OSError, RuntimeError):
                    continue
                if item.size_bytes == size_bytes and item.fingerprint == row["content_fingerprint"]:
                    return key
        finally:
            if connector is not None and source["kind"] != "local":
                connector.close()
        return None

    def set_writable(self, source_id: str, writable: bool) -> dict:
        source = self.sources.get(source_id)
        if writable and source["kind"] == "local":
            root = self._local_path(source)
            probe = root / f".imagefind-write-test-{uuid.uuid4().hex}"
            try:
                probe.write_bytes(b"")
            finally:
                probe.unlink(missing_ok=True)
        config = source["config"]
        config["writable"] = bool(writable)
        with self.db.transaction() as conn:
            conn.execute(
                "UPDATE sources SET config_json=?,updated_at=? WHERE id=?",
                (json.dumps(config), utcnow(), source_id),
            )
        return {"writable": bool(writable)}

    @staticmethod
    def _remote_relative(connector: WebDavConnector, url: str) -> str:
        base = unquote(urlparse(connector.base_url).path).rstrip("/") + "/"
        path = unquote(urlparse(url).path)
        return path[len(base) :].strip("/") if path.startswith(base) else ""

    def list_dir(self, source_id: str, path: str = "") -> list[dict]:
        source = self.sources.get(source_id)
        relative = safe_relative_path(path)
        if relative == ".imagefind-trash" or relative.startswith(".imagefind-trash/"):
            raise PermissionError("回收站目录不能直接浏览")
        if source["kind"] == "local":
            directory = self._local_path(source, relative, must_exist=True)
            if not directory.is_dir():
                raise NotADirectoryError(relative)
            items = []
            for child in sorted(directory.iterdir(), key=lambda value: (not value.is_dir(), value.name.lower())):
                if child.name == ".imagefind-trash" or child.is_symlink():
                    continue
                stat = child.stat()
                items.append(
                    {
                        "key": child.relative_to(Path(source["config"]["path"]).resolve()).as_posix(),
                        "name": child.name,
                        "is_dir": child.is_dir(),
                        "size_bytes": 0 if child.is_dir() else stat.st_size,
                        "modified_at": datetime.fromtimestamp(stat.st_mtime, UTC).isoformat(),
                    }
                )
            return items
        connector = self.sources.connector(source_id)
        try:
            url = connector.base_url if not relative else connector.url_for(relative).rstrip("/") + "/"
            rows = connector._list(url)
            items = []
            for item_url, is_dir, size, modified, _ in rows:
                key = self._remote_relative(connector, item_url)
                if not key or key == relative or key == ".imagefind-trash" or key.startswith(".imagefind-trash/"):
                    continue
                items.append(
                    {
                        "key": key,
                        "name": posixpath.basename(key.rstrip("/")),
                        "is_dir": is_dir,
                        "size_bytes": 0 if is_dir else size,
                        "modified_at": modified,
                    }
                )
            return sorted(items, key=lambda value: (not value["is_dir"], value["name"].lower()))
        finally:
            connector.close()

    @staticmethod
    def _renamed_key(key: str, number: int) -> str:
        path = PurePosixPath(key)
        suffixes = "".join(path.suffixes)
        stem = path.name[: -len(suffixes)] if suffixes else path.name
        return str(path.with_name(f"{stem} ({number}){suffixes}"))

    def _local_conflict_key(self, source: dict, key: str, conflict: str) -> str | None:
        target = self._local_path(source, key)
        if not target.exists():
            return key
        if conflict == "replace":
            return key
        if conflict == "skip":
            return None
        for number in range(2, 10_000):
            candidate = self._renamed_key(key, number)
            if not self._local_path(source, candidate).exists():
                return candidate
        raise RuntimeError("无法生成不冲突的文件名")

    @staticmethod
    def _remote_exists(connector: WebDavConnector, key: str) -> bool:
        response = connector.client.request(
            "PROPFIND",
            connector.url_for(key),
            headers={"Depth": "0", "Content-Type": "application/xml; charset=utf-8"},
            content="<?xml version='1.0'?><d:propfind xmlns:d='DAV:'><d:prop><d:resourcetype/></d:prop></d:propfind>",
        )
        if response.status_code == 207:
            return True
        if response.status_code in {404, 410}:
            return False
        raise RuntimeError(f"核验远程文件状态失败：HTTP {response.status_code}")

    def _remote_move(
        self,
        connector: WebDavConnector,
        source_key: str,
        destination_key: str,
        *,
        overwrite: bool,
        failure_label: str,
    ) -> None:
        """Move a WebDAV object and reconcile false failure responses.

        Some WebDAV implementations finish a MOVE and then return HTTP 500 or
        lose the response while committing metadata. Retrying based only on
        that response turns a successful operation into a failure and can
        strand an object in a temporary or trash path. The source/destination
        probe makes the operation idempotent across those ambiguous outcomes.
        """

        last_failure = "MOVE 未执行"
        for attempt in range(self._REMOTE_MOVE_ATTEMPTS):
            try:
                response = connector.client.request(
                    "MOVE",
                    connector.url_for(source_key),
                    headers={
                        "Destination": connector.url_for(destination_key),
                        "Overwrite": "T" if overwrite else "F",
                    },
                    # A server-side MOVE may take longer than the ordinary
                    # metadata timeout for large remote objects, but it must
                    # not pin the only transfer lane forever.
                    timeout=self._REMOTE_MOVE_TIMEOUT_SECONDS,
                )
                if response.status_code in {201, 204}:
                    return
                last_failure = f"MOVE HTTP {response.status_code}"
            except Exception as exc:
                # Do not include the exception text: an HTTP client's error
                # may contain a credential-bearing URL supplied by a user.
                last_failure = f"MOVE 网络异常（{type(exc).__name__}）"

            try:
                source_exists = self._remote_exists(connector, source_key)
                destination_exists = self._remote_exists(connector, destination_key)
            except Exception as exc:
                verification = f"状态核验失败（{type(exc).__name__}）"
            else:
                if not source_exists and destination_exists:
                    return
                if source_exists and not destination_exists:
                    verification = "源文件仍存在，目标文件不存在"
                elif source_exists:
                    verification = "源文件和目标文件均存在"
                else:
                    verification = "源文件和目标文件均不存在"

            last_failure = f"{last_failure}；{verification}"
            if attempt + 1 < self._REMOTE_MOVE_ATTEMPTS:
                time.sleep(self._REMOTE_MOVE_RETRY_DELAYS[attempt])

        raise RuntimeError(f"{failure_label}（{last_failure}）")

    def _remote_conflict_key(
        self, connector: WebDavConnector, key: str, conflict: str, *, encrypted: bool = False
    ) -> str | None:
        if not self._remote_exists(connector, key):
            return key
        if conflict == "replace":
            return key
        if conflict == "skip":
            return None
        for number in range(2, 10_000):
            candidate = self._renamed_key(key, number)
            if encrypted:
                candidate = crypt_safe_key(candidate)
            if not self._remote_exists(connector, candidate):
                return candidate
        raise RuntimeError("无法生成不冲突的文件名")

    def resolve_target_key(self, source_id: str, directory: str, filename: str, conflict: str) -> str | None:
        """Resolve a logical destination without writing file content.

        OpenList native uploads still use the normal decrypted WebDAV view for
        conflict checks.  This keeps rename/replace/skip behavior identical to
        legacy writes, including rclone-crypt libraries, while the subsequent
        media transfer is performed by OpenList itself.
        """

        source = self.require_writable(source_id)
        key = _target_key(directory, filename)
        encrypted = source.get("config", {}).get("mode") == "encrypted"
        if encrypted:
            key = crypt_safe_key(key)
        with self._write_lock(source_id):
            if source["kind"] == "local":
                return self._local_conflict_key(source, key, conflict)
            connector = self.sources.connector(source_id)
            try:
                return self._remote_conflict_key(connector, key, conflict, encrypted=encrypted)
            finally:
                connector.close()

    @staticmethod
    def _trash_container_key(trash_key: str) -> str | None:
        """Return the per-item trash directory used by the current layout."""

        parent = posixpath.dirname(safe_relative_path(trash_key, allow_empty=False))
        if parent.startswith(".imagefind-trash/") and parent.count("/") == 1:
            return parent
        return None

    @staticmethod
    def _trash_key(trash_id: str, original_key: str) -> str:
        return posixpath.join(".imagefind-trash", trash_id, posixpath.basename(original_key))

    def _remote_restore_target(self, connector: WebDavConnector, item: dict) -> str:
        target = item["original_key"]
        if not self._remote_exists(connector, target):
            return target
        parent = posixpath.dirname(target)
        basename = posixpath.basename(target)
        recovered = posixpath.join(parent, f"已恢复-{item['id']}", basename)
        number = 2
        while self._remote_exists(connector, recovered):
            recovered = posixpath.join(parent, f"已恢复-{item['id']}-{number}", basename)
            number += 1
        return recovered

    def _cleanup_trash_container(self, source_id: str, trash_key: str) -> None:
        container = self._trash_container_key(trash_key)
        if not container:
            return
        source = self.sources.get(source_id)
        if source["kind"] == "local":
            try:
                self._local_path(source, container).rmdir()
            except OSError:
                pass
            return
        connector = self.sources.connector(source_id)
        try:
            try:
                connector.client.delete(connector.url_for(container).rstrip("/") + "/")
            except Exception:
                pass
        finally:
            connector.close()

    def transfer_committed(
        self,
        source_id: str,
        target_key: str,
        operation_id: str,
        staging_path: Path,
    ) -> bool:
        """Resolve the narrow crash window around an atomic destination commit."""

        source = self.sources.get(source_id)
        if source["kind"] == "local":
            return not staging_path.exists() and self._local_path(source, target_key).is_file()
        connector = self.sources.connector(source_id)
        try:
            temporary_key = posixpath.join(
                posixpath.dirname(target_key),
                f".{posixpath.basename(target_key)}.imagefind-{operation_id}.part",
            )
            if self._remote_exists(connector, temporary_key):
                return False
            return self._remote_exists(connector, target_key)
        finally:
            connector.close()

    @staticmethod
    def _check_cancel(cancelled: CancelCallback | None) -> None:
        if cancelled and cancelled():
            raise TransferCancelled("传输已取消")

    @staticmethod
    def _copy_local(
        source_path: Path,
        target: Path,
        progress: ProgressCallback | None,
        cancelled: CancelCallback | None,
        before_commit: CommitCallback | None = None,
        key: str = "",
    ) -> None:
        size = source_path.stat().st_size
        copied = 0
        temporary = target.with_name(f".{target.name}.imagefind-{uuid.uuid4().hex}.part")
        target.parent.mkdir(parents=True, exist_ok=True)
        try:
            with source_path.open("rb") as input_file, temporary.open("xb") as output_file:
                while chunk := input_file.read(4 * 1024 * 1024):
                    StorageService._check_cancel(cancelled)
                    output_file.write(chunk)
                    copied += len(chunk)
                    if progress:
                        progress(copied, size)
                output_file.flush()
                os.fsync(output_file.fileno())
            StorageService._check_cancel(cancelled)
            if before_commit:
                before_commit(key)
            os.replace(temporary, target)
        finally:
            temporary.unlink(missing_ok=True)

    def _upload_iterator(
        self,
        source_path: Path,
        progress: ProgressCallback | None,
        cancelled: CancelCallback | None,
    ) -> Iterator[bytes]:
        total = source_path.stat().st_size
        sent = 0
        with source_path.open("rb") as handle:
            while chunk := handle.read(4 * 1024 * 1024):
                StorageService._check_cancel(cancelled)
                if self.governor is not None:
                    self.governor.throttle_io(len(chunk), lane="transfer")
                sent += len(chunk)
                if progress:
                    progress(sent, total)
                yield chunk

    def _run_remote_request(
        self,
        request: Callable[[], object],
        close: Callable[[], None],
        cancelled: CancelCallback | None,
    ) -> object:
        """Run a blocking remote upload while retaining prompt cancellation.

        Once an HTTP client finishes sending the request body it can block for
        many minutes waiting for the storage provider's response. The content
        iterator can no longer observe cancellation at that point, so execute
        the request in a daemon worker and close its client when cancellation
        is requested. A finite HTTP timeout bounds providers that never reply.
        """

        finished = threading.Event()
        outcome: dict[str, object] = {}

        def run() -> None:
            try:
                outcome["response"] = request()
            except BaseException as exc:  # propagated on the transfer worker
                outcome["error"] = exc
            finally:
                finished.set()

        worker = threading.Thread(target=run, name="imagefind-remote-put", daemon=True)
        worker.start()
        while not finished.wait(self._REMOTE_CANCEL_POLL_SECONDS):
            if cancelled and cancelled():
                try:
                    close()
                finally:
                    finished.wait(self._REMOTE_CANCEL_JOIN_SECONDS)
                    raise TransferCancelled("传输已取消")
        error = outcome.get("error")
        if isinstance(error, BaseException):
            raise error
        return outcome["response"]

    @staticmethod
    def _ensure_remote_directories(connector: WebDavConnector, directory: str) -> None:
        current = ""
        for part in PurePosixPath(directory).parts if directory else ():
            current = posixpath.join(current, part)
            response = connector.client.request("MKCOL", connector.url_for(current).rstrip("/") + "/")
            if response.status_code not in {201, 405}:
                raise RuntimeError(f"创建远程目录失败：HTTP {response.status_code}")

    def write_file(
        self,
        source_id: str,
        directory: str,
        filename: str,
        source_path: Path,
        *,
        conflict: str = "rename",
        progress: ProgressCallback | None = None,
        cancelled: CancelCallback | None = None,
        consume_source: bool = False,
        operation_id: str | None = None,
        content_sha256: str | None = None,
        before_commit: CommitCallback | None = None,
    ) -> str | None:
        with self._write_lock(source_id):
            return self._write_file(
                source_id,
                directory,
                filename,
                source_path,
                conflict=conflict,
                progress=progress,
                cancelled=cancelled,
                consume_source=consume_source,
                operation_id=operation_id,
                content_sha256=content_sha256,
                before_commit=before_commit,
            )

    def _write_file(
        self,
        source_id: str,
        directory: str,
        filename: str,
        source_path: Path,
        *,
        conflict: str,
        progress: ProgressCallback | None,
        cancelled: CancelCallback | None,
        consume_source: bool,
        operation_id: str | None,
        content_sha256: str | None,
        before_commit: CommitCallback | None,
    ) -> str | None:
        source = self.require_writable(source_id)
        key = _target_key(directory, filename)
        if source["kind"] == "local":
            key = self._local_conflict_key(source, key, conflict)
            if key is None:
                return None
            target = self._local_path(source, key)
            if consume_source:
                self._check_cancel(cancelled)
                target.parent.mkdir(parents=True, exist_ok=True)
                if source_path.stat().st_dev == target.parent.stat().st_dev:
                    if before_commit:
                        before_commit(key)
                    size = source_path.stat().st_size
                    os.replace(source_path, target)
                    if progress:
                        progress(size, size)
                else:
                    self._copy_local(
                        source_path,
                        target,
                        progress,
                        cancelled,
                        before_commit=before_commit,
                        key=key,
                    )
                    source_path.unlink(missing_ok=True)
            else:
                self._copy_local(source_path, target, progress, cancelled, before_commit=before_commit, key=key)
            return key
        connector = self.sources.connector(source_id)
        control: AlistClient | None = None
        temporary_key: str | None = None
        committed = False
        try:
            key = self._remote_conflict_key(connector, key, conflict)
            if key is None:
                return None
            self._ensure_remote_directories(connector, posixpath.dirname(key))
            token = operation_id or uuid.uuid4().hex
            temporary_key = posixpath.join(
                posixpath.dirname(key),
                f".{posixpath.basename(key)}.imagefind-{token}.part",
            )
            connector.client.delete(connector.url_for(temporary_key))
            size = source_path.stat().st_size
            control = self._openlist_upload_client(source_id, source) if content_sha256 else None
            if control:
                self._run_remote_request(
                    lambda: control.put_stream(
                        temporary_key,
                        self._upload_iterator(source_path, progress, cancelled),
                        size_bytes=size,
                        content_sha256=content_sha256,
                        timeout=self._REMOTE_PUT_TIMEOUT,
                    ),
                    control.close,
                    cancelled,
                )
            else:
                response = self._run_remote_request(
                    lambda: connector.client.put(
                        connector.url_for(temporary_key),
                        headers={
                            "Content-Length": str(size),
                            "Content-Type": "application/octet-stream",
                        },
                        content=self._upload_iterator(source_path, progress, cancelled),
                        timeout=self._REMOTE_PUT_TIMEOUT,
                    ),
                    connector.close,
                    cancelled,
                )
                if response.status_code not in {200, 201, 204}:
                    raise RuntimeError(f"远程上传失败：HTTP {response.status_code}")
            self._check_cancel(cancelled)
            if before_commit:
                before_commit(key)
            self._remote_move(
                connector,
                temporary_key,
                key,
                overwrite=conflict == "replace",
                failure_label="远程媒体库不支持安全原子写入",
            )
            committed = True
            return key
        finally:
            if temporary_key and not committed:
                try:
                    connector.client.delete(connector.url_for(temporary_key))
                except Exception:
                    pass
            if control:
                control.close()
            connector.close()

    def mkdir(self, source_id: str, path: str) -> None:
        with self._write_lock(source_id):
            self._mkdir(source_id, path)

    def _mkdir(self, source_id: str, path: str) -> None:
        source = self.require_writable(source_id)
        key = safe_relative_path(path, allow_empty=False)
        if source["kind"] == "local":
            self._local_path(source, key).mkdir(parents=True, exist_ok=True)
            return
        connector = self.sources.connector(source_id)
        try:
            self._ensure_remote_directories(connector, key)
        finally:
            connector.close()

    def move(self, source_id: str, source_key: str, destination_key: str, *, overwrite: bool = False) -> None:
        with self._write_lock(source_id):
            self._move(source_id, source_key, destination_key, overwrite=overwrite)

    def _openlist_move(self, client: AlistClient, old: str, new: str, *, overwrite: bool) -> None:
        """Use the provider control plane and verify an eventually-consistent move.

        Trash and restore preserve basenames. Do not emulate a rename with a
        copy/delete or weaken Overwrite=F when the destination already exists.
        """
        original = client.object_info(old, refresh=True)
        if original is None:
            raise FileNotFoundError("OpenList 源对象不存在，请刷新后重试")
        if not overwrite and client.object_info(new, refresh=True) is not None:
            raise FileExistsError("OpenList 目标已存在，源文件保持不变")
        client.ensure_directory(posixpath.dirname(new))
        failure: Exception | None = None
        try:
            client.move_file(old, posixpath.dirname(new), overwrite=overwrite)
        except Exception as exc:
            failure = exc
        # A successful API response can precede the cloud provider committing
        # its directory metadata. Refresh both paths instead of trusting cache.
        for attempt in range(12):
            source_info = client.object_info(old, refresh=True)
            target = client.object_info(new, refresh=True)
            if source_info is None and target is not None:
                if bool(target.get("is_dir")) != bool(original.get("is_dir")):
                    raise RuntimeError("OpenList 移动后对象类型不一致，请检查回收站")
                if not original.get("is_dir") and target.get("size") != original.get("size"):
                    raise RuntimeError("OpenList 移动后文件长度不一致，请检查回收站")
                return
            if attempt < 11:
                time.sleep(0.25)
        if failure is not None:
            # Keep client exception text (which can contain signed URLs or
            # credentials) out of the task journal displayed in all clients.
            raise RuntimeError("OpenList 移动失败，移动权限或云盘状态未满足；源文件与目标状态未收敛") from failure
        raise RuntimeError("OpenList 移动未完成，源文件与目标状态未收敛，请检查云盘后重试")

    def _move(self, source_id: str, source_key: str, destination_key: str, *, overwrite: bool) -> None:
        source = self.require_writable(source_id)
        old = safe_relative_path(source_key, allow_empty=False)
        new = safe_relative_path(destination_key, allow_empty=False)
        if old == new:
            return
        if source["kind"] == "local":
            old_path = self._local_path(source, old, must_exist=True)
            new_path = self._local_path(source, new)
            new_path.parent.mkdir(parents=True, exist_ok=True)
            if new_path.exists() and not overwrite:
                raise FileExistsError(new)
            os.replace(old_path, new_path)
            return
        config = source["config"]
        encrypted = config.get("driver") == "alist" and config.get("mode") == "encrypted"
        physical_old, physical_new = old, new
        control: AlistClient | None = None
        if encrypted:
            # The managed rclone playback endpoint is intentionally read-only.
            # Translate names with its existing crypt key; move the ciphertext
            # directly with the same configured OpenList account.
            physical_old = self.sources.rclone.encode_crypt_path(source, old)
            physical_new = self.sources.rclone.encode_crypt_path(source, new)
            if posixpath.basename(physical_old) == posixpath.basename(physical_new):
                control = AlistClient(
                    config["base_url"], config.get("username", ""), source["secrets"].get("password", ""),
                    root_path=config.get("openlist_target_path") or config.get("root_path", ""),
                    verify_tls=config.get("verify_tls", True), timeout=self.settings.remote_timeout_seconds,
                )
        elif posixpath.basename(old) == posixpath.basename(new):
            # Generic /dav/ sources must pass the existing authenticated
            # same-origin probe before selecting an OpenList control API.
            control = self._openlist_upload_client(source_id, source)
        if control is not None:
            try:
                self._openlist_move(control, physical_old, physical_new, overwrite=overwrite)
            finally:
                control.close()
                if encrypted:
                    self.sources.rclone.stop(source_id)
            return
        connector = self.sources.connector(source_id)
        try:
            self._ensure_remote_directories(connector, posixpath.dirname(new))
            self._remote_move(
                connector,
                old,
                new,
                overwrite=overwrite,
                failure_label="远程移动失败",
            )
        finally:
            connector.close()

    def trash(self, source_id: str, key: str) -> str:
        with self._write_lock(source_id):
            return self._trash(source_id, key)

    def _trash(self, source_id: str, key: str) -> str:
        source = self.require_writable(source_id)
        original = safe_relative_path(key, allow_empty=False)
        trash_id = str(uuid.uuid4())
        # OpenList and some cloud-backed WebDAV providers cannot reliably
        # rename while moving across directories. A unique directory lets the
        # MOVE preserve the original basename while still avoiding conflicts.
        trash_key = self._trash_key(trash_id, original)
        size = 0
        storage_backend = "legacy_webdav"
        physical_original_path: str | None = None
        physical_trash_path: str | None = None
        physical_size = 0
        with self.db.read() as conn:
            video = conn.execute(
                "SELECT size_bytes,storage_backend,physical_path,physical_size_bytes FROM videos "
                "WHERE source_id=? AND source_key=?",
                (source_id, original),
            ).fetchone()
        if video is not None:
            size = int(video["size_bytes"] or 0)
            storage_backend = str(video["storage_backend"] or "legacy_webdav")
            physical_original_path = str(video["physical_path"] or "") or None
            physical_size = int(video["physical_size_bytes"] or 0)
        native_mapping = None
        if self.openlist_native is not None and self.openlist_native.enabled(source_id):
            native_mapping = self.openlist_native.physical_object_for_key(source_id, original)
            if native_mapping is None and storage_backend == "openlist_native":
                raise RuntimeError("OpenList 原生文件缺少持久物理路径，无法安全移入回收站")
            if native_mapping is not None:
                physical_original_path, physical_size, logical_size = native_mapping
                size = logical_size or size
                storage_backend = "openlist_native"
        if source["kind"] == "local":
            path = self._local_path(source, original, must_exist=True)
            size = path.stat().st_size if path.is_file() else 0
        if native_mapping is not None:
            physical_trash_path = self.openlist_native.trash_object(
                source_id,
                trash_id,
                physical_original_path,
                physical_size,
            )
        else:
            self.move(source_id, original, trash_key)
        now = datetime.now(UTC)
        try:
            with self.db.transaction() as conn:
                conn.execute(
                    "INSERT INTO trash(id,source_id,original_key,trash_key,display_name,size_bytes,"
                    "storage_backend,physical_original_path,physical_trash_path,physical_size_bytes,"
                    "deleted_at,expires_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                    (
                        trash_id,
                        source_id,
                        original,
                        trash_key,
                        posixpath.basename(original),
                        size,
                        storage_backend,
                        physical_original_path,
                        physical_trash_path,
                        physical_size if native_mapping is not None else None,
                        now.isoformat(),
                        (now + timedelta(days=self.settings.trash_retention_days)).isoformat(),
                    ),
                )
                conn.execute(
                    "UPDATE videos SET available=0,status='offline',updated_at=? WHERE source_id=? AND "
                    "(source_key=? OR source_key LIKE ?)",
                    (utcnow(), source_id, original, original.rstrip("/") + "/%"),
                )
        except Exception:
            # The source move and the database transaction cannot share a real
            # transaction. Compensate immediately so a database failure never
            # strands a remote object in an untracked trash path.
            try:
                if native_mapping is not None and physical_trash_path and physical_original_path:
                    self.openlist_native.restore_object(
                        source_id,
                        physical_trash_path,
                        physical_original_path,
                        physical_size,
                    )
                else:
                    self.move(source_id, trash_key, original)
                    self._cleanup_trash_container(source_id, trash_key)
            except Exception as rollback_error:
                raise RuntimeError("写入回收站记录失败，且源文件回滚失败，请检查存储连接") from rollback_error
            raise
        return trash_id

    def list_trash(self, source_id: str | None = None) -> list[dict]:
        with self.db.read() as conn:
            if source_id:
                rows = conn.execute(
                    "SELECT * FROM trash WHERE source_id=? ORDER BY deleted_at DESC", (source_id,)
                ).fetchall()
            else:
                rows = conn.execute("SELECT * FROM trash ORDER BY deleted_at DESC").fetchall()
        return [dict(row) for row in rows]

    def restore(self, trash_id: str) -> str:
        with self.db.read() as conn:
            row = conn.execute("SELECT * FROM trash WHERE id=?", (trash_id,)).fetchone()
        if not row:
            raise KeyError(trash_id)
        item = dict(row)
        with self._write_lock(item["source_id"]):
            return self._restore(item)

    def _restore(self, item: dict) -> str:
        source = self.require_writable(item["source_id"])
        target = item["original_key"]
        if item.get("storage_backend") == "openlist_native":
            if (
                self.openlist_native is None
                or not item.get("physical_trash_path")
                or not item.get("physical_original_path")
            ):
                raise RuntimeError("OpenList 回收站记录缺少物理路径，无法安全恢复")
            expected_size = int(item.get("physical_size_bytes") or 0)
            if not expected_size:
                with self.db.read() as conn:
                    row = conn.execute(
                        "SELECT physical_size_bytes FROM videos WHERE source_id=? AND source_key=?",
                        (item["source_id"], item["original_key"]),
                    ).fetchone()
                expected_size = int(row[0] or 0) if row else 0
            if not expected_size:
                obj = self.openlist_native.client(item["source_id"]).object_info(item["physical_trash_path"])
                expected_size = int((obj or {}).get("size") or 0)
            self.openlist_native.restore_object(
                item["source_id"],
                item["physical_trash_path"],
                item["physical_original_path"],
                expected_size,
            )
            try:
                with self.db.transaction() as conn:
                    conn.execute("DELETE FROM trash WHERE id=?", (item["id"],))
                    conn.execute(
                        "DELETE FROM video_tombstones WHERE source_id=? AND source_key=?",
                        (item["source_id"], item["original_key"]),
                    )
            except Exception:
                # Put the object back into the same isolated trash id if the
                # catalog transaction fails after the physical restore.
                restored_trash = self.openlist_native.trash_object(
                    item["source_id"],
                    item["id"],
                    item["physical_original_path"],
                    expected_size,
                )
                if restored_trash != item["physical_trash_path"]:
                    raise RuntimeError("恢复记录提交失败，且物理回收站路径发生变化") from None
                raise
            return target
        if source["kind"] == "local":
            resolved = self._local_conflict_key(source, target, "rename")
            if resolved:
                target = resolved
        else:
            connector = self.sources.connector(item["source_id"])
            try:
                target = self._remote_restore_target(connector, item)
            finally:
                connector.close()
        self.move(item["source_id"], item["trash_key"], target)
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM trash WHERE id=?", (item["id"],))
            conn.execute(
                "DELETE FROM video_tombstones WHERE source_id=? AND source_key=?",
                (item["source_id"], item["original_key"]),
            )
            if target != item["original_key"]:
                conn.execute(
                    "DELETE FROM video_tombstones WHERE source_id=? AND source_key=?",
                    (item["source_id"], target),
                )
        self._cleanup_trash_container(item["source_id"], item["trash_key"])
        return target

    def purge(self, trash_id: str) -> None:
        with self.db.read() as conn:
            row = conn.execute("SELECT * FROM trash WHERE id=?", (trash_id,)).fetchone()
        if not row:
            raise KeyError(trash_id)
        item = dict(row)
        with self._write_lock(item["source_id"]):
            self._purge(item)

    def _purge(self, item: dict) -> None:
        source = self.require_writable(item["source_id"])
        if item.get("storage_backend") == "openlist_native":
            if self.openlist_native is None or not item.get("physical_trash_path"):
                raise RuntimeError("OpenList 回收站记录缺少物理路径，无法安全永久删除")
            self.openlist_native.purge_object(item["source_id"], item["physical_trash_path"])
        elif source["kind"] == "local":
            path = self._local_path(source, item["trash_key"], must_exist=True)
            if path.is_dir():
                shutil.rmtree(path)
            else:
                path.unlink()
        else:
            connector = self.sources.connector(item["source_id"])
            try:
                response = connector.client.delete(connector.url_for(item["trash_key"]))
                if response.status_code not in {200, 204, 404}:
                    raise RuntimeError(f"远程删除失败：HTTP {response.status_code}")
            finally:
                connector.close()
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM trash WHERE id=?", (item["id"],))
        if item.get("storage_backend") != "openlist_native":
            self._cleanup_trash_container(item["source_id"], item["trash_key"])

    def purge_expired(self) -> int:
        with self.db.read() as conn:
            ids = [
                row["id"]
                for row in conn.execute("SELECT id FROM trash WHERE expires_at<=? ORDER BY expires_at", (utcnow(),))
            ]
        removed = 0
        for trash_id in ids:
            try:
                self.purge(trash_id)
            except (OSError, RuntimeError, PermissionError, KeyError):
                continue
            removed += 1
        return removed

    def direct_url(self, source_id: str, key: str) -> str | None:
        source = self.sources.get(source_id)
        config = source["config"]
        if config.get("driver") != "alist" or config.get("mode") != "direct":
            return None
        client = AlistClient(
            config["base_url"],
            config.get("username", ""),
            source["secrets"].get("password", ""),
            root_path=config.get("root_path", ""),
            verify_tls=config.get("verify_tls", True),
            timeout=self.settings.remote_timeout_seconds,
        )
        try:
            return client.raw_url(key)
        finally:
            client.close()
