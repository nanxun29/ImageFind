"""Immutable collection/group cover snapshots using the existing cover job lane."""

import uuid
from pathlib import Path

from .collection_directory import SUBTREE, page_slice
from .database import utcnow


class CollectionCovers:
    def __init__(self, covers):
        self.covers = covers
        self.db, self.root, self.jobs = covers.db, covers.root, covers.jobs

    @staticmethod
    def validate(conn, collection_id, group_id=None):
        if not conn.execute("SELECT id FROM collections WHERE id=?", (collection_id,)).fetchone():
            raise LookupError("合集不存在")
        if (
            group_id
            and not conn.execute(
                "SELECT id FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
                (group_id, collection_id),
            ).fetchone()
        ):
            raise LookupError("分组不存在")

    def candidates(self, collection_id, group_id=None, cursor=None, limit=24):
        with self.db.read() as conn:
            self.validate(conn, collection_id, group_id)
            rows = conn.execute(
                SUBTREE + "SELECT fr.id AS frame_id,fr.video_id,fr.timestamp_ms,"
                "coalesce(vm.title,v.display_name) AS title,count(f.id) AS person_count "
                "FROM subtree s JOIN videos v ON v.id=s.video_id JOIN frames fr ON fr.video_id=v.id "
                "JOIN faces f ON f.frame_id=fr.id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                "WHERE v.available=1 GROUP BY fr.id,fr.video_id,fr.timestamp_ms,vm.title,v.display_name "
                "ORDER BY v.display_name,fr.video_id,fr.timestamp_ms,fr.id",
                (collection_id, group_id),
            ).fetchall()
        items = [{**dict(row), "thumbnail_url": f"/api/v1/frames/{row['frame_id']}/thumbnail"} for row in rows]
        page, next_cursor = page_slice(items, scope=[collection_id, group_id, "covers"], cursor=cursor, limit=limit)
        return {"items": page, "next_cursor": next_cursor}

    def submit(self, collection_id, group_id=None, data=None, frame_id=None):
        if (data is None) == (frame_id is None):
            raise ValueError("请选择图片或一个人物画面")
        with self.db.read() as conn:
            self.validate(conn, collection_id, group_id)
            if frame_id:
                frame = conn.execute(
                    SUBTREE + "SELECT fr.thumbnail_path FROM frames fr JOIN subtree s ON s.video_id=fr.video_id "
                    "WHERE fr.id=? AND EXISTS(SELECT 1 FROM faces WHERE frame_id=fr.id)",
                    (collection_id, group_id, frame_id),
                ).fetchone()
                if not frame or not Path(frame["thumbnail_path"]).is_file():
                    raise ValueError("人物画面已失效或不属于当前层级，请刷新候选")
                data = Path(frame["thumbnail_path"]).read_bytes()
        normalized = self.covers.normalize(data)
        version = uuid.uuid4().hex
        target_id = group_id or collection_id
        upload = self.root / f"{version}.upload"
        upload.write_bytes(normalized)
        try:
            with self.db.transaction() as conn:
                self.validate(conn, collection_id, group_id)
                conn.execute(
                    "INSERT INTO collection_covers(target_id,collection_id,group_id,pending_version) VALUES(?,?,?,?) "
                    "ON CONFLICT(target_id) DO UPDATE SET pending_version=excluded.pending_version",
                    (target_id, collection_id, group_id, version),
                )
            job = self.jobs.enqueue(
                "set_video_cover",
                {
                    "collection_id": collection_id,
                    "group_id": group_id,
                    "version": version,
                },
            )
            return {"job_id": job, "version": version}
        except BaseException:
            upload.unlink(missing_ok=True)
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE collection_covers SET pending_version=NULL WHERE target_id=? AND pending_version=?",
                    (target_id, version),
                )
            raise

    def generate(self, job_id, payload):
        version = payload["version"]
        target_id = payload.get("group_id") or payload["collection_id"]
        upload, target = self.root / f"{version}.upload", self.root / f"{version}.webp"
        committed = False
        try:
            self.jobs.checkpoint(job_id, "准备保存层级封面")
            with self.db.read() as conn:
                row = conn.execute(
                    "SELECT pending_version FROM collection_covers WHERE target_id=?", (target_id,)
                ).fetchone()
            if not row or row["pending_version"] != version:
                return
            target.write_bytes(upload.read_bytes())
            self.jobs.checkpoint(job_id, "保存层级封面")
            with self.db.transaction() as conn:
                changed = bool(
                    conn.execute(
                        "UPDATE collection_covers SET path=?,version=?,pending_version=NULL "
                        "WHERE target_id=? AND pending_version=?",
                        (str(target), version, target_id, version),
                    ).rowcount
                )
                if changed:
                    self.touch(conn, payload["collection_id"], payload.get("group_id"))
            committed = changed
            self.jobs.update(job_id, 1, "封面已更新" if committed else "封面请求已被替代")
        finally:
            upload.unlink(missing_ok=True)
            if not committed:
                target.unlink(missing_ok=True)
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE collection_covers SET pending_version=NULL WHERE target_id=? AND pending_version=?",
                        (target_id, version),
                    )

    def restore(self, collection_id, group_id=None):
        with self.db.transaction() as conn:
            self.validate(conn, collection_id, group_id)
            conn.execute("DELETE FROM collection_covers WHERE target_id=?", (group_id or collection_id,))
            self.touch(conn, collection_id, group_id)
        # Snapshots may be shared by copied groups; keep immutable files until storage cleanup.

    @staticmethod
    def touch(conn, collection_id, group_id):
        now = utcnow()
        conn.execute("UPDATE collections SET updated_at=? WHERE id=?", (now, collection_id))
        if group_id:
            conn.execute("UPDATE collection_items SET updated_at=? WHERE id=?", (now, group_id))

    def read(self, collection_id, group_id=None):
        with self.db.read() as conn:
            self.validate(conn, collection_id, group_id)
            row = conn.execute(
                "SELECT path FROM collection_covers WHERE target_id=?", (group_id or collection_id,)
            ).fetchone()
        return Path(row["path"]) if row and row["path"] else None
