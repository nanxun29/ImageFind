from __future__ import annotations

import asyncio
import hashlib
from pathlib import Path

from .jobs import JobCancelled, JobRetry


class ContentHashes:
    """One low-concurrency background pass; unchanged objects only."""

    def __init__(self, app):
        self.app = app

    def status(self):
        with self.app.db.read() as conn:
            row = conn.execute(
                "SELECT count(*) AS total,count(*) FILTER (WHERE content_sha256 IS NOT NULL AND "
                "content_fingerprint=fingerprint) AS verified FROM videos WHERE available=1"
            ).fetchone()
            job = conn.execute(
                "SELECT id,status,progress,message,error FROM jobs WHERE kind='hash_media' ORDER BY created_at "
                "DESC LIMIT 1"
            ).fetchone()
        return {
            "total": row["total"],
            "verified": row["verified"],
            "paused": self.app.db.setting("content_hashes_paused", False),
            "job": dict(job) if job else None,
        }

    def action(self, action):
        self.app.db.set_setting("content_hashes_paused", action == "pause")
        if action != "pause":
            self.app.jobs.enqueue("hash_media", {}, dedupe_key="hash-media")
        return self.status()

    def _checkpoint(self, job_id):
        self.app.jobs.checkpoint(job_id)
        if self.app.db.setting("content_hashes_paused", False):
            raise JobRetry("内容指纹补全已暂停", 10)

    async def handle(self, job_id, payload):
        await asyncio.to_thread(self._run, job_id)

    def _run(self, job_id):
        with self.app.db.read() as conn:
            rows = conn.execute(
                "SELECT v.*,s.kind AS source_kind FROM videos v JOIN sources s ON s.id=v.source_id WHERE "
                "v.available=1 AND (v.content_sha256 IS NULL OR v.content_fingerprint IS DISTINCT FROM "
                "v.fingerprint) ORDER BY v.id"
            ).fetchall()
        failures = []
        for index, row in enumerate(rows):
            self._checkpoint(job_id)
            video = dict(row)
            lease = None
            connector = self.app.sources.connector(video["source_id"])
            try:
                before = connector.item(video["source_key"])
                if before.fingerprint != video["fingerprint"]:
                    continue

                def cancelled():
                    self._checkpoint(job_id)
                    return False

                lease = self.app.media.acquire_input(video, cancelled=cancelled)
                digest = hashlib.sha256()
                with Path(lease.input.value).open("rb") as stream:
                    for block in iter(lambda: stream.read(4 * 1024**2), b""):
                        self._checkpoint(job_id)
                        digest.update(block)
                after = connector.item(video["source_key"])
                if after.fingerprint != before.fingerprint:
                    continue
                with self.app.db.transaction() as conn:
                    conn.execute(
                        "UPDATE videos SET content_sha256=?,content_fingerprint=? WHERE id=? AND fingerprint=?",
                        (digest.hexdigest(), before.fingerprint, video["id"], before.fingerprint),
                    )
            except (JobRetry, JobCancelled):
                raise
            except (OSError, RuntimeError, KeyError) as exc:
                failures.append(f"{video['source_key']}：{exc}")
            finally:
                if lease:
                    lease.close()
                if video["source_kind"] != "local":
                    connector.close()
            self.app.jobs.update(
                job_id, (index + 1) / max(1, len(rows)), f"内容指纹补全 {index + 1}/{len(rows)}，失败 {len(failures)}"
            )
        if failures:
            raise RuntimeError("部分文件无法补全，可重试：" + "；".join(failures[:5]))
