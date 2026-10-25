from __future__ import annotations

import contextlib
import logging
import threading
from pathlib import Path

from .database import Database, utcnow
from .vectors import normalize, pack_vector, unpack_vector

logger = logging.getLogger(__name__)


class VideoDeletionService:
    """Synchronously remove a video and all ImageFind-derived data.

    Moving a source object and updating SQLite cannot be one real transaction.
    The service therefore hides the video first and restores the source when a
    required index/database stage fails. Cache files are derived and are
    removed idempotently after the durable records have been committed.
    """

    def __init__(self, db: Database, jobs, storage, vectors, preview, settings, remote_cache=None):
        self.db = db
        self.jobs = jobs
        self.storage = storage
        self.vectors = vectors
        self.preview = preview
        self.settings = settings
        self.remote_cache = remote_cache
        self._lock = threading.RLock()

    @staticmethod
    def _centroid(blobs: list[bytes]) -> bytes | None:
        vectors = [unpack_vector(blob) for blob in blobs if blob]
        vectors = [vector for vector in vectors if vector]
        if not vectors:
            return None
        dimensions = len(vectors[0])
        compatible = [vector for vector in vectors if len(vector) == dimensions]
        if not compatible:
            return None
        return pack_vector(normalize([sum(vector[index] for vector in compatible) for index in range(dimensions)]))

    def _restore_after_failure(
        self,
        video_id: str,
        previous_status: str,
        trash_id: str | None,
        indexes_removed: bool,
        cancelled_job_ids: list[str] | None = None,
    ) -> None:
        if trash_id:
            try:
                self.storage.restore(trash_id)
            except Exception:
                logger.exception("unable to restore source after failed deletion for video %s", video_id)
        with self.db.transaction() as conn:
            conn.execute(
                "DELETE FROM video_tombstones WHERE source_id=(SELECT source_id FROM videos WHERE id=?) "
                "AND source_key=(SELECT source_key FROM videos WHERE id=?)",
                (video_id, video_id),
            )
            if indexes_removed:
                conn.execute(
                    "UPDATE videos SET available=1,status='pending',error='删除回滚后需要重新解析',"
                    "indexed_fingerprint=NULL,basic_fingerprint=NULL,visual_model_version=NULL,"
                    "ocr_model_version=NULL,faces_model_version=NULL,updated_at=? "
                    "WHERE id=?",
                    (utcnow(), video_id),
                )
            else:
                restored_status = "pending" if previous_status == "deleting" else previous_status
                conn.execute(
                    "UPDATE videos SET available=1,status=?,error=NULL,updated_at=? WHERE id=?",
                    (restored_status, utcnow(), video_id),
                )
        if indexes_removed:
            with contextlib.suppress(Exception):
                self.jobs.enqueue("index_video", {"video_id": video_id}, dedupe_key=f"index:{video_id}")
        if cancelled_job_ids:
            try:
                self.jobs.restore_cancelled(cancelled_job_ids)
            except Exception:
                logger.exception("unable to restore cancelled jobs after failed deletion for video %s", video_id)

    def recover_stale_deleting(self) -> int:
        with self.db.transaction() as conn:
            rows = conn.execute(
                "SELECT id,source_id,source_key,display_name FROM videos WHERE available=1 AND status='deleting'"
            ).fetchall()
            for row in rows:
                conn.execute(
                    "INSERT INTO video_tombstones("
                    "source_id,source_key,video_id,display_name,source_deleted,deleted_at) "
                    "VALUES(?,?,?,?,0,?) ON CONFLICT(source_id,source_key) DO UPDATE SET "
                    "video_id=excluded.video_id,display_name=excluded.display_name,deleted_at=excluded.deleted_at",
                    (row["source_id"], row["source_key"], row["id"], row["display_name"], utcnow()),
                )
            conn.execute(
                "UPDATE videos SET available=0,status='offline',"
                "error='删除任务未完成，请重新扫描媒体源确认源文件状态',updated_at=? "
                "WHERE available=1 AND status='deleting'",
                (utcnow(),),
            )
            return len(rows)

    def delete(
        self,
        video_id: str,
        *,
        delete_source: bool = True,
        expected_fingerprint: str | None = None,
        allow_deleting: bool = False,
        exclude_job_ids: set[str] | None = None,
    ) -> dict:
        with self._lock:
            with self.db.read() as conn:
                row = conn.execute(
                    "SELECT id,source_id,source_key,status,display_name,available,fingerprint FROM videos WHERE id=?",
                    (video_id,),
                ).fetchone()
            if row is None or (not row["available"] and not (allow_deleting and row["status"] == "deleting")):
                raise KeyError(video_id)

            item = dict(row)
            if expected_fingerprint is not None and item["fingerprint"] != expected_fingerprint:
                raise RuntimeError("视频内容已变化，请重新检查后再决定是否删除")
            if delete_source:
                self.storage.require_writable(item["source_id"])
            previous_status = str(item["status"] or "indexed")
            with self.db.transaction() as conn:
                changed = conn.execute(
                    "UPDATE videos SET available=0,status='deleting',error=NULL,updated_at=? "
                    "WHERE id=? AND (available=1 OR status='deleting') AND fingerprint=coalesce(?,fingerprint)",
                    (utcnow(), video_id, expected_fingerprint),
                ).rowcount
                if not changed:
                    raise RuntimeError("视频状态已变化，请刷新后重试")
                conn.execute(
                    "INSERT INTO video_tombstones("
                    "source_id,source_key,video_id,display_name,source_deleted,deleted_at) "
                    "VALUES(?,?,?,?,0,?) ON CONFLICT(source_id,source_key) DO UPDATE SET "
                    "video_id=excluded.video_id,display_name=excluded.display_name,"
                    "source_deleted=0,deleted_at=excluded.deleted_at",
                    (
                        item["source_id"],
                        item["source_key"],
                        video_id,
                        item["display_name"],
                        utcnow(),
                    ),
                )
            if not changed:
                raise RuntimeError("视频正在删除")
            trash_id: str | None = None
            indexes_removed = False
            cancelled_jobs: list[str] = []
            try:
                if delete_source:
                    trash_id = self.storage.trash(item["source_id"], item["source_key"])
                # Do not cancel work until the source object is durably in the
                # recoverable trash. A provider MOVE failure must leave the
                # original indexing job untouched.
                cancelled_jobs = self.jobs.cancel_for_video(
                    video_id,
                    exclude_job_ids=exclude_job_ids,
                )
                with self.db.read() as conn:
                    thumbnails = {
                        Path(path)
                        for record in conn.execute(
                            "SELECT thumbnail_path FROM frames WHERE video_id=? AND thumbnail_path IS NOT NULL "
                            "UNION SELECT thumbnail_path FROM faces WHERE video_id=? AND thumbnail_path IS NOT NULL "
                            "UNION SELECT path AS thumbnail_path FROM video_covers WHERE video_id=? AND "
                            "path IS NOT NULL",
                            (video_id, video_id, video_id),
                        ).fetchall()
                        if (path := record["thumbnail_path"])
                    }
                    person_ids = [
                        record["person_id"]
                        for record in conn.execute(
                            "SELECT DISTINCT person_id FROM faces WHERE video_id=?", (video_id,)
                        ).fetchall()
                    ]
                    people_updates: list[tuple[str, int, bytes | None, bool]] = []
                    for person_id in person_ids:
                        remaining_faces = conn.execute(
                            "SELECT vector_blob FROM faces WHERE person_id=? AND video_id<>?", (person_id, video_id)
                        ).fetchall()
                        person = conn.execute("SELECT is_named FROM people WHERE id=?", (person_id,)).fetchone()
                        blobs = [record["vector_blob"] for record in remaining_faces if record["vector_blob"]]
                        people_updates.append(
                            (
                                person_id,
                                len(remaining_faces),
                                self._centroid(blobs),
                                bool(person and person["is_named"]),
                            )
                        )

                self.vectors.delete_video(video_id)
                indexes_removed = True
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE video_tombstones SET source_deleted=?,deleted_at=? WHERE source_id=? AND source_key=?",
                        (
                            int(delete_source),
                            utcnow(),
                            item["source_id"],
                            item["source_key"],
                        ),
                    )
                    conn.execute(
                        "DELETE FROM text_fts WHERE entry_id IN (SELECT id FROM text_entries WHERE video_id=?)",
                        (video_id,),
                    )
                    conn.execute("DELETE FROM videos WHERE id=?", (video_id,))
                    for person_id, count, centroid, is_named in people_updates:
                        if not count:
                            if not is_named:
                                conn.execute(
                                    "DELETE FROM people WHERE id=? AND NOT EXISTS(SELECT 1 FROM "
                                    "person_reference_samples r WHERE r.person_id=people.id)",
                                    (person_id,),
                                )
                            else:
                                conn.execute(
                                    "UPDATE people SET centroid_blob=NULL,face_count=0,updated_at=? WHERE id=?",
                                    (utcnow(), person_id),
                                )
                        else:
                            conn.execute(
                                "UPDATE people SET centroid_blob=?,face_count=?,updated_at=? WHERE id=?",
                                (centroid, count, utcnow(), person_id),
                            )
            except Exception:
                self._restore_after_failure(
                    video_id,
                    previous_status,
                    trash_id,
                    indexes_removed,
                    cancelled_jobs,
                )
                raise

            for thumbnail in thumbnails:
                with contextlib.suppress(OSError):
                    thumbnail.unlink(missing_ok=True)
            with contextlib.suppress(Exception):
                self.preview.remove_video(video_id)
            if self.remote_cache is not None:
                with contextlib.suppress(Exception):
                    self.remote_cache.invalidate_video(video_id)

            expires_at = None
            if trash_id:
                with self.db.read() as conn:
                    trash = conn.execute("SELECT expires_at FROM trash WHERE id=?", (trash_id,)).fetchone()
                    if trash:
                        expires_at = trash["expires_at"]
            logger.info(
                "video %s synchronously removed source_deleted=%s trash_item=%s",
                video_id,
                delete_source,
                trash_id,
            )
            return {
                "video_id": video_id,
                "display_name": item["display_name"],
                "source_deleted": delete_source,
                "trash_id": trash_id,
                "trash_expires_at": expires_at,
                "cancelled_jobs": len(cancelled_jobs),
                "cancelled_job_ids": cancelled_jobs,
            }
