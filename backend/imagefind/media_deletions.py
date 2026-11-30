"""Previewed, resumable media management operations, separate from client transfers."""

from __future__ import annotations

import asyncio
import hashlib
import json

from .automation import receipt, save_receipt
from .collections import delete_group, dissolve_collection


class MediaDeletions:
    def __init__(self, services):
        self.app = services
        with services.db.transaction() as conn:
            conn.execute(
                "CREATE TABLE IF NOT EXISTS media_deletion_items ("
                "job_id TEXT NOT NULL REFERENCES jobs(id) ON DELETE CASCADE,"
                "item_key TEXT NOT NULL,payload TEXT NOT NULL,"
                "status TEXT NOT NULL DEFAULT 'pending',error TEXT,"
                "PRIMARY KEY(job_id,item_key))"
            )

    def preview(self, options, conn=None):
        if conn is None:
            with self.app.db.read() as connection:
                return self.preview(options, connection)
        videos = {}
        removed_memberships = set()
        organizations = []
        for target in options["targets"]:
            kind, identity = target["kind"], target["id"]
            if kind == "video":
                rows = conn.execute("SELECT id FROM videos WHERE id=? AND available=1", (identity,)).fetchall()
                if not rows:
                    raise LookupError("视频不存在或已经删除")
                videos[identity] = True  # Explicit video deletion is global.
                continue
            collection = identity if kind == "collection" else target["collection_id"]
            if not conn.execute("SELECT id FROM collections WHERE id=?", (collection,)).fetchone():
                raise LookupError("合集不存在")
            if kind == "collection":
                items = conn.execute(
                    "SELECT id,video_id FROM collection_items WHERE collection_id=?", (collection,)
                ).fetchall()
            else:
                root = conn.execute(
                    "SELECT id FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
                    (identity, collection),
                ).fetchone()
                if not root:
                    raise LookupError("分组不存在")
                items = conn.execute(
                    "WITH RECURSIVE subtree AS ("
                    "SELECT id,video_id FROM collection_items WHERE id=? AND collection_id=? UNION ALL "
                    "SELECT c.id,c.video_id FROM collection_items c JOIN subtree s ON c.parent_id=s.id "
                    "WHERE c.collection_id=?) SELECT * FROM subtree",
                    (identity, collection, collection),
                ).fetchall()
            removed_memberships.update(str(item["id"]) for item in items)
            organizations.append(dict(target))
            if options["delete_videos"]:
                for item in items:
                    if item["video_id"]:
                        videos.setdefault(str(item["video_id"]), False)
        candidates, protected = [], []
        for identity, explicit in sorted(videos.items()):
            memberships = conn.execute("SELECT id FROM collection_items WHERE video_id=?", (identity,)).fetchall()
            # Preserve references outside the selected subtree, even in the same collection.
            if not explicit and any(str(row["id"]) not in removed_memberships for row in memberships):
                protected.append(identity)
                continue
            row = conn.execute(
                "SELECT id,fingerprint,source_id,display_name FROM videos WHERE id=? AND available=1", (identity,)
            ).fetchone()
            if row:
                candidates.append(
                    {
                        "kind": "video",
                        "id": identity,
                        "fingerprint": row["fingerprint"],
                        "explicit": explicit,
                        "source_id": row["source_id"],
                        "name": row["display_name"],
                    }
                )
        canonical = {
            "videos": candidates,
            "organizations": organizations,
            "protected": protected,
            "delete_source": options["delete_source"],
            "delete_videos": options["delete_videos"],
        }
        revision = hashlib.sha256(json.dumps(canonical, sort_keys=True).encode()).hexdigest()
        return {
            **canonical,
            "revision": revision,
            "video_count": len(candidates),
            "protected_count": len(protected),
            "organization_count": len(organizations),
        }

    def start(self, options, auth, key):
        with self.app.db.transaction() as conn:
            identity, replay = receipt(conn, auth, key, "media:delete", options)
            if replay is not None:
                return replay
            plan = self.preview(options, conn)
            if options.get("revision") != plan["revision"]:
                raise ValueError("内容或引用关系已变化，请重新预览后确认")
            job = self.app.jobs.enqueue("media_delete", {"options": options}, connection=conn)
            for item in [*plan["videos"], *plan["organizations"]]:
                item_key = f"{item['kind']}:{item.get('collection_id', '')}:{item['id']}"
                conn.execute(
                    "INSERT INTO media_deletion_items(job_id,item_key,payload,status) VALUES(?,?,?,?)",
                    (job, item_key, json.dumps(item), "pending"),
                )
            result = {"job_id": job, "protected_count": plan["protected_count"]}
            save_receipt(conn, identity, result)
            return result

    def status(self, job):
        with self.app.db.read() as conn:
            record = conn.execute("SELECT status,error FROM jobs WHERE id=? AND kind='media_delete'", (job,)).fetchone()
            if not record:
                raise LookupError("删除任务不存在")
            rows = conn.execute(
                "SELECT item_key,payload,status,error FROM media_deletion_items WHERE job_id=? ORDER BY item_key",
                (job,),
            ).fetchall()
        items = [{**json.loads(row["payload"]), "status": row["status"], "error": row["error"]} for row in rows]
        return {
            "job_id": job,
            **dict(record),
            "items": items,
            "failed": sum(item["status"] == "failed" for item in items),
            "completed": sum(item["status"] in {"completed", "protected"} for item in items),
        }

    async def handle(self, job, payload):
        await asyncio.to_thread(self.run, job, payload["options"])

    def run(self, job, options):
        with self.app.db.read() as conn:
            rows = conn.execute(
                "SELECT item_key,payload,status FROM media_deletion_items WHERE job_id=? "
                "ORDER BY CASE WHEN item_key LIKE 'video:%' THEN 0 ELSE 1 END,item_key",
                (job,),
            ).fetchall()
        failures = 0
        for index, row in enumerate(rows):
            self.app.jobs.checkpoint(job)
            if row["status"] in {"completed", "protected"}:
                continue
            item = json.loads(row["payload"])
            try:
                if item["kind"] == "video":
                    with self.app.db.transaction() as conn:
                        conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
                        # Memberships may have changed after confirmation. Protect newly shared videos.
                        fresh = self.preview_existing_references(conn, item, options)
                        if fresh:
                            state = "protected"
                        else:
                            try:
                                self.app.deletions.delete(
                                    item["id"],
                                    delete_source=options["delete_source"],
                                    expected_fingerprint=item["fingerprint"],
                                    exclude_job_ids={job},
                                )
                            except KeyError:
                                pass  # A previous attempt may have committed before its journal update.
                            state = "completed"
                else:
                    # Keep structure available for retry if any media deletion failed.
                    if failures:
                        continue
                    with self.app.db.transaction() as conn:
                        conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
                        try:
                            if item["kind"] == "collection":
                                dissolve_collection(conn, item["id"])
                            else:
                                delete_group(conn, item["collection_id"], item["id"])
                        except LookupError:
                            pass
                    state = "completed"
                error = None
            except (OSError, PermissionError, RuntimeError, ValueError) as exc:
                state, error = "failed", str(exc)[:1000]
                failures += 1
            with self.app.db.transaction() as conn:
                conn.execute(
                    "UPDATE media_deletion_items SET status=?,error=? WHERE job_id=? AND item_key=?",
                    (state, error, job, row["item_key"]),
                )
            self.app.jobs.update(job, (index + 1) / max(1, len(rows)), f"删除管理：已处理 {index + 1}/{len(rows)} 项")
        if failures:
            raise RuntimeError(f"{failures} 项删除失败；重试仅处理未完成项")

    @staticmethod
    def preview_existing_references(conn, item, options):
        if item.get("explicit"):
            return False
        memberships = conn.execute(
            "SELECT id,collection_id,parent_id FROM collection_items WHERE video_id=?", (item["id"],)
        ).fetchall()
        for membership in memberships:
            covered = False
            for target in options["targets"]:
                if target["kind"] == "collection" and membership["collection_id"] == target["id"]:
                    covered = True
                elif target["kind"] == "group" and membership["collection_id"] == target["collection_id"]:
                    parent = membership["parent_id"]
                    seen = set()
                    while parent and parent not in seen:
                        if parent == target["id"]:
                            covered = True
                            break
                        seen.add(parent)
                        row = conn.execute("SELECT parent_id FROM collection_items WHERE id=?", (parent,)).fetchone()
                        parent = row["parent_id"] if row else None
            if not covered:
                return True
        return False
