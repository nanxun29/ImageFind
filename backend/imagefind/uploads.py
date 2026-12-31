from __future__ import annotations

import asyncio
import contextlib
import hashlib
import json
import math
import os
import shutil
import threading
import time
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path

from .collections import apply_video_tags, assign_videos, validate_tag_ids
from .config import Settings
from .database import Database, DatabaseTransientError, utcnow
from .jobs import JobCancelled, JobQueue, JobRetry
from .openlist_native import OpenListNativeService, normalize_task_state
from .remote import PermanentTransferError, crypt_safe_key, safe_relative_path
from .sources import MEDIA_EXTENSIONS
from .storage import StorageService, TransferCancelled
from .transfer_metrics import TransferRates, public_metrics
from .upload_layout import upload_directory

UPLOAD_PROGRESS_INTERVAL_SECONDS = 1
UPLOAD_PROGRESS_INTERVAL_BYTES = 256 * 1024**2
UPLOAD_PHASE_LABELS = {
    "receiving": "正在接收浏览器上传",
    "queued": "等待上传通道",
    "encrypting": "正在本地加密",
    "local_processing": "正在本地处理",
    "external_copying": "正在复制到云盘",
    "external_verifying": "正在校验云盘对象",
    "cataloging": "正在加入媒体库",
    "ai_queued": "已加入媒体库，AI 已排队",
    "completed": "上传完成",
    "failed": "上传失败",
    "cancelled": "已取消",
}


class ChunkConflict(ValueError):
    pass


