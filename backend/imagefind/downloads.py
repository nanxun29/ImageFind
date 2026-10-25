from __future__ import annotations

import base64
import json
import logging
import os
import posixpath
import secrets
import shutil
import signal
import socket
import subprocess
import threading
import time
import uuid
from pathlib import Path
from urllib.parse import unquote, urlparse

import httpx

from .database import Database, utcnow
from .jobs import JobCancelled, JobQueue
from .remote import safe_relative_path
from .sources import VIDEO_EXTENSIONS
from .storage import StorageService
from .transfer_metrics import TransferRates, public_metrics

logger = logging.getLogger(__name__)


class Aria2Unavailable(RuntimeError):
    pass


class DownloadService:
    """Private loopback aria2 controller and persistent transfer queue."""

    def __init__(self, db: Database, settings, jobs: JobQueue, storage: StorageService, secrets=None):
        from .download_proxy import DownloadProxy

        self.proxy = DownloadProxy(db, secrets or getattr(getattr(storage, "sources", None), "secrets", None))
        self._rates = TransferRates()
        self.db = db
        self.settings = settings
        self.jobs = jobs
        self.storage = storage
        self._lock = threading.RLock()
        self._process: subprocess.Popen | None = None
        self._rpc_url = ""
        self._secret = ""
        self._effective_limit = 0
        self._session = settings.download_staging_dir / "aria2.session"
        self._orphaned_cleaned = self.cleanup_orphaned()

    def cleanup_orphaned(self) -> int:
        cleaned = 0
        root = str(self.settings.download_staging_dir.resolve())
        try:
            candidates = [path for path in Path("/proc").iterdir() if path.name.isdigit()]
        except OSError:
            return 0
        for path in candidates:
            try:
                status = (path / "status").read_text(encoding="utf-8")
                ppid = int(next(line.split()[1] for line in status.splitlines() if line.startswith("PPid:")))
                arguments = (path / "cmdline").read_bytes().replace(b"\0", b" ").decode(errors="replace")
            except (OSError, ValueError, StopIteration):
                continue
            if ppid != 1 or root not in arguments or "aria2c" not in arguments:
                continue
            pid = int(path.name)
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                continue
            cleaned += 1
        return cleaned

    def executable(self) -> str | None:
        configured = str(self.settings.aria2_path or "aria2c")
        if os.path.isabs(configured):
            return configured if os.access(configured, os.X_OK) else None
        return shutil.which(configured)

    def runtime(self) -> dict:
        executable = self.executable()
        running = bool(self._process and self._process.poll() is None)
        return {
            "available": executable is not None,
            "running": running,
            "executable": executable,
            "max_concurrent_downloads": 1,
            "max_connections_per_server": self.settings.aria2_max_connections,
            "global_download_limit_bytes": self.settings.aria2_download_limit_mb * 1024**2,
            "staging_quota_bytes": int(self.settings.upload_staging_gb * 1024**3),
            "reserve_bytes": int(self.settings.upload_reserve_gb * 1024**3),
            "orphaned_cleaned": self._orphaned_cleaned,
        }

    @staticmethod
    def _free_port() -> int:
        listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        try:
            listener.bind(("127.0.0.1", 0))
            return int(listener.getsockname()[1])
        finally:
            listener.close()

    @staticmethod
    def _demote() -> None:
        try:
            os.nice(15)
        except OSError:
            pass

    def _start(self) -> None:
        with self._lock:
            if self._process and self._process.poll() is None:
                return
            executable = self.executable()
            if not executable:
                raise Aria2Unavailable("未找到系统 aria2c，请先在飞牛中安装 aria2")
            port = self._free_port()
            self._secret = secrets.token_urlsafe(32)
            self._rpc_url = f"http://127.0.0.1:{port}/jsonrpc"
            self._session.parent.mkdir(parents=True, exist_ok=True)
            self._session.touch(exist_ok=True)
            command = [
                executable,
                "--enable-rpc=true",
                "--rpc-listen-all=false",
                f"--rpc-listen-port={port}",
                f"--rpc-secret={self._secret}",
                "--max-concurrent-downloads=1",
                f"--max-connection-per-server={self.settings.aria2_max_connections}",
                f"--max-overall-download-limit={self.settings.aria2_download_limit_mb}M",
                "--continue=true",
                "--auto-file-renaming=true",
                "--allow-overwrite=false",
                "--no-conf=true",
                "--follow-torrent=mem",
                "--seed-time=0",
                "--file-allocation=none",
                f"--dir={self.settings.download_staging_dir}",
            ]
            self._process = subprocess.Popen(
                command,
                stdin=subprocess.DEVNULL,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                start_new_session=True,
                preexec_fn=self._demote,
                env={
                    key: value
                    for key, value in os.environ.items()
                    if key.lower() not in {"http_proxy", "https_proxy", "ftp_proxy", "all_proxy"}
                },
            )
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                if self._process.poll() is not None:
                    raise Aria2Unavailable("系统 aria2c 启动失败")
                try:
                    self._rpc("aria2.getVersion", [])
                    return
                except (httpx.HTTPError, RuntimeError):
                    time.sleep(0.1)
            self._process.terminate()
            raise Aria2Unavailable("系统 aria2c 启动超时")

    def _rpc(self, method: str, parameters: list | None = None):
        payload = {
            "jsonrpc": "2.0",
            "id": uuid.uuid4().hex,
            "method": method,
            "params": [f"token:{self._secret}", *(parameters or [])],
        }
        with httpx.Client(trust_env=False) as client:
            response = client.post(self._rpc_url, json=payload, timeout=10)
        response.raise_for_status()
        result = response.json()
        if result.get("error"):
            message = str(result["error"].get("message") or "aria2 请求失败")
            raise RuntimeError("aria2 代理配置请求失败" if method == "aria2.changeOption" else message[:500])
        return result.get("result")

    def _discard_gid(self, gid: str, *, active: bool) -> None:
        """Best-effort aria2 cleanup that never blocks a local state change."""

        methods = ["aria2.forceRemove", "aria2.removeDownloadResult"] if active else ["aria2.removeDownloadResult"]
        succeeded = False
        last_error: Exception | None = None
        try:
            self._start()
        except Exception as exc:  # aria2 cleanup must not turn delete/retry into HTTP 500
            last_error = exc
        else:
            for method in methods:
                try:
                    self._rpc(method, [gid])
                    succeeded = True
                except Exception as exc:  # stale GIDs and a disappearing daemon are expected here
                    last_error = exc
        if not succeeded and last_error is not None:
            logger.warning(
                "aria2 result cleanup was skipped for gid %s (%s)",
                gid,
                type(last_error).__name__,
            )

    @staticmethod
    def _kind(uri: str) -> str:
        if uri.startswith("magnet:?"):
            return "magnet"
        scheme = urlparse(uri).scheme.lower()
        if scheme not in {"http", "https", "ftp"}:
            raise ValueError("只支持 HTTP、HTTPS、FTP、magnet 和 .torrent")
        return "url"

    def _check_capacity(self) -> None:
        usage = shutil.disk_usage(self.settings.download_staging_dir)
        reserve = int(self.settings.upload_reserve_gb * 1024**3)
        if usage.free < reserve:
            raise OSError("下载暂存盘剩余空间不足")
        total = sum(
            path.stat().st_size
            for path in self.settings.download_staging_dir.rglob("*")
            if path.is_file() and not path.is_symlink()
        )
        if total >= int(self.settings.upload_staging_gb * 1024**3):
            raise OSError("后台下载暂存空间已达到 100 GiB 上限")

    def create(self, uri: str, source_id: str, relative_path: str = "", proxy: dict | None = None) -> dict:
        uri = uri.strip()
        if not uri or len(uri) > 8192:
            raise ValueError("下载地址无效")
        kind = self._kind(uri)
        self.storage.require_writable(source_id)
        relative = safe_relative_path(relative_path)
        self._check_capacity()
        task_id = str(uuid.uuid4())
        self.proxy.save(proxy or {}, task_id)
        task_dir = self.settings.download_staging_dir / task_id
        task_dir.mkdir(mode=0o700)
        name = "磁力下载" if kind == "magnet" else Path(unquote(urlparse(uri).path)).name or "后台下载"
        now = utcnow()
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO downloads(id,kind,source_uri,source_id,relative_path,staging_path,display_name,"
                "created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)",
                (task_id, kind, uri, source_id, relative, str(task_dir), name[:500], now, now),
            )
            job_id = self.jobs.enqueue(
                "aria2_download",
                {"download_id": task_id},
                dedupe_key=f"download:{task_id}",
                connection=conn,
            )
            conn.execute("UPDATE downloads SET job_id=? WHERE id=?", (job_id, task_id))
        return self.get(task_id)

    def create_torrent(
        self, content: bytes, filename: str, source_id: str, relative_path: str = "", proxy: dict | None = None
    ) -> dict:
        if not content or len(content) > 100 * 1024**2:
            raise ValueError("Torrent 文件必须小于 100 MiB")
        self.storage.require_writable(source_id)
        relative = safe_relative_path(relative_path)
        self._check_capacity()
        task_id = str(uuid.uuid4())
        self.proxy.save(proxy or {}, task_id)
        task_dir = self.settings.download_staging_dir / task_id
        task_dir.mkdir(mode=0o700)
        torrent_path = task_dir / "source.torrent"
        torrent_path.write_bytes(content)
        os.chmod(torrent_path, 0o600)
        now = utcnow()
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO downloads(id,kind,source_uri,source_id,relative_path,staging_path,display_name,"
                "created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)",
                (task_id, "torrent", str(torrent_path), source_id, relative, str(task_dir), filename[:500], now, now),
            )
            job_id = self.jobs.enqueue(
                "aria2_download",
                {"download_id": task_id},
                dedupe_key=f"download:{task_id}",
                connection=conn,
            )
            conn.execute("UPDATE downloads SET job_id=? WHERE id=?", (job_id, task_id))
        return self.get(task_id)

    def get(self, download_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute("SELECT * FROM downloads WHERE id=?", (download_id,)).fetchone()
        if not row:
            raise KeyError(download_id)
        value = dict(row)
        value["proxy"] = self.proxy.read(download_id)
        value["files"] = json.loads(value.pop("files_json") or "[]")
        # A local torrent staging path and full remote URL are operational
        # details; the UI only needs the safe kind and display name.
        value.pop("source_uri", None)
        value.pop("staging_path", None)
        value.update(public_metrics(value, active=value["status"] in {"downloading", "transferring"}))
        return value

    def list(self) -> list[dict]:
        with self.db.read() as conn:
            ids = [
                row["id"]
                for row in conn.execute("SELECT id FROM downloads WHERE history_hidden=FALSE ORDER BY created_at DESC")
            ]
        return [self.get(task_id) for task_id in ids]

    def _row(self, download_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute("SELECT * FROM downloads WHERE id=?", (download_id,)).fetchone()
        if not row:
            raise KeyError(download_id)
        return dict(row)

    def _set_status(self, download_id: str, status: str, **values) -> None:
        allowed = {
            "gid",
            "progress",
            "total_bytes",
            "completed_bytes",
            "download_speed",
            "files_json",
            "error",
            "finished_at",
            "job_id",
        }
        fields = {key: value for key, value in values.items() if key in allowed}
        if status == "downloading" and "completed_bytes" in fields:
            fields["transfer_metrics_json"] = self._rates.sample(
                download_id, "downloading", fields["completed_bytes"], fields.get("total_bytes", 0)
            )
        if status == "transferring" and "download_speed" in values:
            fields["transfer_metrics_json"] = "{}"
        fields.update({"status": status, "updated_at": utcnow()})
        if status in {"queued", "downloading"}:
            fields["history_hidden"] = False
        assignments = ",".join(f"{key}=?" for key in fields)
        with self.db.transaction() as conn:
            conn.execute(
                f"UPDATE downloads SET {assignments} WHERE id=?",
                (*fields.values(), download_id),
            )

    @staticmethod
    def _safe_files(task_dir: Path, aria_files: list[dict]) -> list[tuple[Path, str]]:
        root = task_dir.resolve(strict=True)
        result: list[tuple[Path, str]] = []
        for item in aria_files:
            if str(item.get("selected", "true")).lower() == "false":
                continue
            path = Path(str(item.get("path") or ""))
            try:
                resolved = path.resolve(strict=True)
                relative = resolved.relative_to(root)
            except (OSError, ValueError):
                raise ValueError("aria2 返回了暂存目录之外的文件") from None
            if path.is_symlink() or not resolved.is_file() or any(part in {"", ".", ".."} for part in relative.parts):
                raise ValueError("下载内容包含不安全的文件路径")
            if relative.name == "source.torrent" or relative.name.endswith(".aria2"):
                continue
            result.append((resolved, relative.as_posix()))
        return result

    def _transfer(self, job_id: str, row: dict, files: list[tuple[Path, str]]) -> list[str]:
        transferred: list[str] = []
        total = sum(path.stat().st_size for path, _ in files)
        completed = 0
        last_metric_write = 0.0
        for index, (path, relative) in enumerate(files):
            self.jobs.checkpoint(job_id, f"写入媒体库 {index + 1}/{len(files)}")
            parent = posixpath.dirname(relative)
            destination = posixpath.join(row["relative_path"], parent) if parent else row["relative_path"]

            completed_before = completed

            def progress(sent: int, size: int, *, offset: int = completed_before) -> None:
                nonlocal last_metric_write
                metrics = self._rates.sample(row["id"], "transferring", offset + sent, total)
                if time.monotonic() - last_metric_write < 1 and sent < size:
                    return
                last_metric_write = time.monotonic()
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE downloads SET transfer_metrics_json=?,updated_at=? WHERE id=?",
                        (metrics, utcnow(), row["id"]),
                    )
                )
                value = (offset + sent) / total if total else 1
                self.jobs.update(job_id, 0.9 + value * 0.09, f"写入媒体库 {value:.0%}")

            key = self.storage.write_file(
                row["source_id"],
                destination,
                path.name,
                path,
                conflict="rename",
                progress=progress,
                cancelled=lambda: self.jobs._cancel_requested(job_id),
            )
            completed += path.stat().st_size
            if key:
                transferred.append(key)
                if Path(key).suffix.lower() in VIDEO_EXTENSIONS:
                    self.jobs.enqueue(
                        "refresh_path",
                        {"source_id": row["source_id"], "key": key},
                        dedupe_key=f"refresh:{row['source_id']}:{key}",
                    )
        return transferred

    def run(self, job_id: str, download_id: str) -> None:
        row = self._row(download_id)
        task_dir = Path(row["staging_path"])
        self._start()
        gid = row.get("gid")
        if gid:
            try:
                self._rpc("aria2.tellStatus", [gid, ["status"]])
            except RuntimeError:
                gid = None
        if not gid:
            options = {"dir": str(task_dir), "seed-time": "0", **self.proxy.options(download_id)}
            if row["kind"] == "torrent":
                content = Path(row["source_uri"]).read_bytes()
                gid = self._rpc("aria2.addTorrent", [base64.b64encode(content).decode(), [], options])
            else:
                gid = self._rpc("aria2.addUri", [[row["source_uri"]], options])
            self._set_status(download_id, "downloading", gid=gid, error=None)
        try:
            while True:
                if self.jobs._cancel_requested(job_id):
                    raise JobCancelled("下载已取消")
                reason = (
                    self.jobs.governor.pressure_reason(lane="download", running=True)
                    if self.jobs.governor is not None
                    else None
                )
                if self.jobs.governor is not None:
                    effective_limit = min(
                        self.settings.aria2_download_limit_mb * 1024**2,
                        self.jobs.governor.effective_io_limit_bytes(),
                    )
                    if effective_limit != self._effective_limit:
                        self._rpc(
                            "aria2.changeGlobalOption",
                            [{"max-overall-download-limit": str(effective_limit)}],
                        )
                        self._effective_limit = effective_limit
                if reason:
                    try:
                        self._rpc("aria2.forcePause", [gid])
                    except RuntimeError:
                        pass
                    self.jobs.checkpoint(job_id, reason)
                    try:
                        self._rpc("aria2.unpause", [gid])
                    except RuntimeError:
                        pass
                status = self._rpc(
                    "aria2.tellStatus",
                    [
                        gid,
                        [
                            "gid",
                            "status",
                            "totalLength",
                            "completedLength",
                            "downloadSpeed",
                            "files",
                            "followedBy",
                            "errorMessage",
                        ],
                    ],
                )
                followed = status.get("followedBy") or []
                if status["status"] == "complete" and followed:
                    gid = followed[0]
                    self._set_status(download_id, "downloading", gid=gid)
                    continue
                total = int(status.get("totalLength") or 0)
                completed = int(status.get("completedLength") or 0)
                progress = completed / total if total else 0
                files_json = json.dumps(status.get("files") or [], ensure_ascii=False)
                state = "paused" if status["status"] == "paused" else "downloading"
                self._set_status(
                    download_id,
                    state,
                    progress=progress,
                    total_bytes=total,
                    completed_bytes=completed,
                    download_speed=int(status.get("downloadSpeed") or 0),
                    files_json=files_json,
                )
                self.jobs.update(job_id, progress * 0.9, f"后台下载 {progress:.0%}")
                if status["status"] == "complete":
                    aria_files = status.get("files") or []
                    break
                if status["status"] in {"error", "removed"}:
                    raise RuntimeError(str(status.get("errorMessage") or "aria2 下载失败")[:500])
                time.sleep(1)
            files = self._safe_files(task_dir, aria_files)
            if not files:
                raise RuntimeError("下载完成，但没有可传输的文件")
            self._set_status(download_id, "transferring", download_speed=0)
            transferred = self._transfer(job_id, row, files)
            self._set_status(
                download_id,
                "completed",
                progress=1,
                download_speed=0,
                files_json=json.dumps(transferred, ensure_ascii=False),
                finished_at=utcnow(),
                error=None,
            )
            shutil.rmtree(task_dir, ignore_errors=True)
        except JobCancelled:
            self._discard_gid(gid, active=True)
            self._set_status(download_id, "cancelled", download_speed=0, finished_at=utcnow())
            raise
        except Exception as exc:
            self._set_status(download_id, "failed", download_speed=0, error=str(exc)[:1000], finished_at=utcnow())
            raise

    async def handle(self, job_id: str, payload: dict) -> None:
        import asyncio

        await asyncio.to_thread(self.run, job_id, payload["download_id"])

    def set_proxy(self, download_id: str, body: dict) -> dict:
        row = self._row(download_id)
        if row["status"] not in {"paused", "queued", "failed"}:
            raise ValueError("请先暂停下载，再修改代理")
        self.proxy.save(body, download_id)
        return self.get(download_id)

    def pause(self, download_id: str) -> dict:
        row = self._row(download_id)
        if row["status"] not in {"queued", "downloading"}:
            raise ValueError("该下载任务当前不能暂停")
        if row["status"] == "queued" and row.get("job_id"):
            try:
                self.jobs.request_cancel(row["job_id"])
            except (KeyError, ValueError):
                pass
        elif row.get("gid"):
            self._start()
            self._rpc("aria2.forcePause", [row["gid"]])
        self._set_status(download_id, "paused", download_speed=0)
        return self.get(download_id)

    def resume(self, download_id: str) -> dict:
        row = self._row(download_id)
        if row["status"] != "paused":
            raise ValueError("该下载任务没有暂停")
        job_id = row.get("job_id")
        if row.get("gid"):
            self._start()
            try:
                self._rpc("aria2.tellStatus", [row["gid"], ["status"]])
            except RuntimeError:
                row["gid"] = None
                self._set_status(download_id, "paused", gid=None)
            if row.get("gid"):
                self._rpc("aria2.changeOption", [row["gid"], self.proxy.options(download_id)])
                self._rpc("aria2.unpause", [row["gid"]])
        if not row.get("gid"):
            job_id = self.jobs.enqueue(
                "aria2_download", {"download_id": download_id}, dedupe_key=f"download:{download_id}"
            )
        self._set_status(download_id, "downloading" if row.get("gid") else "queued", job_id=job_id)
        return self.get(download_id)

    def retry(self, download_id: str) -> dict:
        dedupe_key = f"download:{download_id}"
        with self.db.transaction() as conn:
            row = conn.execute(
                "SELECT * FROM downloads WHERE id=? FOR UPDATE",
                (download_id,),
            ).fetchone()
            if row is None:
                raise KeyError(download_id)
            row = dict(row)
            if row["status"] != "failed":
                raise ValueError("只有失败的下载任务可以重试")

            # DownloadService records the failure just before the lane worker
            # records its job failure. A fast retry can therefore observe the
            # old job as running and collide with its active dedupe key even
            # though the handler has already finished all download work.
            old_job_id = row.get("job_id")
            if old_job_id:
                old_job = conn.execute(
                    "SELECT status,dedupe_key FROM jobs WHERE id=? FOR UPDATE",
                    (old_job_id,),
                ).fetchone()
                if old_job and old_job["status"] in {"queued", "running"} and old_job["dedupe_key"] == dedupe_key:
                    conn.execute(
                        "UPDATE jobs SET dedupe_key=? WHERE id=?",
                        (f"{dedupe_key}:finished:{old_job_id}", old_job_id),
                    )

            job_id = self.jobs.enqueue(
                "aria2_download",
                {"download_id": download_id},
                dedupe_key=dedupe_key,
                connection=conn,
            )
            conn.execute(
                "UPDATE downloads SET history_hidden=FALSE,transfer_metrics_json='{}',gid=NULL,"
                "status='queued',error=NULL,finished_at=NULL,"
                "download_speed=0,job_id=?,updated_at=? WHERE id=?",
                (job_id, utcnow(), download_id),
            )
        if row.get("gid"):
            self._discard_gid(row["gid"], active=False)
        return self.get(download_id)

    def clear_history(self, download_id: str) -> None:
        with self.db.transaction() as conn:
            row = conn.execute("SELECT status FROM downloads WHERE id=? FOR UPDATE", (download_id,)).fetchone()
            if not row:
                raise KeyError(download_id)
            if row["status"] not in {"completed", "failed", "cancelled"}:
                raise ValueError("只能清理已结束的任务记录")
            conn.execute("UPDATE downloads SET history_hidden=TRUE WHERE id=?", (download_id,))

    def delete(self, download_id: str) -> None:
        row = self._row(download_id)
        if row.get("job_id") and row["status"] in {"queued", "downloading", "paused", "transferring"}:
            try:
                self.jobs.request_cancel(row["job_id"])
            except (KeyError, ValueError):
                pass
        if row.get("gid"):
            self._discard_gid(
                row["gid"],
                active=row["status"] in {"queued", "downloading", "paused"},
            )
        shutil.rmtree(Path(row["staging_path"]), ignore_errors=True)
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM downloads WHERE id=?", (download_id,))
            conn.execute("DELETE FROM settings WHERE key=?", (self.proxy.key(download_id),))

    def close(self) -> None:
        with self._lock:
            process = self._process
            self._process = None
        if process and process.poll() is None:
            try:
                self._rpc("aria2.shutdown", [])
                process.wait(timeout=5)
            except (RuntimeError, httpx.HTTPError, subprocess.TimeoutExpired):
                process.terminate()
