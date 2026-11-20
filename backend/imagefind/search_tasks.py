from __future__ import annotations

import asyncio
import json
import logging
import threading
import time
from datetime import UTC, datetime, timedelta
from pathlib import Path

from fastapi import HTTPException

from .automation import receipt, save_receipt, search_owner
from .database import DatabaseTransientError, utcnow
from .jobs import JobCancelled, JobRetry
from .search_timing import cancellation

logger = logging.getLogger(__name__)
KIND = "search_request"
FIELDS = "j.id,j.status,j.created_at,j.started_at,j.finished_at,j.pause_reason,s.input_json"


class SearchTasks:
    def __init__(self, db, jobs, search, embeddings):
        self.db = db
        self.jobs = jobs
        self.search = search
        self.embeddings = embeddings

    def submit(self, auth: dict, query: dict, key: str | None) -> dict:
        owner = search_owner(auth)
        image_id = query.pop("image_id")
        if query.pop("cursor") is not None or not (query["text"] or image_id):
            raise HTTPException(422, "请输入搜索文字或图片，提交时无需分页游标")
        with self.db.transaction() as conn:
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", (f"search-tasks:{owner}",))
            identity, previous = receipt(conn, auth, key, "search-task", {**query, "image_id": image_id})
            if previous is not None:
                return previous
            if image_id:
                if not self.embeddings.status()["visual_ready"]:
                    raise HTTPException(409, "以图搜图需要画面语义模型")
                image = conn.execute(
                    "SELECT id FROM query_images WHERE id=? AND owner=? AND expires_at>? FOR KEY SHARE",
                    (image_id, owner, utcnow()),
                ).fetchone()
                if not image:
                    raise HTTPException(400, "查询图片不存在或已过期")
            count = conn.execute(
                "SELECT count(*) AS count FROM search_tasks s JOIN jobs j ON j.id=s.job_id "
                "WHERE s.owner=? AND j.status IN ('queued','running')",
                (owner,),
            ).fetchone()["count"]
            if count >= 5:
                raise HTTPException(429, "搜索任务过多，请稍后再试", headers={"Retry-After": "3"})
            job_id = self.jobs.enqueue(KIND, {}, connection=conn)
            query["is_image"] = bool(image_id)
            conn.execute(
                "INSERT INTO search_tasks(job_id,owner,image_id,input_json) VALUES(?,?,?,?)",
                (job_id, owner, image_id, json.dumps(query)),
            )
            result = {"id": job_id, "status": "queued", "status_url": f"/api/v1/search-tasks/{job_id}"}
            save_receipt(conn, identity, result)
            return result

    @staticmethod
    def _public(row) -> dict:
        query = json.loads(row["input_json"])
        item = {key: row[key] for key in ("id", "status", "created_at", "started_at", "finished_at")}
        item["is_image"] = bool(query.get("is_image"))
        item["label"] = "图片搜索" if query.get("is_image") else query["text"]
        item["pause_reason"] = row["pause_reason"]
        if row["status"] == "failed":
            item["error"] = "搜索失败，请重新提交"
        return item

    def _lookup(self, auth, task_id, fields=FIELDS):
        cutoff = (datetime.now(UTC) - timedelta(hours=24)).isoformat()
        with self.db.read() as conn:
            rows = conn.execute(
                f"SELECT {fields} FROM search_tasks s JOIN jobs j ON j.id=s.job_id "
                "WHERE s.owner=? AND (j.finished_at IS NULL OR j.finished_at>?) "
                "AND (?::text IS NULL OR j.id=?) "
                "ORDER BY CASE WHEN j.finished_at IS NULL THEN 0 ELSE 1 END,j.created_at DESC,j.id DESC LIMIT 50",
                (search_owner(auth), cutoff, task_id, task_id),
            ).fetchall()
        if task_id is None:
            return rows
        if not rows:
            raise HTTPException(404, "搜索任务不存在或已过期")
        return rows[0]

    def list(self, auth):
        return [self._public(row) for row in self._lookup(auth, None)]

    def status(self, auth, task_id):
        return self._public(self._lookup(auth, task_id))

    def results(self, auth, task_id, cursor, limit):
        row = self._lookup(auth, task_id, "j.status,s.result_json")
        if row["status"] != "completed":
            raise HTTPException(409, "搜索结果尚不可用")
        result = json.loads(row["result_json"])
        items = result["items"]
        end = cursor + limit
        return {**result, "items": items[cursor:end], "next_cursor": end if end < len(items) else None}

    def cancel(self, auth, task_id):
        row = self.status(auth, task_id)
        if row["status"] in {"queued", "running"}:
            try:
                self.jobs.request_cancel(task_id)
            except ValueError:
                # A terminal transition may have won before the cancellation.
                pass
        return self.status(auth, task_id)

    async def handle(self, job_id, _payload):
        started = time.perf_counter()
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT j.created_at,s.input_json,i.path FROM search_tasks s JOIN jobs j ON j.id=s.job_id "
                "LEFT JOIN query_images i ON i.id=s.image_id "
                "WHERE s.job_id=?",
                (job_id,),
            ).fetchone()
        query = json.loads(row["input_json"])
        queued_ms = (datetime.now(UTC) - datetime.fromisoformat(row["created_at"])).total_seconds() * 1000
        if query.pop("is_image") and not row["path"]:
            raise ValueError("查询图片已不可用")
        stopped = threading.Event()
        token = cancellation.set(stopped)
        try:
            work = asyncio.create_task(asyncio.to_thread(
                self.search.search, **query, image_path=Path(row["path"]) if row["path"] else None,
                cursor=None, snapshot=True,
            ))
        finally:
            cancellation.reset(token)
        try:
            while not work.done():
                done, _ = await asyncio.wait({work}, timeout=1)
                if not done:
                    await asyncio.to_thread(self.jobs.checkpoint, job_id)
            result = work.result()
            await asyncio.to_thread(self._save, job_id, result)
            logger.info(
                "search_task_timing queue_ms=%.2f result_ms=%.2f candidates=%s",
                queued_ms, (time.perf_counter() - started) * 1000, result["total_candidates"],
            )
        except (JobCancelled, JobRetry, DatabaseTransientError, asyncio.CancelledError):
            stopped.set()
            await asyncio.gather(work, return_exceptions=True)
            raise
        except Exception as exc:
            logger.warning("search task %s failed: %s", job_id, type(exc).__name__)
            raise ValueError("搜索执行失败") from None

    def _save(self, job_id, result):
        with self.db.transaction() as conn:
            conn.execute("UPDATE search_tasks SET result_json=? WHERE job_id=?", (json.dumps(result), job_id))

    def cleanup(self, conn, now):
        cutoff = (datetime.fromisoformat(now) - timedelta(hours=24)).isoformat()
        conn.execute("DELETE FROM jobs WHERE kind=? AND finished_at<?", (KIND, cutoff))
        conn.execute(
            "UPDATE search_tasks SET image_id=NULL WHERE image_id IS NOT NULL AND EXISTS "
            "(SELECT 1 FROM jobs WHERE id=search_tasks.job_id AND status IN ('completed','failed','cancelled'))"
        )
        conn.execute("DELETE FROM automation_receipts WHERE expires_at<?", (now,))