class UploadService:
    def __init__(
        self,
        db: Database,
        settings: Settings,
        jobs: JobQueue,
        storage: StorageService,
        openlist_native: OpenListNativeService | None = None,
    ):
        self._rates = TransferRates()
        self.db = db
        self.settings = settings
        self.jobs = jobs
        self.storage = storage
        self.openlist_native = openlist_native
        self._locks_guard = threading.Lock()
        # ID reservation holds a DB connection while storage checks use another.
        # Queue creators before taking a connection, never inside the pool.
        self._creation_guard = threading.Lock()
        self._locks: dict[str, threading.Lock] = {}
        self._progress_guard = threading.Lock()
        self._progress_state: dict[str, tuple[float, int]] = {}
        self._list_cache_lock = threading.Lock()
        self._list_cache: list[dict] = []
        self._page_cache: dict[tuple[int, int, str, str, str], dict] = {}
        self.storage_usage = None

    def _lock(self, upload_id: str) -> threading.Lock:
        with self._locks_guard:
            return self._locks.setdefault(upload_id, threading.Lock())

    def _get(self, upload_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute("SELECT * FROM uploads WHERE id=?", (upload_id,)).fetchone()
        if not row:
            raise KeyError(upload_id)
        return self._decode(dict(row))

    @staticmethod
    def _decode(item: dict) -> dict:
        item["received_chunks"] = json.loads(item.pop("received_json"))
        item["tag_ids"] = json.loads(item.pop("tag_ids_json", "[]") or "[]")
        item["content_sha256_verified"] = bool(item.get("content_sha256_verified", False))
        return item

    def _cover_urls(self, conn, items: list[dict]) -> dict[str, str]:
        """一次查询取回这批上传对应影片的首帧封面（与视频列表同一范式）。"""

        video_ids = sorted({str(item["video_id"]) for item in items if item.get("video_id")})
        if not video_ids:
            return {}
        rows = conn.execute(
            "SELECT v.id AS video_id,vc.version,f.id AS frame_id FROM videos v "
            "LEFT JOIN video_covers vc ON vc.video_id=v.id "
            "LEFT JOIN LATERAL (SELECT id FROM frames WHERE video_id=v.id ORDER BY "
            "(id=v.auto_cover_frame_id) DESC NULLS LAST,timestamp_ms,id LIMIT 1) f ON "
            "TRUE "
            "WHERE v.id IN (" + ",".join("?" for _ in video_ids) + ")",
            video_ids,
        ).fetchall()
        return {
            str(row["video_id"]): (
                f"/api/v1/videos/{row['video_id']}/cover?v={row['version']}"
                if row["version"]
                else f"/api/v1/frames/{row['frame_id']}/thumbnail"
            )
            for row in rows
            if row["version"] or row["frame_id"]
        }

    def _attach_covers(self, items: list[dict]) -> list[dict]:
        """给上传条目补 video_id 与 thumbnail_url；没有产出影片时两者为 None。"""

        with self.db.read() as conn:
            covers = self._cover_urls(conn, items)
            job_ids = [item["job_id"] for item in items if item.get("job_id") and item.get("status") == "transferring"]
            pauses = {}
            if job_ids:
                rows = conn.execute(
                    "SELECT id,pause_reason FROM jobs WHERE id IN (" + ",".join("?" for _ in job_ids) + ")",
                    tuple(job_ids),
                ).fetchall()
                pauses = {row["id"]: row["pause_reason"] for row in rows if row["pause_reason"]}
        for item in items:
            video_id = item.get("video_id")
            item["video_id"] = video_id
            item["thumbnail_url"] = covers.get(str(video_id)) if video_id else None
            if item.get("status") == "queued":
                governor = getattr(self.jobs, "governor", None)
                reason = governor.pressure_reason(lane="transfer") if governor else None
                retry_at = item.get("next_retry_at")
                item["waiting_reason"] = reason or ("等待自动重试" if retry_at else "等待上传转存通道")
                item["stage_label"] = "等待校验与转存"
                item["message"] = item["waiting_reason"]
                for step in item.get("stages", []):
                    if step.get("key") == "local_processing":
                        step["label"] = "等待校验"
            elif pauses.get(item.get("job_id")):
                item["waiting_reason"] = pauses[item["job_id"]]
                item["message"] = item["waiting_reason"]
                item["stage_label"] = "已暂停，等待继续"
        return items

    def _public_one(self, upload_id: str) -> dict:
        item = self._public(self._get(upload_id))
        self._attach_covers([item])
        return item

    @staticmethod
    def _public(item: dict) -> dict:
        result = dict(item)
        result.update(public_metrics(result, active=result["status"] in {"receiving", "transferring"}))
        status = result["status"]
        if status != "receiving" and result.get("transfer_phase") == "receiving":
            for field in (
                "transfer_phase",
                "transfer_done_bytes",
                "transfer_total_bytes",
                "transfer_speed",
                "transfer_sample_at",
            ):
                result.pop(field, None)
        recovery_state = str(result.get("recovery_state") or "")
        if status in {"failed", "cancelled"} and recovery_state in {"", "receiving"}:
            original = Path(str(result.get("temp_path") or "")).is_file()
            encrypted = bool(result.get("external_local_path") and Path(str(result["external_local_path"])).is_file())
            catalog = bool(result.get("failure_stage") == "catalog" and result.get("target_key"))
            recovery_state = "available" if original or encrypted else "catalog" if catalog else "missing"
            result["recovery_state"] = recovery_state
            result["recovery_mode"] = (
                "original" if original else "encrypted" if encrypted else "catalog" if catalog else None
            )
        result["deduplicated"] = bool(result.get("deduplicated", False))
        result["existing_path"] = result.get("target_key") if result["deduplicated"] else None
        result.pop("temp_path", None)
        result.pop("target_key", None)
        result.pop("webdav_path", None)
        result.pop("content_sha256_verified", None)
        result.pop("external_local_path", None)
        result.pop("external_source_path", None)
        result.pop("external_staged_path", None)
        result.pop("external_target_path", None)
        result.pop("external_state", None)
        result.pop("external_error", None)
        external_task_id = result.pop("external_task_id", None)
        result["external_task_ref"] = external_task_id[-8:] if external_task_id else None
        failure_stage = result.get("failure_stage")
        phase = result.get("phase") or status
        if phase == "indexing":
            phase = "cataloging"
        elif phase == "transferring":
            phase = "local_processing"
        elif status == "completed":
            phase = "ai_queued"
        result["stage"] = phase
        result["stage_label"] = UPLOAD_PHASE_LABELS.get(phase, "上传处理中")
        result["receive_progress"] = min(1, result.get("bytes_received", 0) / max(1, result.get("size_bytes", 1)))
        result["phase"] = phase
        external_status = (
            "completed"
            if status == "completed"
            else "failed"
            if status == "failed" and failure_stage in {"external", "commit"}
            else "verifying"
            if phase == "external_verifying"
            else "copying"
            if phase == "external_copying"
            else "queued"
        )
        result["external_status"] = external_status if result.get("storage_backend") == "openlist_native" else None
        terminal_state = "failed" if status == "failed" else "cancelled" if status == "cancelled" else None
        receive_done = status != "receiving"
        local_done = phase not in {"receiving", "queued", "encrypting", "local_processing"}
        remote_required = result.get("storage_backend") == "openlist_native"
        remote_done = (
            (not remote_required) or phase in {"cataloging", "ai_queued", "completed"} or status == "completed"
        )
        catalog_done = phase in {"ai_queued", "completed"} or status == "completed"

        def step_state(done: bool, active: bool) -> str:
            if terminal_state:
                return terminal_state
            return "completed" if done else "active" if active else "pending"

        result["stages"] = [
            {
                "key": "receiving",
                "state": step_state(receive_done, phase == "receiving"),
                "progress": result["receive_progress"],
                "label": "上传至 ImageFind",
            },
            {
                "key": "local_processing",
                "state": step_state(local_done, phase in {"encrypting", "local_processing"}),
                "progress": 1 if local_done else float(result.get("progress") or 0),
                "label": "本地校验与处理",
                "indeterminate": phase == "encrypting",
            },
            {
                "key": "remote",
                "state": step_state(remote_done, phase in {"external_copying", "external_verifying"}),
                "progress": 1 if remote_done else float(result.get("external_progress") or 0),
                "label": "云盘复制与校验" if remote_required else "写入媒体来源",
            },
            {
                "key": "cataloging",
                "state": step_state(catalog_done, phase == "cataloging"),
                "progress": 1 if catalog_done else 0,
                "label": "加入媒体库并排队 AI",
            },
        ]
        recovery_state = str(result.get("recovery_state") or "")
        result["can_cancel"] = status in {"receiving", "queued", "transferring"} and failure_stage != "commit"
        result["can_retry"] = status == "failed" and recovery_state in {"available", "catalog"}
        result["can_discard"] = status in {"failed", "cancelled", "completed"}
        result["requires_reupload"] = status == "failed" and recovery_state == "missing"
        result["cleanup_state"] = str(result.get("cleanup_state") or "idle")
        result["cleanup_error"] = result.get("cleanup_error")
        # 「取消并清理暂存」只对已结束且仍有恢复副本的任务有意义；已入库的任务不能再清。
        result["can_cleanup_staging"] = (
            status in {"failed", "cancelled"} and recovery_state != "missing" and failure_stage != "commit"
        )
        return result

    def list(self, limit: int = 100) -> list[dict]:
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT * FROM uploads ORDER BY created_at DESC,id DESC LIMIT ?",
                (min(max(limit, 1), 500),),
            ).fetchall()
        result = []
        for row in rows:
            item = self._decode(dict(row))
            result.append(self._public(item))
        self._attach_covers(result)
        with self._list_cache_lock:
            self._list_cache = [dict(item) for item in result]
        return result

    def cached_list(self, limit: int = 100) -> list[dict]:
        """Return the last completed task-list query during storage pressure."""

        bounded = min(max(limit, 1), 500)
        with self._list_cache_lock:
            return [dict(item) for item in self._list_cache[:bounded]]

    def get_public(self, upload_id: str) -> dict:
        """Return one task in the same shape as a list entry.

        Clients resuming a chunked upload need the exact ``received_chunks`` of
        one task.  Deriving that from the truncated task list used to be wrong
        once more than a page of history existed.
        """

        return self._public_one(upload_id)

    @staticmethod
    def _copy_page(value: dict) -> dict:
        return {
            **value,
            "items": [dict(item) for item in value.get("items", [])],
            "status_items": [dict(item) for item in value.get("status_items", [])],
        }

    def paginate(
        self,
        page: int = 1,
        page_size: int = 10,
        status: str = "all",
        source_id: str | None = None,
        query: str = "",
    ) -> dict:
        """Return one history page plus the small live-state set used by global UI."""

        page = max(1, page)
        page_size = min(max(page_size, 1), 50)
        status = status if status in {"all", "active", "failed", "completed", "cancelled"} else "all"
        clauses: list[str] = []
        params: list[object] = []
        status_values = {
            "active": ("receiving", "queued", "transferring", "indexing"),
            "failed": ("failed",),
            "completed": ("completed",),
            "cancelled": ("cancelled",),
        }.get(status)
        if status_values:
            clauses.append("status IN (" + ",".join("?" for _ in status_values) + ")")
            params.extend(status_values)
        if source_id:
            clauses.append("source_id=?")
            params.append(source_id)
        query = query.strip()[:200]
        if query:
            clauses.append("(filename ILIKE ? OR coalesce(title,'') ILIKE ?)")
            params.extend((f"%{query}%", f"%{query}%"))
        where = " WHERE " + " AND ".join(clauses) if clauses else ""
        with self.db.read() as conn:
            counts = conn.execute(
                "SELECT count(*) AS total,"
                "count(*) FILTER (WHERE status IN ('receiving','queued','transferring','indexing')) AS active_count,"
                "count(*) FILTER (WHERE status='failed') AS failed_count FROM uploads" + where,
                tuple(params),
            ).fetchone()
            total = int(counts["total"])
            pages = max(1, (total + page_size - 1) // page_size)
            page = min(page, pages)
            rows = conn.execute(
                "SELECT * FROM uploads" + where + " ORDER BY created_at DESC,id DESC LIMIT ? OFFSET ?",
                (*params, page_size, (page - 1) * page_size),
            ).fetchall()
            status_rows = conn.execute(
                "SELECT * FROM uploads "
                "WHERE status IN ('receiving','queued','transferring','indexing','failed') "
                "ORDER BY CASE status WHEN 'receiving' THEN 0 WHEN 'queued' THEN 1 "
                "WHEN 'transferring' THEN 2 WHEN 'indexing' THEN 3 ELSE 4 END,created_at DESC,id DESC LIMIT 200"
            ).fetchall()

        result = {
            "items": self._attach_covers([self._public(self._decode(dict(row))) for row in rows]),
            "status_items": self._attach_covers([self._public(self._decode(dict(row))) for row in status_rows]),
            "active_count": int(counts["active_count"]),
            "failed_count": int(counts["failed_count"]),
            "page": page,
            "page_size": page_size,
            "total": total,
            "pages": pages,
            # 让界面能直接说"可清理 N 条 · 约 X"，口径与定时清理完全一致。
            "purgeable": self.purgeable(),
        }
        with self._list_cache_lock:
            cache_key = (page, page_size, status, source_id or "", query)
            self._page_cache.pop(cache_key, None)
            self._page_cache[cache_key] = self._copy_page(result)
            while len(self._page_cache) > 16:
                self._page_cache.pop(next(iter(self._page_cache)))
        return result

    def cached_paginate(
        self,
        page: int = 1,
        page_size: int = 10,
        status: str = "all",
        source_id: str | None = None,
        query: str = "",
    ) -> dict:
        """Return the last matching page snapshot during database pressure."""

        page = max(1, page)
        page_size = min(max(page_size, 1), 50)
        with self._list_cache_lock:
            cached = self._page_cache.get((page, page_size, status, source_id or "", query.strip()[:200]))
            if cached is not None:
                return self._copy_page(cached)
        return {
            "items": [],
            "status_items": [],
            "active_count": 0,
            "failed_count": 0,
            "page": page,
            "page_size": page_size,
            "total": 0,
            "pages": 1,
        }

    def create(self, *args, client_task_id: str | None = None, **kwargs) -> dict:
        if not client_task_id:
            return self._create(*args, **kwargs)
        # Transaction-scoped advisory locks work across API processes, including
        # the response-lost retry window. The identifier is committed with the row.
        with self._creation_guard, self.db.transaction() as conn:
            lock_key = int.from_bytes(hashlib.sha256(client_task_id.encode()).digest()[:8], "big", signed=True)
            conn.execute("SELECT pg_advisory_xact_lock(?)", (lock_key,))
            row = conn.execute("SELECT id FROM uploads WHERE client_task_id=?", (client_task_id,)).fetchone()
            if row:
                upload = self._get(row["id"])
                if (upload["origin"] == "stream") != (kwargs.get("origin") == "stream"):
                    raise ValueError("客户端任务标识对应的上传模式不同")
                source_id = args[0] if args else kwargs.get("source_id")
                filename = args[2] if len(args) > 2 else kwargs.get("filename")
                size = args[3] if len(args) > 3 else kwargs.get("size_bytes")
                directory = args[1] if len(args) > 1 else kwargs.get("relative_path", "")
                if (upload["source_id"], upload["filename"], upload["size_bytes"], upload["relative_path"]) != (
                    source_id,
                    safe_relative_path(filename, allow_empty=False),
                    size,
                    safe_relative_path(directory),
                ):
                    raise ValueError("客户端任务标识已被不同文件使用")
                if kwargs.get("content_sha256") and upload.get("content_sha256") != kwargs["content_sha256"].lower():
                    raise ValueError("客户端任务标识对应的文件内容已变化")
                return self._public_one(row["id"])
            return self._create(*args, client_task_id=client_task_id, **kwargs)

    def _create(
        self,
        source_id: str,
        relative_path: str,
        filename: str,
        size_bytes: int,
        conflict: str = "rename",
        title: str | None = None,
        collection_id: str | None = None,
        collection_parent_id: str | None = None,
        tag_ids: list[str] | None = None,
        origin: str = "browser",
        staged_path: Path | None = None,
        content_sha256: str | None = None,
        webdav_path: str | None = None,
        content_sha256_verified: bool = False,
        client_task_id: str | None = None,
        preserve_structure: bool = False,
    ) -> dict:
        source = self.storage.require_writable(source_id)
        relative_path = safe_relative_path(relative_path)
        filename = safe_relative_path(filename, allow_empty=False)
        if "/" in filename or Path(filename).suffix.lower() not in MEDIA_EXTENSIONS:
            raise ValueError("只允许上传受支持的视频文件")
        if size_bytes <= 0:
            raise ValueError("文件大小必须大于 0")
        if conflict not in {"rename", "replace", "skip"}:
            raise ValueError("无效的冲突策略")
        title = (title.strip() or None) if title is not None else None
        if title and len(title) > 500:
            raise ValueError("视频标题不能超过 500 个字符")
        if origin not in {"browser", "webdav", "server", "stream"}:
            raise ValueError("无效的上传来源")
        webdav_path = safe_relative_path(webdav_path, allow_empty=False) if webdav_path else None
        if origin != "webdav" and webdav_path:
            raise ValueError("只有 WebDAV 上传可以记录虚拟路径")
        content_sha256 = (content_sha256 or "").strip().lower() or None
        if content_sha256 and (
            len(content_sha256) != 64 or any(value not in "0123456789abcdef" for value in content_sha256)
        ):
            raise ValueError("文件 SHA-256 格式无效")
        with self.db.read() as conn:
            if collection_id and not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
                raise ValueError("合集不存在")
            if collection_parent_id and not collection_id:
                raise ValueError("选择分组前必须先选择合集")
            if (
                collection_parent_id
                and not conn.execute(
                    "SELECT 1 FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
                    (collection_parent_id, collection_id),
                ).fetchone()
            ):
                raise ValueError("合集分组不存在")
            try:
                selected_tags = validate_tag_ids(conn, tag_ids or [])
            except KeyError as exc:
                raise ValueError("包含不存在的标签") from exc
        storage_backend = (
            "openlist_native"
            if source.get("config", {}).get("storage_backend") == "openlist_native"
            else "legacy_webdav"
        )
        encrypted_native = storage_backend == "openlist_native" and source.get("config", {}).get("mode") == "encrypted"
        if content_sha256:
            duplicate_key = self.storage.matching_content_key(
                source_id, relative_path, filename, size_bytes=size_bytes, content_sha256=content_sha256
            )
            if duplicate_key:
                upload_id = str(uuid.uuid4())
                timestamp = utcnow()
                with self.db.transaction() as conn:
                    video = conn.execute(
                        "SELECT id FROM videos WHERE source_id=? AND source_key=? AND available=1",
                        (source_id, duplicate_key),
                    ).fetchone()
                    if video:
                        conn.execute(
                            "INSERT INTO uploads(id,client_task_id,source_id,relative_path,filename,"
                            "title,collection_id,collection_parent_id,tag_ids_json,origin,size_bytes,"
                            "chunk_size,total_chunks,temp_path,conflict,content_sha256,status,phase,"
                            "progress,deduplicated,video_id,target_key,storage_backend,message,"
                            "created_at,updated_at,expires_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,"
                            "'completed','completed',1,1,?,?,?,'已存在，已跳过上传',?,?,?)",
                            (
                                upload_id,
                                client_task_id,
                                source_id,
                                relative_path,
                                filename,
                                title,
                                collection_id,
                                collection_parent_id,
                                json.dumps(selected_tags),
                                origin,
                                size_bytes,
                                self.settings.upload_chunk_mb * 1024**2,
                                0,
                                "",
                                conflict,
                                content_sha256,
                                video["id"],
                                duplicate_key,
                                storage_backend,
                                timestamp,
                                timestamp,
                                (datetime.now(UTC) + timedelta(days=self.settings.upload_incomplete_days)).isoformat(),
                            ),
                        )
                        if selected_tags:
                            apply_video_tags(conn, [video["id"]], selected_tags, append=True)
                        if collection_id:
                            assign_videos(
                                conn, collection_id, [video["id"]], parent_id=collection_parent_id, append=True
                            )
                if video:
                    return self._public_one(upload_id)
        quota = int(self.settings.upload_staging_gb * 1024**3)
        with self.db.read() as conn:
            active_uploads = conn.execute(
                "SELECT source_id,size_bytes,storage_backend FROM uploads "
                "WHERE status IN ('receiving','queued','transferring')"
            ).fetchall()
        source_cache = {source_id: source}
        reserved = 0
        for active in active_uploads:
            multiplier = 1
            if active["storage_backend"] == "openlist_native":
                active_source_id = str(active["source_id"])
                active_source = source_cache.get(active_source_id)
                if active_source is None:
                    try:
                        active_source = self.storage.sources.get(active_source_id)
                    except KeyError:
                        active_source = {}
                    source_cache[active_source_id] = active_source
                if active_source.get("config", {}).get("mode") == "encrypted":
                    multiplier = 2
            reserved += int(active["size_bytes"] or 0) * multiplier
        local_reservation = size_bytes * (2 if encrypted_native else 1)
        if local_reservation + reserved > quota:
            raise OSError("上传暂存配额不足")
        usage = shutil.disk_usage(self.settings.upload_staging_dir)
        reserve = int(self.settings.upload_reserve_gb * 1024**3)
        required_space = 0 if staged_path is not None else local_reservation
        if required_space + reserve > usage.free:
            raise OSError("NAS 可用空间不足，无法创建上传任务")
        if self.storage_usage is not None and source["kind"] == "webdav":
            capacity = self.storage_usage.capacity(source_id)
            if capacity.get("status") == "available":
                with self.db.read() as conn:
                    remote_reserved = int(
                        conn.execute(
                            "SELECT coalesce(sum(size_bytes),0) FROM uploads WHERE source_id=? "
                            "AND status IN ('receiving','queued','transferring','indexing')",
                            (source_id,),
                        ).fetchone()[0]
                        or 0
                    )
                if size_bytes + remote_reserved > int(capacity.get("available_bytes") or 0):
                    raise OSError("媒体来源远端可用空间不足")
        upload_id = str(uuid.uuid4())
        chunk_size = max(1024 * 1024, self.settings.upload_chunk_mb * 1024 * 1024)
        total_chunks = math.ceil(size_bytes / chunk_size)
        temp_path = self.settings.upload_staging_dir / f"{upload_id}.part"
        if staged_path is None:
            with temp_path.open("xb") as handle:
                handle.truncate(size_bytes)
        else:
            if not staged_path.is_file() or staged_path.stat().st_size != size_bytes:
                raise OSError("WebDAV 暂存文件大小不完整")
            os.replace(staged_path, temp_path)
        os.chmod(temp_path, 0o600)
        now = datetime.now(UTC)
        received = list(range(total_chunks)) if staged_path is not None else []
        bytes_received = size_bytes if staged_path is not None else 0
        try:

            def insert_upload(conn):
                conn.execute(
                    "INSERT INTO uploads(id,client_task_id,source_id,relative_path,filename,"
                    "title,collection_id,collection_parent_id,"
                    "tag_ids_json,origin,webdav_path,content_sha256_verified,"
                    "size_bytes,chunk_size,total_chunks,received_json,bytes_received,temp_path,conflict,content_sha256,"
                    "status,phase,storage_backend,storage_layout,progress,"
                    "message,created_at,updated_at,expires_at) "
                    "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,'receiving','receiving',?,?,?,?,?,?,?)",
                    (
                        upload_id,
                        client_task_id,
                        source_id,
                        relative_path,
                        filename,
                        title,
                        collection_id,
                        collection_parent_id,
                        json.dumps(selected_tags),
                        origin,
                        webdav_path,
                        int(content_sha256_verified),
                        size_bytes,
                        chunk_size,
                        total_chunks,
                        json.dumps(received),
                        bytes_received,
                        str(temp_path),
                        conflict,
                        content_sha256,
                        storage_backend,
                        "legacy" if origin == "webdav" or preserve_structure else "date_hash_v1",
                        1 if staged_path is not None else 0,
                        "WebDAV 文件已接收，等待转存" if staged_path is not None else "等待浏览器上传分块",
                        now.isoformat(),
                        now.isoformat(),
                        (now + timedelta(days=self.settings.upload_incomplete_days)).isoformat(),
                    ),
                )

            self.db.write_with_retry(insert_upload)
        except Exception:
            if staged_path is not None and temp_path.exists():
                os.replace(temp_path, staged_path)
            else:
                temp_path.unlink(missing_ok=True)
            raise
        return self._public_one(upload_id)

    def adopt_staged(
        self,
        source_id: str,
        relative_path: str,
        filename: str,
        staged_path: Path,
        *,
        collection_id: str | None,
        collection_parent_id: str | None = None,
        content_sha256: str | None = None,
        webdav_path: str | None = None,
        content_sha256_verified: bool = False,
    ) -> dict:
        item = self.create(
            source_id=source_id,
            relative_path=relative_path,
            filename=filename,
            size_bytes=staged_path.stat().st_size,
            conflict="rename",
            collection_id=collection_id,
            collection_parent_id=collection_parent_id,
            tag_ids=[],
            origin="webdav",
            staged_path=staged_path,
            content_sha256=content_sha256,
            webdav_path=webdav_path,
            content_sha256_verified=content_sha256_verified,
        )
        self.complete(item["id"])
        return self._public_one(item["id"])

    def matching_webdav_upload(
        self,
        source_id: str,
        webdav_path: str,
        *,
        size_bytes: int,
        content_sha256: str,
    ) -> dict | None:
        virtual = safe_relative_path(webdav_path, allow_empty=False)
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT id,status,content_sha256,created_at FROM uploads "
                "WHERE source_id=? AND origin='webdav' AND webdav_path=? AND size_bytes=? "
                "AND content_sha256=? AND (status IN ('queued','transferring','indexing','completed') "
                "OR (status='failed' AND failure_stage='catalog')) "
                "ORDER BY created_at DESC LIMIT 1",
                (source_id, virtual, size_bytes, content_sha256),
            ).fetchone()
        return dict(row) if row else None

    def update_title(self, upload_id: str, title: str | None) -> dict:
        return self.update_metadata(upload_id, {"title": title})

    def update_metadata(self, upload_id: str, values: dict) -> dict:
        updates: dict[str, object] = {}
        current_upload = self._get(upload_id)
        if "title" in values:
            title = values.get("title")
            title = (str(title).strip() or None) if title is not None else None
            if title and len(title) > 500:
                raise ValueError("视频标题不能超过 500 个字符")
            updates["title"] = title
        collection_id = values.get("collection_id") if "collection_id" in values else None
        if "collection_id" in values:
            if collection_id:
                with self.db.read() as conn:
                    if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
                        raise ValueError("合集不存在")
            updates["collection_id"] = collection_id or None
            if "collection_parent_id" not in values:
                updates["collection_parent_id"] = None
        if "collection_parent_id" in values:
            parent_id = values.get("collection_parent_id") or None
            target_collection = collection_id if "collection_id" in values else current_upload.get("collection_id")
            if parent_id:
                if not target_collection:
                    raise ValueError("选择分组前必须先选择合集")
                with self.db.read() as conn:
                    if not conn.execute(
                        "SELECT 1 FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
                        (parent_id, target_collection),
                    ).fetchone():
                        raise ValueError("合集分组不存在")
            updates["collection_parent_id"] = parent_id
        if "tag_ids" in values:
            with self.db.read() as conn:
                try:
                    updates["tag_ids_json"] = json.dumps(validate_tag_ids(conn, values.get("tag_ids") or []))
                except KeyError as exc:
                    raise ValueError("包含不存在的标签") from exc
        if not updates:
            return self._public_one(upload_id)
        with self._lock(upload_id):
            upload = current_upload
            if upload["status"] in {"completed", "cancelled"}:
                raise ValueError("该上传任务已结束，不能修改上传资料")
            with self.db.transaction() as conn:
                fields = ",".join(f"{name}=?" for name in updates)
                conn.execute(
                    f"UPDATE uploads SET {fields},updated_at=? WHERE id=?",
                    (*updates.values(), utcnow(), upload_id),
                )
        return self._public_one(upload_id)

    def receive_chunk(self, upload_id: str, index: int, data: bytes, digest: str | None = None) -> dict:
        with self._lock(upload_id), self.db.transaction() as conn:
            row = conn.execute("SELECT * FROM uploads WHERE id=? FOR UPDATE", (upload_id,)).fetchone()
            if not row:
                raise KeyError(upload_id)
            upload = self._decode(dict(row))
            if upload["origin"] == "stream" and not digest:
                raise ValueError("流式上传必须提供 X-Chunk-Sha256")
            if upload["status"] != "receiving":
                raise ValueError("上传任务不再接收分块")
            if index < 0 or index >= upload["total_chunks"]:
                raise ValueError("分块编号越界")
            expected = min(upload["chunk_size"], upload["size_bytes"] - index * upload["chunk_size"])
            if len(data) != expected:
                raise ValueError(f"分块大小错误，应为 {expected} 字节")
            actual_digest = hashlib.sha256(data).hexdigest()
            if digest and digest.lower() != actual_digest:
                raise ValueError("分块 SHA-256 校验失败")
            path = Path(upload["temp_path"])
            if index in upload["received_chunks"]:
                saved = conn.execute(
                    "SELECT sha256 FROM upload_chunk_digests WHERE upload_id=? AND chunk_index=?",
                    (upload_id, index),
                ).fetchone()
                if saved:
                    previous = saved[0]
                else:
                    with path.open("rb") as handle:
                        handle.seek(index * upload["chunk_size"])
                        legacy = hashlib.sha256()
                        remaining = expected
                        while remaining:
                            block = handle.read(min(remaining, 65536))
                            if not block:
                                raise ChunkConflict("暂存分块不完整")
                            legacy.update(block)
                            remaining -= len(block)
                        previous = legacy.hexdigest()
                    conn.execute("INSERT INTO upload_chunk_digests VALUES(?,?,?)", (upload_id, index, previous))
                if previous != actual_digest:
                    raise ChunkConflict("已确认的分块内容不同")
                return dict(
                    index=index, sha256=actual_digest, progress=upload["progress"], duplicate=True, persisted=True
                )
            with path.open("r+b") as handle:
                handle.seek(index * upload["chunk_size"])
                handle.write(data)
                handle.flush()
                os.fsync(handle.fileno())
            received = set(upload["received_chunks"])
            received.add(index)
            bytes_received = upload["bytes_received"] + len(data)
            progress = bytes_received / upload["size_bytes"]
            metrics = self._rates.sample(upload_id, "receiving", bytes_received, upload["size_bytes"])
            conn.execute("INSERT INTO upload_chunk_digests VALUES(?,?,?)", (upload_id, index, actual_digest))
            conn.execute("UPDATE uploads SET transfer_metrics_json=? WHERE id=?", (metrics, upload_id))
            conn.execute(
                "UPDATE uploads SET received_json=?,bytes_received=?,progress=?,message=?,updated_at=? WHERE id=?",
                (
                    json.dumps(sorted(received)),
                    bytes_received,
                    progress,
                    f"已接收 {len(received)}/{upload['total_chunks']} 个分块",
                    utcnow(),
                    upload_id,
                ),
            )
        return dict(index=index, sha256=actual_digest, progress=progress, persisted=True, duplicate=False)

    def expected_chunk_size(self, upload_id: str, index: int) -> int:
        upload = self._get(upload_id)
        if upload["status"] != "receiving":
            raise ValueError("上传任务不再接收分块")
        if index < 0 or index >= upload["total_chunks"]:
            raise ValueError("分块编号越界")
        return min(upload["chunk_size"], upload["size_bytes"] - index * upload["chunk_size"])

    def complete(self, upload_id: str, sha256: str | None = None) -> dict:
        with self._lock(upload_id):
            upload = self._get(upload_id)
            if sha256:
                sha256 = sha256.lower()
                if upload.get("content_sha256") not in (None, sha256):
                    raise ChunkConflict("整文件摘要冲突")
                if upload["status"] != "receiving" and not upload.get("content_sha256"):
                    raise ChunkConflict("任务已提交，无法追加摘要")
            if upload["status"] in {"queued", "transferring", "indexing", "completed"}:
                return {
                    "completed": True,
                    "job_id": upload.get("job_id"),
                    "deduplicated": bool(upload.get("deduplicated")),
                }
            if upload["status"] != "receiving":
                raise ValueError("上传任务状态不允许完成")
            missing = sorted(set(range(upload["total_chunks"])) - set(upload["received_chunks"]))
            if missing:
                return {"completed": False, "missing_chunks": missing}

            def queue_transfer(conn):
                current = conn.execute("SELECT status FROM uploads WHERE id=? FOR UPDATE", (upload_id,)).fetchone()
                if current[0] != "receiving":
                    raise ChunkConflict("任务状态已变化，请重新查询")
                if sha256:
                    conn.execute("UPDATE uploads SET content_sha256=? WHERE id=?", (sha256, upload_id))
                job_id = self.jobs.enqueue(
                    "transfer_upload",
                    {"upload_id": upload_id},
                    dedupe_key=f"upload:{upload_id}",
                    connection=conn,
                )
                conn.execute(
                    "UPDATE uploads SET status='queued',phase='queued',job_id=?,progress=0,message='等待上传转存通道',"
                    "error=NULL,failure_stage=NULL,updated_at=? "
                    "WHERE id=?",
                    (job_id, utcnow(), upload_id),
                )
                return job_id

            job_id = self.db.write_with_retry(queue_transfer)
        return {"completed": True, "job_id": job_id}

    def cancel(self, upload_id: str, *, purge_staging: bool = False) -> dict:
        """停止上传；``purge_staging`` 时连同暂存与恢复副本一起清理（保留任务记录）。

        旧调用方不传 ``purge_staging``，语义不变：只把任务标记为已取消，恢复副本仍
        保留到显式删除或保留期结束。新版界面传 ``purge_staging=True``，得到可查询的
        清理状态（``pending`` 表示在途写入还没退出，由维护清理收尾）。
        """

        with self._lock(upload_id):
            upload = self._get(upload_id)
            if upload["status"] in {"indexing", "completed"} or upload.get("failure_stage") == "commit":
                raise ValueError("文件已经写入目标媒体库，不能再取消上传")
            if upload["status"] != "cancelled":
                if upload.get("job_id") and upload["status"] in {"queued", "transferring"}:
                    try:
                        self.jobs.request_cancel(upload["job_id"])
                    except (KeyError, ValueError):
                        pass
                if upload.get("storage_backend") == "openlist_native" and self.openlist_native is not None:
                    try:
                        self.openlist_native.cancel(
                            upload["source_id"],
                            upload_id,
                            upload.get("external_task_id"),
                            upload.get("external_staged_path"),
                        )
                    except Exception:
                        # Cancellation remains authoritative locally. A later
                        # OpenList cleanup sweep can remove an unreachable stage.
                        pass
                with self.db.transaction() as conn:
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,))
                    conn.execute(
                        "UPDATE uploads SET status='cancelled',phase='cancelled',message='已取消',"
                        "updated_at=? WHERE id=?",
                        (utcnow(), upload_id),
                    )
                self._refresh_recovery_state(upload_id)
            self._drop_page_cache()
            if purge_staging:
                return self._cleanup_staging_locked(upload_id)
        if self.settings.upload_recovery_dir.resolve() != self.settings.upload_staging_dir.resolve():
            with contextlib.suppress(OSError, DatabaseTransientError):
                self.relocate_recovery(upload_id)
        return self._cleanup_status(upload_id)

    def cleanup_staging(self, upload_id: str) -> dict:
        """显式清理已取消/失败任务的暂存，供界面在失败后重试。"""

        with self._lock(upload_id):
            upload = self._get(upload_id)
            if upload["status"] not in {"failed", "cancelled"}:
                raise ValueError("只有已取消或失败的任务可以清理暂存")
            return self._cleanup_staging_locked(upload_id)

    def _cleanup_status(self, upload_id: str) -> dict:
        upload = self._get(upload_id)
        return {
            "id": upload_id,
            "status": upload["status"],
            "cleanup_state": str(upload.get("cleanup_state") or "idle"),
            "cleanup_error": upload.get("cleanup_error"),
        }

    def _set_cleanup(self, upload_id: str, state: str, error: str | None = None) -> None:
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET cleanup_state=?,cleanup_error=?,cleanup_updated_at=? WHERE id=?",
                (state, error, utcnow(), upload_id),
            )
        )

    def _has_active_job(self, upload: dict) -> bool:
        job_id = upload.get("job_id")
        if not job_id:
            return False
        with self.db.read() as conn:
            row = conn.execute("SELECT status FROM jobs WHERE id=?", (job_id,)).fetchone()
        return bool(row) and row["status"] in {"queued", "running"}

    def _cleanup_staging_locked(self, upload_id: str) -> dict:
        """在持有任务锁时删除暂存；调用方必须已确认任务已结束。"""

        upload = self._get(upload_id)
        if upload["status"] in {"receiving", "queued", "transferring", "indexing"}:
            raise ValueError("任务仍在执行，请先取消")
        if upload["status"] == "completed" or upload.get("failure_stage") == "commit":
            # 已入库：暂存是唯一回退副本，不能在取消流程里删除。
            self._set_cleanup(upload_id, "not_applicable")
            return self._cleanup_status(upload_id)
        if self._has_active_job(upload):
            # 在途写入/转存还没退出：等维护清理收尾，避免删掉正在写的文件。
            self._set_cleanup(upload_id, "pending")
            return self._cleanup_status(upload_id)
        return self._purge_staging_now(upload_id, upload)

    def _purge_staging_now(self, upload_id: str, upload: dict) -> dict:
        freed = 0
        try:
            if upload.get("storage_backend") == "openlist_native" and self.openlist_native is not None:
                self.openlist_native.cleanup(upload["source_id"], upload_id, upload.get("external_staged_path"))
            temp_path = str(upload.get("temp_path") or "")
            freed += self._unlink_recovery(temp_path)
            local_copy = str(upload.get("external_local_path") or "")
            if local_copy and local_copy != temp_path:
                freed += self._unlink_recovery(local_copy)
        except Exception as exc:  # 保留原因，界面据此给出重试入口
            self._set_cleanup(upload_id, "failed", str(exc) or "暂存清理失败")
            self._refresh_recovery_state(upload_id)
            return {**self._cleanup_status(upload_id), "freed_bytes": freed}
        self._set_cleanup(upload_id, "done")
        self._refresh_recovery_state(upload_id)
        return {**self._cleanup_status(upload_id), "freed_bytes": freed}

    def _refresh_recovery_state(self, upload_id: str) -> str:
        upload = self._get(upload_id)
        original = Path(upload["temp_path"]).is_file()
        encrypted = bool(upload.get("external_local_path") and Path(str(upload["external_local_path"])).is_file())
        catalog = bool(upload.get("failure_stage") == "catalog" and upload.get("target_key"))
        state = "available" if original or encrypted else "catalog" if catalog else "missing"
        mode = "original" if original else "encrypted" if encrypted else "catalog" if catalog else None
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET recovery_state=?,recovery_mode=?,updated_at=? WHERE id=?",
                (state, mode, utcnow(), upload_id),
            )
        )
        return state

    def discard(self, upload_id: str) -> None:
        """Explicitly delete a terminal task and all retained recovery copies."""
        with self._lock(upload_id):
            upload = self._get(upload_id)
            if upload["status"] not in {"failed", "cancelled", "completed"}:
                raise ValueError("任务仍在执行，请先取消")
            if upload.get("storage_backend") == "openlist_native" and self.openlist_native is not None:
                self.openlist_native.cleanup(upload["source_id"], upload_id, upload.get("external_staged_path"))
            # Preflight deduplication completes without creating a staging file.
            # Path("") is the current directory, which cannot be unlinked.
            if upload.get("temp_path"):
                Path(upload["temp_path"]).unlink(missing_ok=True)
            with self.db.transaction() as conn:
                conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,))
                conn.execute("DELETE FROM uploads WHERE id=?", (upload_id,))
            self._drop_page_cache()

    def retry(self, upload_id: str) -> str:
        upload = self._get(upload_id)
        if upload["status"] != "failed":
            raise ValueError("该上传任务不能重试")
        if self._refresh_recovery_state(upload_id) == "missing":
            raise ValueError("恢复副本不存在，请重新上传源文件")
        upload = self._get(upload_id)
        with self.db.transaction() as conn:
            row = conn.execute("SELECT status FROM uploads WHERE id=? FOR UPDATE", (upload_id,)).fetchone()
            if not row or row["status"] != "failed":
                raise ValueError("该上传任务不能重试")
            if upload.get("failure_stage") == "catalog" and upload.get("target_key"):
                job_id = self.jobs.enqueue(
                    "refresh_path",
                    {"source_id": upload["source_id"], "key": upload["target_key"], "upload_id": upload_id},
                    dedupe_key=f"refresh:{upload['source_id']}:{upload['target_key']}",
                    connection=conn,
                )
                conn.execute(
                    "UPDATE uploads SET status='indexing',phase='cataloging',error=NULL,failure_stage=NULL,"
                    "message='重新加入媒体库',job_id=?,updated_at=? WHERE id=?",
                    (job_id, utcnow(), upload_id),
                )
            else:
                staged_local = (
                    upload.get("external_local_path") if upload.get("storage_backend") == "openlist_native" else None
                )
                if not Path(upload["temp_path"]).is_file() and not (staged_local and Path(staged_local).is_file()):
                    raise ValueError("上传暂存文件不存在，无法重试")
                job_id = self.jobs.enqueue(
                    "transfer_upload",
                    {"upload_id": upload_id},
                    dedupe_key=f"upload:{upload_id}",
                    connection=conn,
                )
                conn.execute(
                    "UPDATE uploads SET status='queued',phase='queued',error=NULL,external_error=NULL,"
                    "failure_stage=NULL,external_task_id=CASE WHEN storage_backend='openlist_native' THEN NULL "
                    "ELSE external_task_id END,external_state=CASE WHEN storage_backend='openlist_native' THEN NULL "
                    "ELSE external_state END,external_progress=CASE WHEN storage_backend='openlist_native' THEN 0 "
                    "ELSE external_progress END,external_status=CASE WHEN storage_backend='openlist_native' THEN NULL "
                    "ELSE external_status END,external_started_at=CASE WHEN storage_backend='openlist_native' "
                    "THEN NULL ELSE external_started_at END,external_last_progress_at=CASE WHEN storage_backend="
                    "'openlist_native' THEN NULL ELSE external_last_progress_at END,external_attempts=CASE WHEN "
                    "storage_backend='openlist_native' THEN 0 ELSE external_attempts END,"
                    "message='等待上传转存通道',job_id=?,retry_count=0,next_retry_at=NULL,updated_at=? WHERE id=?",
                    (job_id, utcnow(), upload_id),
                )
        self._drop_page_cache()
        return job_id

    def _cancelled(self, upload_id: str) -> bool:
        with self.db.read() as conn:
            row = conn.execute("SELECT status FROM uploads WHERE id=?", (upload_id,)).fetchone()
        return not row or row["status"] == "cancelled"

    def _content_sha256(self, upload_id: str, job_id: str, path: Path, expected: str | None) -> str:
        digest = hashlib.sha256()
        total = path.stat().st_size
        read = 0
        last_update = 0.0
        with path.open("rb") as handle:
            while chunk := handle.read(8 * 1024 * 1024):
                if self._cancelled(upload_id):
                    raise JobCancelled("上传已取消")
                digest.update(chunk)
                read += len(chunk)
                now = time.monotonic()
                if now - last_update >= 2 or read == total:
                    self.jobs.checkpoint(job_id, persist=False)
                    value = read / total if total else 1

                    def persist_progress(conn, progress_value=value):
                        conn.execute(
                            "UPDATE uploads SET phase='local_processing',progress=?,message=?,updated_at=? WHERE id=?",
                            (progress_value, f"正在校验文件 {progress_value:.0%}", utcnow(), upload_id),
                        )
                        conn.execute(
                            "UPDATE jobs SET progress=?,message=?,heartbeat_at=? WHERE id=?",
                            (
                                progress_value * 0.04,
                                f"正在校验文件 {progress_value:.0%}",
                                utcnow(),
                                job_id,
                            ),
                        )

                    try:
                        self.db.write_with_retry(persist_progress, timeout_seconds=2)
                    except DatabaseTransientError:
                        # Progress is advisory; the next checkpoint retries.
                        pass
                    last_update = now
        actual = digest.hexdigest()
        if expected and actual != expected:
            raise ValueError("文件 SHA-256 校验失败")
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET content_sha256=?,content_sha256_verified=1,updated_at=? WHERE id=?",
                (actual, utcnow(), upload_id),
            )
        )
        return actual

    def _progress(self, upload_id: str, job_id: str, sent: int, total: int) -> None:
        now = time.monotonic()
        with self._progress_guard:
            previous_time, previous_bytes = self._progress_state.get(upload_id, (0.0, 0))
            if (
                sent < total
                and now - previous_time < UPLOAD_PROGRESS_INTERVAL_SECONDS
                and sent - previous_bytes < UPLOAD_PROGRESS_INTERVAL_BYTES
            ):
                return
            self._progress_state[upload_id] = (now, sent)
        value = sent / total if total else 1
        waiting_for_commit = sent >= total
        persisted_value = min(value, 0.99) if waiting_for_commit else value
        message = "数据已发送，等待目标库确认" if waiting_for_commit else f"传输到目标库 {value:.0%}"
        self.jobs.checkpoint(job_id, persist=False)

        metrics = self._rates.sample(upload_id, "transferring", sent, total)

        def persist_progress(conn):
            now_text = utcnow()
            conn.execute(
                "UPDATE uploads SET progress=?,transferred_bytes=?,message=?,updated_at=?,"
                "transfer_metrics_json=? WHERE id=?",
                (persisted_value, sent, message, now_text, metrics, upload_id),
            )
            conn.execute(
                "UPDATE jobs SET progress=?,message=?,heartbeat_at=? WHERE id=?",
                (0.04 + persisted_value * 0.91, message, now_text, job_id),
            )

        try:
            self.db.write_with_retry(persist_progress, timeout_seconds=2)
        except DatabaseTransientError:
            # Do not restart a multi-GB transfer solely because one UI
            # progress checkpoint conflicted.
            pass

    def _before_commit(self, upload_id: str, key: str) -> None:
        def commit_state(conn):
            changed = conn.execute(
                "UPDATE uploads SET target_key=?,failure_stage='commit',message='正在原子提交到目标媒体库',"
                "updated_at=? WHERE id=? AND status='transferring'",
                (key, utcnow(), upload_id),
            ).rowcount
            if changed:
                upload = conn.execute("SELECT source_id FROM uploads WHERE id=?", (upload_id,)).fetchone()
                conn.execute(
                    "INSERT INTO ingest_guards(source_id,target_key,upload_id,created_at) VALUES(?,?,?,?) "
                    "ON CONFLICT(source_id,target_key) DO UPDATE SET upload_id=excluded.upload_id,"
                    "created_at=excluded.created_at",
                    (upload["source_id"], key, upload_id, utcnow()),
                )
            return changed

        changed = self.db.write_with_retry(commit_state)
        if not changed:
            raise TransferCancelled("传输已取消")

    @staticmethod
    def _retryable_transfer_error(exc: Exception) -> bool:
        if isinstance(exc, (ConnectionError, TimeoutError, OSError, DatabaseTransientError)):
            return True
        message = str(exc).lower()
        return any(
            marker in message
            for marker in (
                "connection reset",
                "connection refused",
                "connection aborted",
                "timed out",
                "timeout",
                "temporarily unavailable",
                "serialization failure",
                "deadlock detected",
                "could not obtain lock",
                "http 408",
                "http 423",
                "http 429",
                "http 500",
                "http 502",
                "http 503",
                "http 504",
            )
        )

    def _queue_refresh(self, upload: dict, upload_id: str, key: str, *, deduplicated: bool) -> None:
        def write(conn):
            refresh_job_id = self.jobs.enqueue(
                "refresh_path",
                {"source_id": upload["source_id"], "key": key, "upload_id": upload_id},
                dedupe_key=f"refresh:{upload['source_id']}:{key}",
                connection=conn,
            )
            conn.execute(
                "UPDATE uploads SET status='indexing',phase='cataloging',progress=1,target_key=?,"
                "failure_stage=NULL,job_id=?,"
                "deduplicated=?,next_retry_at=NULL,resume_mode=?,message=?,updated_at=? WHERE id=?",
                (
                    key,
                    refresh_job_id,
                    int(deduplicated),
                    "deduplicated" if deduplicated else "restart",
                    "内容已存在，正在复用媒体记录" if deduplicated else "文件已写入，正在加入媒体库",
                    utcnow(),
                    upload_id,
                ),
            )

        self.db.write_with_retry(write)

    @staticmethod
    def _external_progress(value: object) -> float:
        try:
            progress = float(value or 0)
        except (TypeError, ValueError):
            return 0
        if progress > 1:
            progress /= 100
        return min(1, max(0, progress))

    @staticmethod
    def _external_age(value: object) -> float | None:
        if not value:
            return None
        try:
            stamp = datetime.fromisoformat(str(value))
            if stamp.tzinfo is None:
                stamp = stamp.replace(tzinfo=UTC)
            return max(0.0, (datetime.now(UTC) - stamp).total_seconds())
        except (TypeError, ValueError):
            return None

    def _native_retry(self, upload: dict, error: Exception | str) -> None:
        attempts = int(upload.get("retry_count") or 0) + 1
        permanent = isinstance(error, (PermanentTransferError, PermissionError, ValueError))
        error = str(error)[:1000] or type(error).__name__
        local_path = upload.get("external_local_path") or upload.get("temp_path")
        retryable = bool(local_path and Path(local_path).is_file()) and attempts < 6 and not permanent
        if not retryable:
            self.db.write_with_retry(
                lambda conn: conn.execute(
                    "UPDATE uploads SET status='failed',phase='failed',failure_stage='external',"
                    "retry_count=?,next_retry_at=NULL,error=?,external_error=?,message=?,updated_at=? WHERE id=?",
                    (attempts, error, error, f"转存失败：{error}；修复后可重试", utcnow(), upload["id"]),
                )
            )
            raise RuntimeError(error)
        delay = (5, 15, 60, 300, 900)[min(max(0, attempts - 1), 4)]
        next_retry = datetime.now(UTC) + timedelta(seconds=delay)
        task_id = upload.get("external_task_id")
        if task_id and self.openlist_native is not None:
            try:
                self.openlist_native.client(upload["source_id"]).cancel_copy_task(task_id)
            except Exception:
                pass
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET status='queued',phase='queued',failure_stage='external',"
                "external_task_id=NULL,external_state=NULL,external_progress=0,external_error=?,error=?,"
                "retry_count=?,next_retry_at=?,message=?,updated_at=? WHERE id=?",
                (
                    error,
                    error,
                    attempts,
                    next_retry.isoformat(),
                    f"转存失败：{error}；{delay} 秒后自动重试（{attempts}/6）",
                    utcnow(),
                    upload["id"],
                ),
            )
        )
        raise JobRetry(f"OpenList 复制中断，{delay} 秒后自动重试", delay)

    def _destination_directory(self, upload: dict, content_sha256: str) -> str:
        if upload.get("storage_layout") != "date_hash_v1":
            return upload["relative_path"]
        directory = upload.get("target_directory") or upload_directory(
            upload["relative_path"], upload["created_at"], content_sha256
        )
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET target_directory=coalesce(target_directory,?) WHERE id=?", (directory, upload["id"])
            )
        )
        upload["target_directory"] = directory
        return directory

    def _transfer_openlist_native(self, job_id: str, upload: dict) -> None:
        if self.openlist_native is None:
            raise RuntimeError("OpenList 原生传输服务不可用")
        upload_id = upload["id"]
        if upload["status"] == "cancelled":
            raise JobCancelled("上传已取消")
        try:
            target_key = upload.get("target_key")
            # Older packages persisted an overlong name before encryption failed.
            # Re-resolve only before any external side effect or commit checkpoint.
            if (
                target_key
                and not upload.get("external_source_path")
                and not upload.get("external_task_id")
                and upload.get("failure_stage") != "commit"
                and self.sources_mode(upload["source_id"]) == "encrypted"
                and crypt_safe_key(str(target_key)) != target_key
            ):
                target_key = None
            if not target_key:
                path = Path(upload["temp_path"])
                if not path.is_file():
                    raise FileNotFoundError("上传暂存文件不存在")
                content_verified = bool(upload.get("content_sha256_verified") and upload.get("content_sha256"))
                encrypted = self.sources_mode(upload["source_id"]) == "encrypted"
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='transferring',phase='queued',progress=0,error=NULL,"
                        "external_error=NULL,job_id=?,failure_stage=NULL,next_retry_at=NULL,message=?,updated_at=? "
                        "WHERE id=?",
                        (
                            job_id,
                            "文件已校验，准备 OpenList 后台复制" if content_verified else "开始校验文件",
                            utcnow(),
                            upload_id,
                        ),
                    )
                )
                content_sha256 = (
                    str(upload["content_sha256"])
                    if content_verified
                    else self._content_sha256(upload_id, job_id, path, upload.get("content_sha256"))
                )
                duplicate_key = self.storage.matching_content_key(
                    upload["source_id"],
                    upload["relative_path"],
                    upload["filename"],
                    size_bytes=upload["size_bytes"],
                    content_sha256=content_sha256,
                )
                if duplicate_key:
                    self._queue_refresh(upload, upload_id, duplicate_key, deduplicated=True)
                    path.unlink(missing_ok=True)
                    return
                target_key = self.storage.resolve_target_key(
                    upload["source_id"],
                    self._destination_directory(upload, content_sha256),
                    upload["filename"],
                    upload["conflict"],
                )
                if target_key is None:
                    self.db.write_with_retry(
                        lambda conn: conn.execute(
                            "UPDATE uploads SET status='completed',phase='completed',progress=1,"
                            "message='目标已存在，已按冲突策略跳过',updated_at=? WHERE id=?",
                            (utcnow(), upload_id),
                        )
                    )
                    path.unlink(missing_ok=True)
                    return
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET target_key=?,title=COALESCE(NULLIF(title,''),?),"
                        "phase=?,progress=0,message=?,updated_at=? WHERE id=?",
                        (
                            target_key,
                            Path(upload["filename"]).stem,
                            "encrypting" if encrypted else "queued",
                            "正在本地加密，完成后交给 OpenList" if encrypted else "准备 OpenList 本地中转文件",
                            utcnow(),
                            upload_id,
                        ),
                    )
                )
                upload = self._get(upload_id)

            if not upload.get("external_source_path"):
                path = Path(upload["temp_path"])
                paths = self.openlist_native.prepare(upload["source_id"], upload_id, str(target_key), path)
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='transferring',phase='external_copying',"
                        "storage_backend='openlist_native',"
                        "external_local_path=?,external_size_bytes=?,external_source_path=?,"
                        "external_staged_path=?,external_target_path=?,"
                        "message='本地中转已就绪，正在创建 OpenList 后台任务',updated_at=? WHERE id=?",
                        (
                            paths["local_path"],
                            paths["size_bytes"],
                            paths["source_path"],
                            paths["staged_path"],
                            paths["target_path"],
                            utcnow(),
                            upload_id,
                        ),
                    )
                )
                upload = self._get(upload_id)

            external_size = int(upload.get("external_size_bytes") or upload["size_bytes"])

            if upload.get("external_task_id"):
                task = self.openlist_native.task_info(upload["source_id"], upload["external_task_id"])
                if task is None:
                    # A completed task may disappear from OpenList's task
                    # history.  Prefer the promoted final object when a
                    # previous worker already moved it, otherwise require the
                    # staging object before treating it as complete.
                    target_ready = self.openlist_native.verify(
                        upload["source_id"], upload["external_target_path"], external_size
                    )
                    staged_ready = self.openlist_native.verify(
                        upload["source_id"], upload["external_staged_path"], external_size
                    )
                    if not target_ready and not staged_ready:
                        raise RuntimeError("OpenList 后台任务已不存在且暂存目标未完成")
                    state = 2
                    progress = 1.0
                    status_text = "done"
                else:
                    state = normalize_task_state(task.get("state"))
                    progress = self._external_progress(task.get("progress"))
                    status_text = str(task.get("status") or "")[:500]
                    if state in {4, 5, 6, 7}:
                        detail = str(task.get("error") or status_text or "任务失败")[:500]
                        raise RuntimeError(f"OpenList 后台复制任务失败：{detail}")
                    started_age = self._external_age(upload.get("external_started_at"))
                    progress_age = self._external_age(upload.get("external_last_progress_at"))
                    if started_age is not None and started_age > self.settings.openlist_copy_timeout_seconds:
                        raise RuntimeError("OpenList 后台复制超过 24 小时未完成")
                    previous_progress = self._external_progress(upload.get("external_progress"))
                    if (
                        state not in {2, 3, 4, 5, 6, 7}
                        and progress <= previous_progress + 1e-6
                        and progress_age is not None
                        and progress_age > self.settings.openlist_copy_stall_seconds
                    ):
                        raise RuntimeError("OpenList 后台复制长时间没有进度")
                now = utcnow()
                previous_progress = self._external_progress(upload.get("external_progress"))
                progress_changed = progress > previous_progress + 1e-6
                phase = "external_verifying" if state == 2 else "external_copying"
                # Provider only reports percentage; do not manufacture byte rates.
                metrics = json.dumps(
                    dict(
                        transfer_phase=phase,
                        transfer_done_bytes=None,
                        transfer_total_bytes=None,
                        transfer_speed=None,
                        transfer_sample_at=time.time(),
                    )
                )
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET transfer_metrics_json=? WHERE id=?", (metrics, upload_id)
                    )
                )
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='transferring',phase=?,external_state=?,external_progress=?,"
                        "external_status=?,external_last_progress_at=?,progress=?,message=?,updated_at=? WHERE id=?",
                        (
                            phase,
                            state,
                            progress,
                            status_text,
                            now if progress_changed else upload.get("external_last_progress_at") or now,
                            progress,
                            "OpenList 已完成，正在校验目标" if state == 2 else f"OpenList 云端复制 {progress:.0%}",
                            now,
                            upload_id,
                        ),
                    )
                )
                self.jobs.update(
                    job_id,
                    0.1 + progress * 0.75,
                    "OpenList 云端复制" if state != 2 else "校验 OpenList 目标",
                )
                if state != 2:
                    raise JobRetry("等待 OpenList 后台复制", 2 if progress else 5)
                upload = self._get(upload_id)

            if not upload.get("external_task_id") and upload.get("phase") != "external_verifying":
                task_id = self.openlist_native.submit(
                    upload["source_id"],
                    upload["external_source_path"],
                    upload["external_staged_path"],
                    external_size,
                )
                now = utcnow()
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='transferring',phase=?,external_task_id=?,external_state=?,"
                        "external_progress=0,external_status='queued',external_error=NULL,external_started_at=?,"
                        "external_last_progress_at=?,external_attempts=external_attempts+1,progress=0,"
                        "message=?,updated_at=? WHERE id=?",
                        (
                            "external_copying" if task_id else "external_verifying",
                            task_id or None,
                            0 if task_id else 2,
                            now,
                            now,
                            "OpenList 后台复制任务已创建" if task_id else "OpenList 已同步完成，正在校验",
                            now,
                            upload_id,
                        ),
                    )
                )
                if task_id:
                    raise JobRetry("等待 OpenList 后台复制", 2)
                upload = self._get(upload_id)

            staged_ready = self.openlist_native.verify(
                upload["source_id"], upload["external_staged_path"], external_size
            )
            final_ready = self.openlist_native.verify(
                upload["source_id"], upload["external_target_path"], external_size
            )
            if not staged_ready and int(upload.get("external_state") or -1) == 2 and final_ready:
                # Idempotent recovery for a process/DB interruption after the
                # OpenList move succeeded but before refresh_path was queued.
                self._before_commit(upload_id, str(target_key))
                self._queue_refresh(upload, upload_id, str(target_key), deduplicated=False)
                return
            if not staged_ready:
                raise RuntimeError("OpenList 暂存目标不存在或长度不一致")
            self._before_commit(upload_id, str(target_key))
            self.openlist_native.promote(
                upload["source_id"],
                upload_id,
                upload["external_staged_path"],
                upload["external_target_path"],
                external_size,
            )
            self._queue_refresh(upload, upload_id, str(target_key), deduplicated=False)
        except JobRetry:
            raise
        except (JobCancelled, TransferCancelled):
            self.openlist_native.cancel(
                upload["source_id"], upload_id, upload.get("external_task_id"), upload.get("external_staged_path")
            )
            self.db.write_with_retry(
                lambda conn: conn.execute(
                    "UPDATE uploads SET status='cancelled',phase='cancelled',message='已安全停止',"
                    "updated_at=? WHERE id=?",
                    (utcnow(), upload_id),
                )
            )
            raise JobCancelled("上传已取消") from None
        except Exception as exc:
            latest = self._get(upload_id)
            self._native_retry(latest, exc)

    def sources_mode(self, source_id: str) -> str:
        return str(self.storage.sources.get(source_id).get("config", {}).get("mode") or "direct")

    def transfer(self, job_id: str, upload_id: str) -> None:
        upload = self._get(upload_id)
        if upload["status"] == "cancelled":
            raise JobCancelled("上传已取消")
        if upload["status"] in {"completed", "indexing"}:
            return
        path = Path(upload["temp_path"])
        # Calculate/verify before claiming content. Never trust a supplied digest.
        if path.is_file() and not upload.get("content_sha256_verified"):
            try:
                digest = self._content_sha256(upload_id, job_id, path, upload.get("content_sha256"))
            except (JobCancelled, DatabaseTransientError):
                raise
            except Exception as exc:
                failure_message = str(exc)
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='failed',phase='failed',error=?,"
                        "failure_stage='transfer',updated_at=? WHERE id=?",
                        (failure_message, utcnow(), upload_id),
                    )
                )
                raise
            upload["content_sha256"] = digest
            upload["content_sha256_verified"] = True
        else:
            digest = upload.get("content_sha256")
        if digest:
            with self.db.transaction() as conn:
                conn.execute(
                    "INSERT INTO upload_content_claims(source_id,size_bytes,sha256,upload_id) "
                    "VALUES(?,?,?,?) ON CONFLICT DO NOTHING",
                    (upload["source_id"], upload["size_bytes"], digest, upload_id),
                )
                claim = conn.execute(
                    "SELECT c.upload_id,u.status FROM upload_content_claims c JOIN uploads u ON "
                    "u.id=c.upload_id WHERE c.source_id=? AND c.size_bytes=? AND c.sha256=? FOR "
                    "UPDATE",
                    (upload["source_id"], upload["size_bytes"], digest),
                ).fetchone()
                if claim["upload_id"] != upload_id:
                    if claim["status"] in {"receiving", "queued", "transferring", "indexing"}:
                        raise JobRetry("相同内容正在入库，等待核验已有文件", 3)
                    conn.execute(
                        "UPDATE upload_content_claims SET upload_id=? WHERE source_id=? AND size_bytes=? AND sha256=?",
                        (upload_id, upload["source_id"], upload["size_bytes"], digest),
                    )
        try:
            if upload.get("storage_backend") == "openlist_native" and upload.get("external_source_path"):
                self._restore_native_staging(upload)
            self._transfer(job_id, upload_id, upload)
        finally:
            if self.settings.upload_recovery_dir.resolve() != self.settings.upload_staging_dir.resolve():
                # Recovery relocation must never replace the original transfer
                # error or its retry compensation if the DB is unavailable.
                with contextlib.suppress(OSError, DatabaseTransientError):
                    self.relocate_recovery(upload_id)

    def _restore_native_staging(self, upload: dict) -> None:
        """A retained encrypted copy must return to OpenList's mounted path."""
        value = upload.get("external_local_path")
        if not value or not Path(value).is_file():
            return
        configuration = self.openlist_native.configuration(self.storage.sources.get(upload["source_id"]))
        remote = str(upload["external_source_path"]).strip("/")
        prefix = configuration.source_path.strip("/")
        if prefix:
            if not remote.startswith(prefix + "/"):
                raise ValueError("OpenList 中转路径已变化，请检查来源配置")
            remote = remote[len(prefix) + 1 :]
        relative = safe_relative_path(remote, allow_empty=False)
        if relative.split("/")[0] != upload["id"]:
            raise ValueError("OpenList 恢复副本与上传任务不一致")
        destination = configuration.local_staging_path / relative
        source = Path(value)
        if source.resolve() == destination.resolve():
            return
        destination.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(source, destination)
        with source.open("rb") as before, destination.open("rb") as after:
            if hashlib.file_digest(before, "sha256").digest() != hashlib.file_digest(after, "sha256").digest():
                raise OSError("OpenList 恢复副本校验失败")
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET external_local_path=? WHERE id=?", (str(destination), upload["id"])
            )
        )
        upload["external_local_path"] = str(destination)

    def relocate_recovery(self, upload_id: str) -> None:
        with self._lock(upload_id):
            upload = self._get(upload_id)
            if upload["status"] not in {"failed", "cancelled"}:
                return
            if self._has_active_job(upload):
                return
            root = self.settings.upload_recovery_dir.resolve()
            relocated = {}
            for column in ("temp_path", "external_local_path"):
                value = upload.get(column)
                if not value:
                    continue
                source = Path(value)
                if not source.is_file() or source.resolve().is_relative_to(root):
                    continue
                destination = relocated.get(value)
                if destination is None:
                    destination = root / f"{upload_id}-{column}{source.suffix}"
                    root.mkdir(parents=True, exist_ok=True)
                    part = destination.with_name(destination.name + ".recovery-part")
                    shutil.copy2(source, part)
                    with source.open("rb") as before, part.open("rb") as after:
                        if (
                            hashlib.file_digest(before, "sha256").digest()
                            != hashlib.file_digest(after, "sha256").digest()
                        ):
                            raise OSError("恢复副本复制不完整")
                    part.replace(destination)
                    relocated[value] = destination
                self.db.write_with_retry(
                    lambda conn, column=column, destination=destination, value=value: conn.execute(
                        f"UPDATE uploads SET {column}=? WHERE id=? AND {column}=?", (str(destination), upload_id, value)
                    )
                )
                with self.db.read() as conn:
                    shared = conn.execute(
                        "SELECT 1 FROM uploads WHERE (temp_path=? OR external_local_path=?) UNION "
                        "ALL SELECT 1 FROM webdav_staging WHERE temp_path=? LIMIT 1",
                        (value, value, value),
                    ).fetchone()
                if not shared:
                    source.unlink()

    def _transfer(self, job_id: str, upload_id: str, upload: dict) -> None:
        if upload.get("storage_backend") == "openlist_native":
            self._transfer_openlist_native(job_id, upload)
            return
        if upload["status"] == "cancelled":
            raise JobCancelled("上传已取消")
        path = Path(upload["temp_path"])
        if not path.is_file():
            raise FileNotFoundError("上传暂存文件不存在")
        content_verified = bool(upload.get("content_sha256_verified") and upload.get("content_sha256"))
        self.db.write_with_retry(
            lambda conn: conn.execute(
                "UPDATE uploads SET transfer_metrics_json='{}',status='transferring',"
                "phase='transferring',progress=0,error=NULL,job_id=?,"
                "failure_stage=NULL,next_retry_at=NULL,message=?,updated_at=? WHERE id=?",
                (
                    job_id,
                    "文件已在接收时校验，开始传输" if content_verified else "开始校验文件",
                    utcnow(),
                    upload_id,
                ),
            )
        )
        committed_key: str | None = None
        try:
            content_sha256 = (
                str(upload["content_sha256"])
                if content_verified
                else self._content_sha256(
                    upload_id,
                    job_id,
                    path,
                    upload.get("content_sha256"),
                )
            )
            duplicate_key = self.storage.matching_content_key(
                upload["source_id"],
                upload["relative_path"],
                upload["filename"],
                size_bytes=upload["size_bytes"],
                content_sha256=content_sha256,
            )
            if duplicate_key:
                self._queue_refresh(upload, upload_id, duplicate_key, deduplicated=True)
                path.unlink(missing_ok=True)
                return
            key = self.storage.write_file(
                upload["source_id"],
                self._destination_directory(upload, content_sha256),
                upload["filename"],
                path,
                conflict=upload["conflict"],
                progress=lambda sent, total: self._progress(upload_id, job_id, sent, total),
                cancelled=lambda: self._cancelled(upload_id),
                consume_source=True,
                operation_id=upload_id,
                content_sha256=content_sha256,
                before_commit=lambda key: self._before_commit(upload_id, key),
            )
            if key is None:
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE uploads SET status='completed',phase='completed',progress=1,failure_stage=NULL,"
                        "message='目标已存在，已按冲突策略跳过',updated_at=? WHERE id=?",
                        (utcnow(), upload_id),
                    )
                )
                path.unlink(missing_ok=True)
                return
            committed_key = key
            self._queue_refresh(upload, upload_id, key, deduplicated=False)
            path.unlink(missing_ok=True)
        except TransferCancelled:
            path.unlink(missing_ok=True)
            self.db.write_with_retry(
                lambda conn: (
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,)),
                    conn.execute(
                        "UPDATE uploads SET status='cancelled',phase='cancelled',message='已取消',"
                        "updated_at=? WHERE id=?",
                        (utcnow(), upload_id),
                    ),
                )
            )
            raise JobCancelled("上传已取消") from None
        except JobCancelled:
            path.unlink(missing_ok=True)
            self.db.write_with_retry(
                lambda conn: (
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,)),
                    conn.execute(
                        "UPDATE uploads SET status='cancelled',phase='cancelled',failure_stage=NULL,"
                        "message='已安全停止',updated_at=? "
                        "WHERE id=?",
                        (utcnow(), upload_id),
                    ),
                )
            )
            raise
        except Exception as exc:
            expires = datetime.now(UTC) + timedelta(hours=self.settings.upload_failed_hours)
            error = str(exc)[:4000]
            # Do not perform another best-effort read while unwinding a
            # database lock.  The upload snapshot was read at the beginning
            # of this attempt and already contains the persisted retry count.
            # A second locked read used to escape this handler, leaving the
            # job failed while the domain row remained ``transferring``.
            current = upload
            if (
                not committed_key
                and path.is_file()
                and current.get("retry_count", 0) < 4
                and self._retryable_transfer_error(exc)
            ):
                retry_count = int(current.get("retry_count", 0)) + 1
                delay = (2, 5, 15, 30)[retry_count - 1]
                next_retry = datetime.now(UTC) + timedelta(seconds=delay)
                self.db.write_with_retry(
                    lambda conn: (
                        conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,)),
                        conn.execute(
                            "UPDATE uploads SET status='queued',phase='queued',retry_count=?,next_retry_at=?,error=?,"
                            "message=?,failure_stage='transfer',resume_mode='restart',updated_at=? WHERE id=?",
                            (
                                retry_count,
                                next_retry.isoformat(),
                                error,
                                f"传输中断，{delay} 秒后自动重试（{retry_count}/4）",
                                utcnow(),
                                upload_id,
                            ),
                        ),
                    )
                )
                raise JobRetry(f"传输中断，{delay} 秒后自动重试", delay) from exc

            def fail(conn):
                if committed_key:
                    conn.execute(
                        "UPDATE uploads SET status='failed',phase='failed',target_key=?,error=?,"
                        "message='文件已写入，但加入媒体库失败，可重新入库',failure_stage='catalog',"
                        "expires_at=?,updated_at=? WHERE id=?",
                        (
                            committed_key,
                            error,
                            expires.isoformat(),
                            utcnow(),
                            upload_id,
                        ),
                    )
                else:
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,))
                    conn.execute(
                        "UPDATE uploads SET status='failed',phase='failed',error=?,message='传输失败，可重试',"
                        "failure_stage='transfer',expires_at=?,updated_at=? WHERE id=?",
                        (error, expires.isoformat(), utcnow(), upload_id),
                    )

            self.db.write_with_retry(fail)
            self._refresh_recovery_state(upload_id)
            raise
        finally:
            with self._progress_guard:
                self._progress_state.pop(upload_id, None)

    def recover_pending(self) -> int:
        """Reconnect orphaned upload domain rows to runnable jobs.

        This method is safe to call both during startup and periodically.  An
        upload whose matching job is still queued/running is left untouched;
        only missing or terminal jobs are replaced.  The commit checkpoint is
        the exception because a destination MOVE may have completed just
        before the old worker disappeared and must be reconciled atomically.
        """

        with self.db.read() as conn:
            rows = [
                dict(row)
                for row in conn.execute(
                    "SELECT * FROM uploads WHERE status IN ('queued','transferring','indexing')"
                ).fetchall()
            ]
            job_ids = [row["job_id"] for row in rows if row["job_id"]]
            job_states = {}
            if job_ids:
                job_states = {
                    row["id"]: dict(row)
                    for row in conn.execute(
                        "SELECT id,kind,status,lease_owner FROM jobs WHERE id IN ("
                        + ",".join("?" for _ in job_ids)
                        + ")",
                        job_ids,
                    ).fetchall()
                }
            refresh_jobs = [
                dict(row)
                for row in conn.execute(
                    "SELECT id,payload_json FROM jobs WHERE kind='refresh_path' AND status IN ('queued','running')"
                ).fetchall()
            ]
        recovered = 0
        for upload in rows:
            current_job = job_states.get(upload.get("job_id"))
            expected_kind = "refresh_path" if upload["status"] == "indexing" else "transfer_upload"
            active_job = bool(
                current_job and current_job["kind"] == expected_kind and current_job["status"] in {"queued", "running"}
            )
            current_worker = bool(
                current_job
                and current_job["status"] == "running"
                and str(current_job.get("lease_owner") or "").startswith(f"{self.jobs.owner}:")
            )
            commit_checkpoint = bool(
                upload["status"] == "transferring"
                and upload.get("failure_stage") == "commit"
                and upload.get("target_key")
            )
            if current_worker or (active_job and not commit_checkpoint):
                continue

            target_key = upload.get("target_key")
            if not target_key and upload["status"] == "indexing":
                for job in refresh_jobs:
                    try:
                        payload = json.loads(job["payload_json"])
                    except (TypeError, json.JSONDecodeError):
                        continue
                    if payload.get("upload_id") == upload["id"]:
                        target_key = payload.get("key")
                        break
            committed = upload["status"] == "indexing"
            if not committed and upload.get("failure_stage") == "commit" and target_key:
                try:
                    committed = self.storage.transfer_committed(
                        upload["source_id"],
                        target_key,
                        upload["id"],
                        Path(upload["temp_path"]),
                    )
                except Exception:
                    committed = False

            temp_path = Path(upload["temp_path"])
            external_local = upload.get("external_local_path")
            recoverable_native = bool(
                upload.get("storage_backend") == "openlist_native" and external_local and Path(external_local).is_file()
            )
            if not committed and not temp_path.is_file() and not recoverable_native:
                expires = datetime.now(UTC) + timedelta(hours=self.settings.upload_failed_hours)
                upload_id = upload["id"]
                expires_at = expires.isoformat()

                def mark_missing(conn, upload_id=upload_id, expires_at=expires_at):
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,))
                    conn.execute(
                        "UPDATE uploads SET status='failed',phase='failed',error='上传暂存文件不存在',"
                        "message='上传无法自动恢复，请重新上传',failure_stage='transfer',"
                        "expires_at=?,updated_at=? WHERE id=?",
                        (expires_at, utcnow(), upload_id),
                    )

                self.db.write_with_retry(mark_missing)
                recovered += 1
                continue

            def reconnect(
                conn,
                committed=committed,
                target_key=target_key,
                upload=upload,
                temp_path=temp_path,
            ):
                if committed and target_key:
                    # ``recover_stale`` has already requeued every lease owned
                    # by the previous process. If the destination commit won
                    # the crash race, retire that old transfer job before
                    # creating the catalog refresh; otherwise both lanes can
                    # run for the same upload after startup.
                    if upload.get("job_id"):
                        conn.execute(
                            "UPDATE jobs SET status='cancelled',cancel_requested=1,finished_at=?,"
                            "message='目标文件已提交，改为继续加入媒体库' "
                            "WHERE id=? AND kind='transfer_upload' AND status IN ('queued','running')",
                            (utcnow(), upload["job_id"]),
                        )
                    job_id = self.jobs.enqueue(
                        "refresh_path",
                        {"source_id": upload["source_id"], "key": target_key, "upload_id": upload["id"]},
                        dedupe_key=f"refresh:{upload['source_id']}:{target_key}",
                        connection=conn,
                    )
                    conn.execute(
                        "UPDATE uploads SET status='indexing',phase='cataloging',target_key=?,job_id=?,"
                        "failure_stage=NULL,"
                        "message='检测到任务中断，继续加入媒体库',updated_at=? WHERE id=?",
                        (target_key, job_id, utcnow(), upload["id"]),
                    )
                    temp_path.unlink(missing_ok=True)
                else:
                    job_id = self.jobs.enqueue(
                        "transfer_upload",
                        {"upload_id": upload["id"]},
                        dedupe_key=f"upload:{upload['id']}",
                        connection=conn,
                    )
                    conn.execute(
                        "UPDATE uploads SET status='queued',phase='queued',job_id=?,failure_stage=NULL,"
                        "message='检测到任务中断，等待继续传输',updated_at=? WHERE id=?",
                        (job_id, utcnow(), upload["id"]),
                    )

            self.db.write_with_retry(reconnect)
            recovered += 1
        return recovered

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.transfer, job_id, payload["upload_id"])

    def _unlink_recovery(self, temp_path: str | None) -> int:
        """删除一份恢复副本，返回真正释放的字节数。"""

        if not temp_path:
            return 0
        path = Path(str(temp_path))
        try:
            size = path.stat().st_size
        except OSError:
            return 0
        try:
            path.unlink(missing_ok=True)
        except OSError:
            return 0
        return int(size)

    def _drop_page_cache(self) -> None:
        with self._list_cache_lock:
            self._page_cache.clear()

    def clear_recovery(self, *, dry_run: bool = True) -> dict:
        """Release terminal tasks' managed files without deleting history or media.

        Lock the referencing rows together so retry cannot reopen a file while
        it is being removed. A shared path referenced by active work is retained.
        """
        terminal = {"completed", "failed", "cancelled"}
        result = {"matched": 0, "removed": 0, "freed_bytes": 0, "will_free_bytes": 0,
                  "skipped_active": 0, "errors": []}
        roots = [self.settings.upload_staging_dir.resolve(), self.settings.upload_recovery_dir.resolve()]
        with self.db.transaction() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("upload-recovery-cleanup",))
            rows = [dict(row) for row in conn.execute("SELECT * FROM uploads ORDER BY id FOR UPDATE").fetchall()]
            active_jobs = {row["id"] for row in conn.execute(
                "SELECT id FROM jobs WHERE status IN ('queued','running')"
            ).fetchall()}
            protected = set()
            for row in rows:
                if row["status"] not in terminal or row.get("job_id") in active_jobs:
                    for column in ("temp_path", "external_local_path"):
                        if row.get(column):
                            protected.add(Path(row[column]).resolve())
            seen = set()
            for row in rows:
                if row["status"] not in terminal:
                    continue
                if row.get("job_id") in active_jobs:
                    result["skipped_active"] += 1
                    continue
                paths = {Path(row[c]) for c in ("temp_path", "external_local_path") if row.get(c)}
                if not paths:
                    continue
                result["matched"] += 1
                failed = False
                for path in paths:
                    resolved = path.resolve()
                    if resolved in protected:
                        result["skipped_active"] += 1
                        failed = True
                        continue
                    if path.is_symlink() or not any(resolved.is_relative_to(root) for root in roots):
                        result["errors"].append({"id": row["id"], "error": "副本不在受管理暂存目录内，已保留"})
                        failed = True
                        continue
                    if resolved in seen:
                        continue
                    try:
                        size = path.stat().st_size if path.is_file() else 0
                        result["will_free_bytes"] += size
                        if not dry_run:
                            path.unlink(missing_ok=True)
                            result["freed_bytes"] += size
                        seen.add(resolved)
                    except OSError as exc:
                        result["errors"].append({"id": row["id"], "error": str(exc)})
                        failed = True
                if not dry_run and not failed:
                    conn.execute(
                        "UPDATE uploads SET temp_path='',external_local_path=NULL,"
                        "recovery_state=CASE WHEN failure_stage='catalog' AND target_key IS NOT NULL "
                        "THEN 'catalog' ELSE 'missing' END,"
                        "recovery_mode=CASE WHEN failure_stage='catalog' AND target_key IS NOT NULL "
                        "THEN 'catalog' ELSE NULL END,updated_at=? WHERE id=?", (utcnow(), row["id"])
                    )
                    result["removed"] += 1
        if not dry_run:
            self._drop_page_cache()
        return result

    def purge(
        self,
        *,
        scope: str = "terminal",
        older_than_days: int | None = None,
        include_recovery: bool = True,
        dry_run: bool = False,
    ) -> dict:
        """按范围清理上传记录；``include_recovery`` 时连保留的恢复副本一起删除。

        永不删除 receiving/queued/transferring/indexing 行，也不删除比 ``older_than_days`` 更新的行。
        dry_run 只预览：``upload_ids``（最多 50 条）与 ``will_free_bytes`` 交给界面做确认。
        """

        statuses = {
            "failed": ("failed",),
            "cancelled": ("cancelled",),
            "completed": ("completed",),
            "terminal": ("failed", "cancelled", "completed"),
        }.get(scope)
        if statuses is None:
            raise ValueError(f"未知的清理范围：{scope}")
        if older_than_days is not None and (
            isinstance(older_than_days, bool)
            or not isinstance(older_than_days, int)
            or not 0 <= older_than_days <= 3650
        ):
            raise ValueError("保留天数必须是 0–3650 之间的整数")
        placeholders = ",".join("?" for _ in statuses)
        clauses = [f"status IN ({placeholders})"]
        params: list[object] = list(statuses)
        # Zero explicitly means unlimited, even for timestamps ahead of this host.
        if older_than_days:
            cutoff = (datetime.now(UTC) - timedelta(days=older_than_days)).isoformat()
            clauses.append("coalesce(updated_at,created_at)<?")
            params.append(cutoff)
        with self.db.read() as conn:
            eligible = conn.execute(
                f"SELECT count(*) AS total FROM uploads WHERE status IN ({placeholders})",
                statuses,
            ).fetchone()["total"]
            rows = conn.execute(
                "SELECT id,status,temp_path FROM uploads WHERE " + " AND ".join(clauses),
                params,
            ).fetchall()
        will_free = 0
        if include_recovery:
            for row in rows:
                try:
                    will_free += Path(str(row["temp_path"])).stat().st_size
                except (OSError, TypeError):
                    continue
        ids = [row["id"] for row in rows]
        freed = 0
        removed = 0
        skipped_active = 0
        if not dry_run:
            for upload_id in ids:
                with self._lock(upload_id):
                    # Recheck under a row lock; a concurrent retry must not lose its files.
                    with self.db.transaction() as conn:
                        current = conn.execute(
                            "SELECT status,job_id FROM uploads WHERE id=? FOR UPDATE", (upload_id,)
                        ).fetchone()
                        if not current:
                            continue
                        active_job = (
                            conn.execute("SELECT status FROM jobs WHERE id=?", (current["job_id"],)).fetchone()
                            if current["job_id"]
                            else None
                        )
                        if current["status"] not in statuses or (
                            current["status"] != "completed"
                            and active_job
                            and active_job["status"] in {"queued", "running"}
                        ):
                            skipped_active += 1
                            continue
                        deleted = conn.execute(
                            "DELETE FROM uploads WHERE id=? AND " + " AND ".join(clauses) + " RETURNING temp_path",
                            [upload_id, *params],
                        ).fetchone()
                    if deleted:
                        removed += 1
                        if include_recovery:
                            freed += self._unlink_recovery(deleted["temp_path"])
            self._drop_page_cache()
        return {
            "matched": len(rows),
            "eligible_terminal_count": int(eligible),
            "skipped_recent": max(0, int(eligible) - len(rows)),
            "removed": removed,
            "skipped_active": skipped_active,
            "freed_bytes": freed,
            "will_free_bytes": int(will_free),
            **({"upload_ids": ids[:50]} if dry_run else {}),
        }

    def purgeable(self) -> dict:
        """当前保留策略下可清理的条数与可释放字节（/v1/uploads 的 purgeable 用它）。"""

        history_days = int(getattr(self.settings, "upload_history_days", 0) or 0)
        failed = 0
        cancelled = 0
        will_free = 0
        with self.db.read() as conn:
            rows: list = []
            if history_days > 0:
                cutoff = (datetime.now(UTC) - timedelta(days=history_days)).isoformat()
                rows = conn.execute(
                    "SELECT status,temp_path FROM uploads WHERE status IN ('failed','cancelled') "
                    "AND coalesce(updated_at,created_at)<?",
                    (cutoff,),
                ).fetchall()
            for row in rows:
                if row["status"] == "failed":
                    failed += 1
                else:
                    cancelled += 1
                try:
                    will_free += Path(str(row["temp_path"])).stat().st_size
                except (OSError, TypeError):
                    continue
            # completed 的清理窗口与 cleanup() 完全一致：只看 expires_at，不看 recovery_state。
            expiring = conn.execute(
                "SELECT temp_path FROM uploads WHERE status='completed' AND expires_at<?",
                (utcnow(),),
            ).fetchall()
            for row in expiring:
                try:
                    will_free += Path(str(row["temp_path"])).stat().st_size
                except (OSError, TypeError):
                    continue
        return {
            "failed": failed,
            "cancelled": cancelled,
            "completed": len(expiring),
            "will_free_bytes": int(will_free),
        }

    def cleanup(self) -> int:
        """定时清理。

        - 过期的 ``completed`` 行：**不再要求 recovery_state='released'**（线上 48 条 53 天前的
          记录卡在过期的 'receiving' 上，因此永远匹配不到）。
        - ``failed`` / ``cancelled`` 行超过 ``upload_history_days``：删除恢复副本与记录。
        - 保留原有的过期 ``webdav_staging`` 清理。
        """

        if self.settings.upload_recovery_dir.resolve() != self.settings.upload_staging_dir.resolve():
            with self.db.read() as conn:
                retained = conn.execute(
                    "SELECT id FROM uploads WHERE status IN ('failed','cancelled') AND cleanup_state<>'pending'"
                ).fetchall()
            for row in retained:
                with contextlib.suppress(OSError, DatabaseTransientError):
                    self.relocate_recovery(row["id"])
        now = utcnow()
        rows: list = []
        with self.db.read() as conn:
            rows = list(
                conn.execute(
                    "SELECT id,temp_path,external_local_path FROM uploads WHERE expires_at<? AND status='completed'",
                    (now,),
                ).fetchall()
            )
            history_days = int(getattr(self.settings, "upload_history_days", 0) or 0)
            if history_days > 0:
                history_cutoff = (datetime.now(UTC) - timedelta(days=history_days)).isoformat()
                rows += list(
                    conn.execute(
                        "SELECT id,temp_path,external_local_path FROM uploads WHERE status IN ('failed','cancelled') "
                        "AND coalesce(updated_at,created_at)<?",
                        (history_cutoff,),
                    ).fetchall()
                )
        removed = 0
        if rows:
            ids = [row["id"] for row in rows]
            doomed = set(ids)
            with self.db.read() as conn:
                retained_paths = {
                    str(Path(row[column]).resolve())
                    for row in conn.execute("SELECT id,temp_path,external_local_path FROM uploads").fetchall()
                    if row["id"] not in doomed
                    for column in ("temp_path", "external_local_path")
                    if row[column]
                }
                retained_paths.update(
                    str(Path(row["temp_path"]).resolve())
                    for row in conn.execute("SELECT temp_path FROM webdav_staging").fetchall()
                    if row["temp_path"]
                )
            for row in rows:
                for column in ("temp_path", "external_local_path"):
                    if row[column] and str(Path(row[column]).resolve()) not in retained_paths:
                        Path(row[column]).unlink(missing_ok=True)
            for start in range(0, len(ids), 200):
                chunk = ids[start : start + 200]
                marks = ",".join("?" for _ in chunk)
                with self.db.transaction() as conn:
                    removed += conn.execute(f"DELETE FROM uploads WHERE id IN ({marks})", chunk).rowcount
            self._drop_page_cache()
        cutoff = (datetime.now(UTC) - timedelta(days=self.settings.upload_incomplete_days)).isoformat()
        with self.db.transaction() as conn:
            staged = conn.execute("SELECT temp_path FROM webdav_staging WHERE updated_at<?", (cutoff,)).fetchall()
            for row in staged:
                Path(row["temp_path"]).unlink(missing_ok=True)
            removed += conn.execute("DELETE FROM webdav_staging WHERE updated_at<?", (cutoff,)).rowcount
        # 收尾「取消并清理暂存」里等待在途写入退出的记录：任务真正退出后才删除，
        # 因此不会删掉正在写入的文件，也不会提前宣称空间已释放。
        with self.db.read() as conn:
            pending = conn.execute(
                "SELECT id FROM uploads WHERE cleanup_state='pending' AND status IN ('failed','cancelled')"
            ).fetchall()
        for row in pending:
            try:
                with self._lock(row["id"]):
                    upload = self._get(row["id"])
                    if self._has_active_job(upload):
                        continue
                    self._purge_staging_now(row["id"], upload)
            except KeyError:
                continue
        return removed
