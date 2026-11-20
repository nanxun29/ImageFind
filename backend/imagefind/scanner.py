from __future__ import annotations

import asyncio
import json
import uuid

from .collections import apply_video_tags, assign_videos
from .database import Database, utcnow
from .jobs import JobQueue
from .media_types import content_type, media_type
from .metadata import ensure_inferred_metadata
from .openlist_native import OpenListNativeService
from .sources import SourceService, WebDavConnector


class ScanSafetyError(RuntimeError):
    """A complete listing would unexpectedly hide much of an existing library."""


class Scanner:
    def __init__(
        self,
        db: Database,
        sources: SourceService,
        jobs: JobQueue,
        vectors,
        openlist_native: OpenListNativeService | None = None,
    ):
        self.db = db
        self.sources = sources
        self.jobs = jobs
        self.vectors = vectors
        self.openlist_native = openlist_native

    def _scan_batch(self, source_id: str, scan_id: str, items: list, changed_ids: list[str]) -> None:
        """Apply one bounded discovery batch in a single PostgreSQL transaction."""

        # Native records describe encrypted physical objects separately from
        # their logical WebDAV paths. Keep their fingerprint algorithm stable
        # across explicit refreshes and later discovery scans.
        verified_hashes = {}
        if self.openlist_native and items:
            with self.db.read() as conn:
                native_rows = conn.execute(
                    "SELECT * FROM videos WHERE source_id=? AND storage_backend='openlist_native' "
                    f"AND source_key IN ({','.join('?' for _ in items)})",
                    [source_id, *(item.key for item in items)],
                ).fetchall()
            native = {row["source_key"]: dict(row) for row in native_rows}
            normalized = []
            for item in items:
                record = native.get(item.key)
                if record:
                    try:
                        verified = self.openlist_native.verified_content_item(source_id, record)
                        if verified:
                            item = verified
                            verified_hashes[item.key] = (item.fingerprint, record["content_sha256"])
                        else:
                            item = self.openlist_native.catalog_item(
                                source_id,
                                item.key,
                                {
                                    "external_target_path": record["physical_path"],
                                    "external_size_bytes": record["physical_size_bytes"],
                                    "size_bytes": record["size_bytes"],
                                    "content_sha256": record["content_sha256"],
                                },
                                invalidate_remote=False,
                                location=record["location"],
                            )
                    except (KeyError, OSError, RuntimeError):
                        pass  # A changed object must invalidate its old hash.
                normalized.append(item)
            items = normalized
        with self.db.transaction() as conn:
            for item in items:
                guard = conn.execute(
                    "SELECT 1 FROM ingest_guards WHERE source_id=? AND target_key=?",
                    (source_id, item.key),
                ).fetchone()
                if guard:
                    conn.execute(
                        "UPDATE videos SET seen_scan_id=? WHERE source_id=? AND source_key=?",
                        (scan_id, source_id, item.key),
                    )
                    continue
                tombstone = conn.execute(
                    "SELECT 1 FROM video_tombstones WHERE source_id=? AND source_key=?",
                    (source_id, item.key),
                ).fetchone()
                if tombstone:
                    conn.execute(
                        "UPDATE videos SET available=0,status='offline',updated_at=? "
                        "WHERE source_id=? AND source_key=?",
                        (utcnow(), source_id, item.key),
                    )
                    continue
                existing = conn.execute(
                    "SELECT id,fingerprint,indexed_fingerprint,available,status,error FROM videos "
                    "WHERE source_id=? AND source_key=?",
                    (source_id, item.key),
                ).fetchone()
                now = utcnow()
                if existing:
                    video_id = existing["id"]
                    status = existing["status"]
                    if not existing["available"] or status == "offline":
                        status = (
                            ("partial" if existing["error"] else "indexed")
                            if existing["indexed_fingerprint"] == item.fingerprint
                            else "pending"
                        )
                    conn.execute(
                        "UPDATE videos SET display_name=?,location=?,size_bytes=?,modified_at=?,etag=?,"
                        "fingerprint=?,available=1,status=?,seen_scan_id=?,updated_at=? WHERE id=?",
                        (
                            item.display_name,
                            item.location,
                            item.size_bytes,
                            item.modified_at,
                            item.etag,
                            item.fingerprint,
                            status,
                            scan_id,
                            now,
                            video_id,
                        ),
                    )
                    if existing["indexed_fingerprint"] != item.fingerprint:
                        changed_ids.append(video_id)
                else:
                    video_id = str(uuid.uuid4())
                    conn.execute(
                        "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,"
                        "modified_at,etag,fingerprint,seen_scan_id,created_at,updated_at) "
                        "VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
                        (
                            video_id,
                            source_id,
                            item.key,
                            item.display_name,
                            item.location,
                            item.size_bytes,
                            item.modified_at,
                            item.etag,
                            item.fingerprint,
                            scan_id,
                            now,
                            now,
                        ),
                    )
                    changed_ids.append(video_id)
                if item.key in verified_hashes:
                    fingerprint, digest = verified_hashes[item.key]
                    conn.execute(
                        "UPDATE videos SET content_fingerprint=? WHERE id=? AND content_sha256=? AND fingerprint=?",
                        (fingerprint, video_id, digest, fingerprint),
                    )
                conn.execute("UPDATE videos SET media_type=?,mime_type=? WHERE id=?",
                             (media_type(item.display_name), content_type(item.display_name), video_id))
                if media_type(item.display_name) == "video":
                    ensure_inferred_metadata(conn, video_id, item.display_name)

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.scan, job_id, payload["source_id"])

    async def handle_refresh(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(
            self.refresh_path,
            job_id,
            payload["source_id"],
            payload["key"],
            payload.get("upload_id"),
            payload.get("restored_native"),
            payload.get("transfer_destination"),
            payload.get("transfer_registration_id"),
        )

    @staticmethod
    def _native_refresh_record(upload_row, restored_native: dict | None) -> dict | None:
        if upload_row and upload_row["storage_backend"] == "openlist_native" and upload_row["external_target_path"]:
            return dict(upload_row)
        if not isinstance(restored_native, dict):
            return None
        physical_path = str(restored_native.get("physical_path") or "")
        physical_size = int(restored_native.get("physical_size_bytes") or 0)
        logical_size = int(restored_native.get("logical_size_bytes") or 0)
        if not physical_path or physical_size <= 0 or logical_size < 0:
            return None
        return {
            "storage_backend": "openlist_native",
            "external_target_path": physical_path,
            "external_size_bytes": physical_size,
            "size_bytes": logical_size,
            "content_sha256": "",
        }

    def refresh_path(
        self,
        job_id: str,
        source_id: str,
        key: str,
        upload_id: str | None = None,
        restored_native: dict | None = None,
        transfer_destination: dict | None = None,
        transfer_registration_id: str | None = None,
    ) -> None:
        connector: WebDavConnector | None = None
        upload_row = None
        if upload_id:
            with self.db.read() as conn:
                upload_row = conn.execute(
                    "SELECT title,collection_id,collection_parent_id,tag_ids_json,content_sha256,deduplicated,"
                    "storage_backend,external_staged_path,external_target_path,external_size_bytes,size_bytes "
                    "FROM uploads WHERE id=?",
                    (upload_id,),
                ).fetchone()
        native_catalog_record = (
            self._native_refresh_record(upload_row, restored_native) if self.openlist_native else None
        )
        native_catalog = bool(
            self.openlist_native and native_catalog_record and native_catalog_record["external_target_path"]
        )
        try:
            if native_catalog:
                item = self.openlist_native.catalog_item(source_id, key, native_catalog_record)
            else:
                connector = self.sources.connector(source_id)
                item = connector.item(key)
            now = utcnow()
            with self.db.transaction() as conn:
                if not transfer_registration_id and transfer_destination:
                    registration = conn.execute(
                        "SELECT id FROM direct_transfer_records WHERE source_id=? AND target_key=? "
                        "AND payload_json::jsonb->>'job_id'=?",
                        (source_id, item.key, job_id),
                    ).fetchone()
                    if registration:
                        transfer_registration_id = registration["id"]
                        transfer_destination = None
                if transfer_registration_id:
                    conn.execute(
                        "SELECT id FROM direct_transfer_records WHERE id=? FOR UPDATE",
                        (transfer_registration_id,),
                    )
                upload = upload_row
                # refresh_path is only used after an explicit user operation
                # such as upload/restore/move, so it deliberately revives the
                # path if the user reintroduced a previously removed file.
                conn.execute(
                    "DELETE FROM video_tombstones WHERE source_id=? AND source_key=?",
                    (source_id, item.key),
                )
                existing = conn.execute(
                    "SELECT id,indexed_fingerprint,status FROM videos WHERE source_id=? AND source_key=?",
                    (source_id, item.key),
                ).fetchone()
                if existing:
                    video_id = existing["id"]
                    preserve_index = bool(
                        upload and upload["deduplicated"] and existing["indexed_fingerprint"] == item.fingerprint
                    )
                    uploaded_fingerprint = item.fingerprint if upload and upload["content_sha256"] else None
                    conn.execute(
                        "UPDATE videos SET display_name=?,location=?,size_bytes=?,modified_at=?,etag=?,fingerprint=?,"
                        "available=1,status=?,content_sha256=coalesce(?,content_sha256),"
                        "content_fingerprint=coalesce(?,content_fingerprint),storage_backend=?,physical_path=?,"
                        "physical_size_bytes=?,updated_at=? "
                        "WHERE id=?",
                        (
                            item.display_name,
                            item.location,
                            item.size_bytes,
                            item.modified_at,
                            item.etag,
                            item.fingerprint,
                            existing["status"] if preserve_index else "pending",
                            upload["content_sha256"] if upload else None,
                            uploaded_fingerprint,
                            "openlist_native" if native_catalog else "legacy_webdav",
                            native_catalog_record["external_target_path"] if native_catalog else item.key,
                            int(native_catalog_record["external_size_bytes"] or item.size_bytes)
                            if native_catalog
                            else None,
                            now,
                            video_id,
                        ),
                    )
                else:
                    video_id = str(uuid.uuid4())
                    conn.execute(
                        "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,modified_at,etag,"
                        "fingerprint,status,content_sha256,content_fingerprint,storage_backend,physical_path,"
                        "physical_size_bytes,created_at,updated_at) "
                        "VALUES(?,?,?,?,?,?,?,?,?,'pending',?,?,?,?,?,?,?)",
                        (
                            video_id,
                            source_id,
                            item.key,
                            item.display_name,
                            item.location,
                            item.size_bytes,
                            item.modified_at,
                            item.etag,
                            item.fingerprint,
                            upload["content_sha256"] if upload else None,
                            item.fingerprint if upload and upload["content_sha256"] else None,
                            "openlist_native" if native_catalog else "legacy_webdav",
                            native_catalog_record["external_target_path"] if native_catalog else item.key,
                            int(native_catalog_record["external_size_bytes"] or item.size_bytes)
                            if native_catalog
                            else None,
                            now,
                            now,
                        ),
                    )
                if transfer_registration_id:
                    from .transfer_catalog import apply_registration_destination

                    apply_registration_destination(conn, transfer_registration_id, video_id)
                if transfer_destination and transfer_destination.get("detach_all"):
                    assign_videos(conn, None, [video_id])
                if transfer_destination and transfer_destination.get("collection_id"):
                    from .transfer_catalog import validate_destination

                    try:
                        validate_destination(
                            conn, transfer_destination["collection_id"], transfer_destination.get("parent_id")
                        )
                    except (ValueError, LookupError):
                        pass
                    else:
                        assign_videos(
                            conn,
                            transfer_destination["collection_id"],
                            [video_id],
                            parent_id=transfer_destination.get("parent_id"),
                            append=True,
                            move_existing=True,
                        )
                conn.execute("UPDATE videos SET media_type=?,mime_type=? WHERE id=?",
                             (media_type(item.display_name), content_type(item.display_name), video_id))
                if media_type(item.display_name) == "video":
                    ensure_inferred_metadata(conn, video_id, item.display_name)
                if not (existing and preserve_index):
                    self.jobs.enqueue(
                        "index_video",
                        {"video_id": video_id},
                        dedupe_key=f"index:{video_id}",
                        connection=conn,
                    )
                if upload_id:
                    title = str(upload["title"] or "").strip() if upload else ""
                    if title and not (upload and upload["deduplicated"]):
                        conn.execute(
                            "INSERT INTO video_metadata(video_id,title,updated_at) VALUES(?,?,?) "
                            "ON CONFLICT(video_id) DO UPDATE SET title=excluded.title,updated_at=excluded.updated_at",
                            (video_id, title, now),
                        )
                    warning = ""
                    if upload and upload["collection_id"]:
                        if conn.execute("SELECT 1 FROM collections WHERE id=?", (upload["collection_id"],)).fetchone():
                            assign_videos(
                                conn,
                                str(upload["collection_id"]),
                                [video_id],
                                append=bool(upload["deduplicated"]),
                                parent_id=(
                                    str(upload["collection_parent_id"]) if upload["collection_parent_id"] else None
                                ),
                            )
                        else:
                            warning = "；所选合集已不存在"
                    if upload:
                        try:
                            selected_tags = list(dict.fromkeys(json.loads(upload["tag_ids_json"] or "[]")))
                        except (TypeError, json.JSONDecodeError):
                            selected_tags = []
                        if selected_tags:
                            placeholders = ",".join("?" for _ in selected_tags)
                            existing_tags = [
                                str(row["id"])
                                for row in conn.execute(
                                    f"SELECT id FROM tags WHERE id IN ({placeholders})", selected_tags
                                ).fetchall()
                            ]
                            apply_video_tags(conn, [video_id], existing_tags, append=bool(upload["deduplicated"]))
                            if len(existing_tags) != len(selected_tags):
                                warning += "；部分所选分类已不存在"
                    conn.execute(
                        "UPDATE uploads SET status='completed',phase='ai_queued',progress=1,error=NULL,"
                        "failure_stage=NULL,external_state=CASE WHEN storage_backend='openlist_native' THEN 2 "
                        "ELSE external_state END,external_progress=CASE WHEN storage_backend='openlist_native' "
                        "THEN 1 ELSE external_progress END,external_status=CASE WHEN storage_backend='openlist_native' "
                        "THEN 'completed' ELSE external_status END,external_error=NULL,external_task_id=NULL,"
                        "message=?,updated_at=?,video_id=? "
                        "WHERE id=?",
                        (f"上传完成，AI 识别已独立排队{warning}", now, video_id, upload_id),
                    )
                    conn.execute("DELETE FROM ingest_guards WHERE upload_id=?", (upload_id,))
            self.jobs.update(job_id, 1, "文件已加入媒体库，视频资料解析已排队")
            if upload_id and upload_row:
                upload_data = dict(upload_row)
                try:
                    if upload_data.get("storage_backend") == "openlist_native" and self.openlist_native:
                        self.openlist_native.cleanup(source_id, upload_id, upload_data.get("external_staged_path"))
                    with self.db.transaction() as conn:
                        row = conn.execute("SELECT temp_path FROM uploads WHERE id=?", (upload_id,)).fetchone()
                        if row:
                            from pathlib import Path

                            Path(row["temp_path"]).unlink(missing_ok=True)
                        conn.execute(
                            "UPDATE uploads SET recovery_state='released',recovery_mode=NULL,updated_at=? WHERE id=?",
                            (utcnow(), upload_id),
                        )
                except OSError:
                    # Cataloging is already committed. Keep the recovery state
                    # visible so an administrator can explicitly discard it.
                    pass
        except Exception as exc:
            if upload_id:
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE uploads SET status='failed',failure_stage='catalog',error=?,"
                        "message='文件已写入，但加入媒体库失败，可重试',updated_at=? WHERE id=?",
                        (str(exc)[:4000], utcnow(), upload_id),
                    )
            raise
        finally:
            if isinstance(connector, WebDavConnector):
                connector.close()

    def scan(self, job_id: str, source_id: str) -> None:
        scan_id = str(uuid.uuid4())
        connector = None
        discovered = 0
        changed_ids: list[str] = []

        def flush_batch(batch: list) -> None:
            previous_count = len(changed_ids)
            self._scan_batch(source_id, scan_id, batch, changed_ids)
            # Discovery batches commit independently. Schedule their work even
            # if a later directory fails or the final removal guard fires.
            for video_id in changed_ids[previous_count:]:
                self.jobs.enqueue("index_video", {"video_id": video_id}, dedupe_key=f"index:{video_id}")
            batch.clear()

        try:
            with self.db.transaction() as conn:
                baseline = conn.execute(
                    "SELECT id,available FROM videos WHERE source_id=? AND status<>'deleting' "
                    "AND NOT EXISTS(SELECT 1 FROM video_tombstones t "
                    "WHERE t.source_id=videos.source_id AND t.source_key=videos.source_key) "
                    "AND NOT EXISTS(SELECT 1 FROM ingest_guards ig "
                    "WHERE ig.source_id=videos.source_id AND ig.target_key=videos.source_key)",
                    (source_id,),
                ).fetchall()
                original_online = {row["id"] for row in baseline if row["available"]}
                conn.execute(
                    "UPDATE sources SET status='scanning',last_error=NULL,updated_at=? WHERE id=?",
                    (utcnow(), source_id),
                )
            connector = self.sources.connector(source_id)
            batch: list = []
            for item in connector.items():
                discovered += 1
                if discovered == 1 or discovered % 20 == 0:
                    self.jobs.checkpoint(job_id, f"已发现 {discovered} 个视频")
                batch.append(item)
                if len(batch) >= 100:
                    flush_batch(batch)
                if discovered % 20 == 0:
                    self.jobs.update(job_id, min(0.9, discovered / (discovered + 100)), f"已发现 {discovered} 个视频")
            if batch:
                flush_batch(batch)
            with self.db.transaction() as conn:
                removed = conn.execute(
                    "SELECT id FROM videos WHERE source_id=? AND available=1 AND "
                    "(seen_scan_id IS NULL OR seen_scan_id<>?) AND NOT EXISTS("
                    "SELECT 1 FROM ingest_guards ig WHERE ig.source_id=videos.source_id "
                    "AND ig.target_key=videos.source_key)",
                    (source_id, scan_id),
                ).fetchall()
                missing_online = sum(row["id"] in original_online for row in removed)
                if (discovered == 0 and baseline) or (
                    missing_online >= 10 and missing_online * 100 >= len(original_online) * 20
                ):
                    raise ScanSafetyError(
                        "扫描结果异常，已保留原有资源："
                        f"已有资源 {len(baseline)} 个，扫描前在线 {len(original_online)} 个，"
                        f"本次发现 {discovered} 个，拟离线 {len(removed)} 个。"
                        "请检查数据源、网盘及加密连接；确认实际删除时请使用资源删除功能。"
                    )
                conn.execute(
                    "UPDATE videos SET available=0,status='offline',updated_at=? WHERE source_id=? "
                    "AND (seen_scan_id IS NULL OR seen_scan_id<>?) AND NOT EXISTS("
                    "SELECT 1 FROM ingest_guards ig WHERE ig.source_id=videos.source_id "
                    "AND ig.target_key=videos.source_key)",
                    (utcnow(), source_id, scan_id),
                )
                conn.execute(
                    "UPDATE sources SET status='idle',last_scan_at=?,updated_at=? WHERE id=?",
                    (utcnow(), utcnow(), source_id),
                )
            for row in removed:
                self.vectors.delete_video(row["id"])
            self.jobs.update(job_id, 1, f"扫描完成：{discovered} 个视频，{len(changed_ids)} 个待解析")
        except Exception as exc:
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE sources SET status='error',last_error=?,updated_at=? WHERE id=?",
                    (str(exc)[:2000], utcnow(), source_id),
                )
            raise
        finally:
            if isinstance(connector, WebDavConnector):
                connector.close()
