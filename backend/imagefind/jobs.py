from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import os
import sqlite3
import threading
import time
import uuid
from collections.abc import Awaitable, Callable, Iterable
from datetime import UTC, datetime, timedelta

from .database import Database, DatabaseTransientError, utcnow

logger = logging.getLogger(__name__)
JobHandler = Callable[[str, dict], Awaitable[None]]

JOB_LANES = {
    "media_delete": "scan",
    "search_request": "search",
    "hash_media": "scan",
    "index_video": "ai",
    "suggest_tags": "ai",
    "suggest_duplicates": "scan",
    "install_models": "ai",
    "prepare_ai_runtime": "ai",
    "transfer_upload": "transfer",
    "server_directory_upload": "transfer",
    "refresh_path": "transfer",
    "aria2_download": "download",
    "scan_source": "scan",
    "set_video_cover": "cover",
    "backup_export": "transfer",
}
LANE_KINDS = {
    lane: frozenset(kind for kind, value in JOB_LANES.items() if value == lane)
    for lane in ("ai", "transfer", "download", "scan", "cover", "search")
}


JOB_STATUSES = ("queued", "running", "completed", "failed", "cancelled")
JOB_TERMINAL_STATUSES = ("completed", "failed", "cancelled")
JOB_SORTS = ("recent", "oldest", "failed_first")
# 心跳周期与"进程丢失"判定：worker 的 poll_seconds 是调度节拍，但 heartbeat_at 只在
# checkpoint/update/pause 这些阶段边界写入，所以一个"心跳周期"取 30 秒是保守上限。
# N = 10 个周期（= 5 分钟）没有任何心跳，就认定拥有该行的进程已经丢失。
HEARTBEAT_PERIOD_SECONDS = 30.0
STALE_HEARTBEAT_PERIODS = 10
# 判定进程丢失后最多重排这么多次，超过则标记失败（沿用任务重试次数的口径）。
LOST_PROCESS_MAX_ATTEMPTS = 3


def job_sort_clause(sort: str | None) -> str:
    """把 sort 参数翻成 ORDER BY 片段；未知取值回落到默认（最新优先）。"""

    if sort == "oldest":
        return "created_at ASC,id ASC"
    if sort == "failed_first":
        return "CASE WHEN status='failed' THEN 0 ELSE 1 END,created_at DESC,id DESC"
    return "created_at DESC,id DESC"


def job_search_filters(query: str | None, *, alias: str = "jobs") -> tuple[list[str], list[object]]:
    """关键字搜索：kind、message、error 与解析出的视频标题（单条 SQL，不做 N+1）。"""

    text = (query or "").strip()
    if not text:
        return [], []
    like = f"%{text}%"
    clause = (
        f"({alias}.kind ILIKE ? OR coalesce({alias}.message,'') ILIKE ? OR coalesce({alias}.error,'') ILIKE ?"
        f" OR EXISTS (SELECT 1 FROM video_metadata m WHERE m.video_id = ({alias}.payload_json::jsonb->>'video_id')"
        " AND coalesce(m.title,'') ILIKE ?))"
    )
    return [clause], [like, like, like, like]


def job_statuses(status: str | None = None, statuses: Iterable[str] | None = None) -> tuple[str, ...]:
    """把单值 ``status`` 与多值 ``statuses`` 归并成一组状态（未知值忽略）。

    任务中心需要"未结束"（queued+running+failed）这类并集，单值 status 表达不了，
    所以与 lane/lanes 同构地支持多值，保证 total 与列表用同一组条件。
    """

    names = [name for name in (statuses or ()) if name in JOB_STATUSES]
    if status and status in JOB_STATUSES:
        names.append(status)
    return tuple(dict.fromkeys(names))


def lane_kinds(lane: str | None = None, lanes: Iterable[str] | None = None) -> frozenset[str] | None:
    """把单通道 ``lane`` 与多通道 ``lanes`` 归并成一组 kind。

    返回 ``None`` 表示「不过滤」。多通道是给任务中心用的：它只拥有部分通道
    （AI 识别 + 来源扫描，上传与下载归上传中心），所以 total 与
    retryable_failed_count 必须按同一组通道统计，否则计数会包含界面上看不见的行。
    """

    names = [name for name in (lanes or ()) if name in LANE_KINDS]
    if lane and lane in LANE_KINDS:
        names.append(lane)
    if not names:
        return None
    return frozenset().union(*(LANE_KINDS[name] for name in names))


JOB_PRIORITIES = {
    "set_video_cover": 0,
    "prepare_ai_runtime": -10,
    "install_models": -10,
    "refresh_path": 10,
    # A user-visible upload should start before passive source scans when a
    # caller claims across lanes (for example during recovery or diagnostics).
    "transfer_upload": 0,
    "aria2_download": 10,
    "scan_source": 10,
    "index_video": 10,
    "suggest_tags": 40,
}


def job_lane(kind: str) -> str:
    return JOB_LANES.get(kind, "ai")


class JobCancelled(RuntimeError):
    pass


class JobRetry(RuntimeError):
    def __init__(self, message: str, delay_seconds: float):
        super().__init__(message)
        self.delay_seconds = max(0.0, delay_seconds)


class JobQueue:
    def __init__(self, db: Database, poll_seconds: float = 1.0, governor=None, events=None, settings=None):
        self.db = db
        self.settings = settings
        self.poll_seconds = poll_seconds
        self.governor = governor
        self.events = events
        self.handlers: dict[str, JobHandler] = {}
        self._stopping = asyncio.Event()
        self.owner = f"{os.getpid()}-{uuid.uuid4().hex[:12]}"
        self._progress_guard = threading.Lock()
        self._progress_state: dict[str, tuple[float, float]] = {}
        self._pause_state: dict[str, tuple[str | None, float]] = {}

    def register(self, kind: str, handler: JobHandler) -> None:
        self.handlers[kind] = handler

    @staticmethod
    def _resources(payload: dict) -> list[tuple[str, str]]:
        resources: list[tuple[str, str]] = []
        for key, resource_type in (
            ("video_id", "video"),
            ("source_id", "source"),
            ("upload_id", "upload"),
            ("collection_id", "collection"),
            ("backup_id", "backup"),
        ):
            value = payload.get(key)
            if isinstance(value, str) and value:
                resources.append((resource_type, value))
        video_ids = payload.get("video_ids")
        if isinstance(video_ids, list):
            resources.extend(("video", value) for value in video_ids if isinstance(value, str) and value)
        return list(dict.fromkeys(resources))

    def enqueue(
        self,
        kind: str,
        payload: dict,
        *,
        dedupe_key: str | None = None,
        delay_seconds: float = 0,
        priority: int | None = None,
        connection=None,
    ) -> str:
        job_id = str(uuid.uuid4())
        run_after = datetime.now(UTC) + timedelta(seconds=delay_seconds)
        resolved_priority = int(priority if priority is not None else JOB_PRIORITIES.get(kind, 50))

        def insert(conn) -> str:
            inserted = conn.execute(
                "INSERT INTO jobs(id,kind,payload_json,dedupe_key,priority,run_after,created_at) "
                "VALUES(?,?,?,?,?,?,?) ON CONFLICT DO NOTHING",
                (job_id, kind, json.dumps(payload), dedupe_key, resolved_priority, run_after.isoformat(), utcnow()),
            ).rowcount
            if not inserted and dedupe_key:
                row = conn.execute(
                    "SELECT id,status,priority FROM jobs WHERE dedupe_key=? AND status IN ('queued','running')",
                    (dedupe_key,),
                ).fetchone()
                if row:
                    # A warm-cache follow-up can intentionally enqueue the same
                    # task at a higher priority.  Preserve the running worker,
                    # but promote a queued duplicate instead of silently losing
                    # the caller's scheduling intent.
                    if row["status"] == "queued" and int(row["priority"]) > resolved_priority:
                        conn.execute(
                            "UPDATE jobs SET priority=? WHERE id=? AND status='queued' AND priority>?",
                            (resolved_priority, row["id"], resolved_priority),
                        )
                    return row["id"]
            if not inserted:
                raise sqlite3.IntegrityError("任务写入冲突，且未找到可复用的活动任务")
            resources = self._resources(payload)
            if resources:
                conn.executemany(
                    "INSERT INTO job_resources(job_id,resource_type,resource_id) VALUES(?,?,?) ON CONFLICT DO NOTHING",
                    ((job_id, resource_type, resource_id) for resource_type, resource_id in resources),
                )
            return job_id

        if connection is not None:
            result = insert(connection)
        else:
            with self.db.transaction() as conn:
                result = insert(conn)
        if self.events is not None:
            self.events.publish("jobs", job_id=result, action="queued", kind=kind)
        return result

    @staticmethod
    def _public(row) -> dict:
        item = dict(row)
        item["lane"] = job_lane(item["kind"])
        # payload_json 只用来取视频身份，绝不外泄给前端。
        raw_payload = item.pop("payload_json", None)
        video_id: str | None = None
        if isinstance(raw_payload, str) and raw_payload:
            try:
                candidate = json.loads(raw_payload).get("video_id")
            except (TypeError, json.JSONDecodeError):
                candidate = None
            if isinstance(candidate, str) and candidate:
                video_id = candidate
        item["video_id"] = video_id
        item["video_title"] = None
        raw_diagnostics = item.pop("diagnostics_json", "{}")
        try:
            diagnostics = json.loads(raw_diagnostics or "{}")
        except (TypeError, json.JSONDecodeError):
            diagnostics = {}
        item["inference_diagnostics"] = diagnostics if isinstance(diagnostics, dict) else {}
        return item

    @staticmethod
    def _attach_video_titles(conn, items: list[dict]) -> list[dict]:
        """给一页任务补上视频标题：一条批量查询，绝不 N+1。"""

        video_ids = list(dict.fromkeys(item["video_id"] for item in items if item.get("video_id")))
        if not video_ids:
            return items
        placeholders = ",".join("?" for _ in video_ids)
        titles = {
            row["id"]: row["title"]
            for row in conn.execute(
                "SELECT DISTINCT ON (v.id) v.id AS id,coalesce(m.title,'') AS title FROM videos v "
                "LEFT JOIN video_metadata m ON m.video_id=v.id "
                f"WHERE v.id IN ({placeholders}) ORDER BY v.id,m.title NULLS LAST",
                video_ids,
            ).fetchall()
        }
        for item in items:
            item["video_title"] = titles.get(item.get("video_id")) or None
        return items

    @staticmethod
    def _same_task(left: str, right: str) -> str:
        return (
            f"(({left}.dedupe_key IS NOT NULL AND {left}.dedupe_key={right}.dedupe_key) OR "
            f"(({left}.dedupe_key IS NULL OR {left}.dedupe_key LIKE 'retry:%') AND "
            f"({right}.dedupe_key IS NULL OR {right}.dedupe_key LIKE 'retry:%') AND "
            f"{left}.kind={right}.kind AND {left}.payload_json={right}.payload_json))"
        )

    @classmethod
    def _current_failure(cls, alias: str) -> str:
        return (
            f"{alias}.status='failed' AND ({alias}.kind<>'index_video' OR NOT EXISTS ("
            f"SELECT 1 FROM job_resources jr JOIN videos v ON v.id=jr.resource_id "
            f"WHERE jr.job_id={alias}.id AND jr.resource_type='video' AND v.available=0)) "
            "AND NOT EXISTS (SELECT 1 FROM jobs newer "
            f"WHERE newer.id<>{alias}.id AND {cls._same_task(alias, 'newer')} AND "
            f"(newer.status IN ('queued','running') OR "
            f"(newer.created_at,newer.id)>({alias}.created_at,{alias}.id)))"
        )

    def queue_counts(self) -> dict:
        with self.db.read() as conn:
            counts = {}
            for lane in ("ai", "scan"):
                kinds = sorted(LANE_KINDS[lane])
                marks = ",".join("?" for _ in kinds)
                row = conn.execute(
                    "SELECT count(*) FILTER (WHERE status='running') AS running,"
                    "count(*) FILTER (WHERE status='queued') AS queued,"
                    f"count(*) FILTER (WHERE {self._current_failure('jobs')}) AS failed "
                    f"FROM jobs WHERE kind IN ({marks}) AND status IN ('queued','running','failed')",
                    kinds,
                ).fetchone()
                counts[lane] = dict(row)
            return counts

    def clear_queue_failures(self, lane: str) -> int:
        kinds = sorted(LANE_KINDS[lane])
        marks = ",".join("?" for _ in kinds)
        with self.db.transaction() as conn:
            return conn.execute(
                f"DELETE FROM jobs WHERE status='failed' AND kind IN ({marks})", kinds
            ).rowcount

    def list(
        self,
        limit: int = 100,
        *,
        lane: str | None = None,
        lanes: Iterable[str] | None = None,
        status: str | None = None,
        statuses: Iterable[str] | None = None,
        query: str | None = None,
        sort: str | None = None,
        worklist: bool = False,
        allowed_kinds: frozenset[str] | None = None,
    ) -> list[dict]:
        filters: list[str] = []
        parameters: list[object] = []
        kinds = lane_kinds(lane, lanes)
        filters.append("kind<>'search_request'")
        if worklist:
            filters.append(f"(status IN ('queued','running') OR ({self._current_failure('jobs')}))")
        if allowed_kinds is not None:
            kinds = allowed_kinds if kinds is None else kinds & allowed_kinds
        if kinds == frozenset():
            filters.append("1=0")
            kinds = None
        if kinds is not None:
            placeholders = ",".join("?" for _ in kinds)
            filters.append(f"kind IN ({placeholders})")
            parameters.extend(sorted(kinds))
        selected_statuses = job_statuses(status, statuses)
        if selected_statuses:
            placeholders = ",".join("?" for _ in selected_statuses)
            filters.append(f"status IN ({placeholders})")
            parameters.extend(selected_statuses)
        search_filters, search_parameters = job_search_filters(query)
        filters.extend(search_filters)
        parameters.extend(search_parameters)
        where = f" WHERE {' AND '.join(filters)}" if filters else ""
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT id,kind,status,progress,message,attempts,created_at,started_at,finished_at,error,"
                f"heartbeat_at,pause_reason,cancel_requested,diagnostics_json,payload_json FROM jobs{where} "
                f"ORDER BY {job_sort_clause(sort)} LIMIT ?",
                (*parameters, min(max(limit, 1), 500)),
            ).fetchall()
            return self._attach_video_titles(conn, [self._public(row) for row in rows])

    def paginate(
        self,
        page: int = 1,
        page_size: int = 10,
        *,
        lane: str | None = None,
        lanes: Iterable[str] | None = None,
        status: str | None = None,
        statuses: Iterable[str] | None = None,
        query: str | None = None,
        sort: str | None = None,
        worklist: bool = False,
        allowed_kinds: frozenset[str] | None = None,
    ) -> dict:
        page = max(1, page)
        page_size = min(max(page_size, 1), 50)
        filters: list[str] = []
        parameters: list[str] = []
        kinds = lane_kinds(lane, lanes)
        filters.append("kind<>'search_request'")
        if worklist:
            filters.append(f"(status IN ('queued','running') OR ({self._current_failure('jobs')}))")
        if allowed_kinds is not None:
            kinds = allowed_kinds if kinds is None else kinds & allowed_kinds
        if kinds == frozenset():
            filters.append("1=0")
            kinds = None
        if kinds is not None:
            placeholders = ",".join("?" for _ in kinds)
            filters.append(f"kind IN ({placeholders})")
            parameters.extend(sorted(kinds))
        selected_statuses = job_statuses(status, statuses)
        if selected_statuses:
            placeholders = ",".join("?" for _ in selected_statuses)
            filters.append(f"status IN ({placeholders})")
            parameters.extend(selected_statuses)
        search_filters, search_parameters = job_search_filters(query)
        filters.extend(search_filters)
        parameters.extend(search_parameters)
        where = f" WHERE {' AND '.join(filters)}" if filters else ""
        with self.db.read() as conn:
            # total / terminal_count / pages / 行数据共用同一个 WHERE —— 计数之间不可能互相矛盾。
            counts = conn.execute(
                "SELECT count(*) AS total,"
                "count(*) FILTER (WHERE status IN ('completed','cancelled')) AS terminal_count "
                f"FROM jobs{where}",
                parameters,
            ).fetchone()
            total = int(counts["total"])
            terminal_count = int(counts["terminal_count"])
            retryable_failed_count = len(
                self._retryable_failed_rows(conn, lane=lane, lanes=lanes, query=query, allowed_kinds=allowed_kinds)
            )
            pages = max(1, (total + page_size - 1) // page_size)
            page = min(page, pages)
            rows = conn.execute(
                "SELECT id,kind,status,progress,message,attempts,created_at,started_at,finished_at,error,"
                f"heartbeat_at,pause_reason,cancel_requested,diagnostics_json,payload_json FROM jobs{where} "
                f"ORDER BY {job_sort_clause(sort)} LIMIT ? OFFSET ?",
                (*parameters, page_size, (page - 1) * page_size),
            ).fetchall()
            items = self._attach_video_titles(conn, [self._public(row) for row in rows])
        return {
            "items": items,
            "page": page,
            "page_size": page_size,
            "total": total,
            "pages": pages,
            "retryable_failed_count": retryable_failed_count,
            "terminal_count": terminal_count,
        }

    def _retryable_failed_rows(
        self,
        conn,
        *,
        lane: str | None = None,
        lanes: Iterable[str] | None = None,
        query: str | None = None,
        lock: bool = False,
        allowed_kinds: frozenset[str] | None = None,
    ):
        filters = ["j.status='failed'"]
        parameters: list[object] = []
        kinds = lane_kinds(lane, lanes)
        filters.append("j.kind<>'search_request'")
        if allowed_kinds is not None:
            kinds = allowed_kinds if kinds is None else kinds & allowed_kinds
        if kinds == frozenset():
            filters.append("1=0")
            kinds = None
        if kinds is not None:
            placeholders = ",".join("?" for _ in kinds)
            filters.append(f"j.kind IN ({placeholders})")
            parameters.extend(sorted(kinds))
        search_filters, search_parameters = job_search_filters(query, alias="j")
        filters.extend(search_filters)
        parameters.extend(search_parameters)
        filters.append(self._current_failure("j"))
        suffix = " FOR UPDATE OF j SKIP LOCKED" if lock else ""
        rows = conn.execute(
            "SELECT j.id,j.kind,j.payload_json,j.dedupe_key,j.priority,j.created_at FROM jobs j WHERE "
            f"{' AND '.join(filters)} ORDER BY j.created_at,j.id{suffix}",
            parameters,
        ).fetchall()
        result = []
        for row in rows:
            if row["kind"] not in self.handlers:
                continue
            try:
                payload = json.loads(row["payload_json"])
            except (TypeError, json.JSONDecodeError):
                continue
            if isinstance(payload, dict):
                result.append((row, payload))
        return result

    def retry_failed(self, *, lane: str | None = None, lanes: Iterable[str] | None = None,
                     allowed_kinds: frozenset[str] | None = None) -> dict:
        """Retry the latest unresolved failure for each logical task."""

        selected = [name for name in (lanes or ()) if name in LANE_KINDS]
        if lane is not None and lane not in LANE_KINDS:
            raise ValueError("未知的后台任务通道")
        if lanes is not None and len(selected) != len(list(lanes)):
            raise ValueError("未知的后台任务通道")
        retried_ids: list[str] = []
        with self.db.transaction() as conn:
            rows = self._retryable_failed_rows(conn, lane=lane, lanes=selected, lock=True, allowed_kinds=allowed_kinds)
            for row, payload in rows:
                retried_ids.append(
                    self.enqueue(
                        row["kind"],
                        payload,
                        dedupe_key=self._retry_key(row, payload),
                        priority=int(row["priority"]),
                        connection=conn,
                    )
                )
        return {
            "lane": lane or ("+".join(selected) or "all"),
            "retried": len(retried_ids),
            "skipped": 0,
            "job_ids": retried_ids,
        }

    @staticmethod
    def _retry_key(row, payload: dict) -> str:
        if row["dedupe_key"]:
            return row["dedupe_key"]
        identity = json.dumps(payload, sort_keys=True, separators=(",", ":"))
        return f"retry:{row['kind']}:{hashlib.sha256(identity.encode()).hexdigest()}"

    def retry(self, job_id: str) -> str:
        with self.db.transaction() as conn:
            row = conn.execute("SELECT * FROM jobs WHERE id=? FOR UPDATE", (job_id,)).fetchone()
            if row is None:
                raise KeyError(job_id)
            if row["status"] != "failed" or row["kind"] not in self.handlers:
                raise ValueError("该任务当前不可重试")
            try:
                payload = json.loads(row["payload_json"])
            except (TypeError, ValueError):
                raise ValueError("原任务参数损坏，无法重试") from None
            if not isinstance(payload, dict):
                raise ValueError("原任务参数损坏，无法重试")
            newer = conn.execute(
                f"SELECT newer.id,newer.status FROM jobs j JOIN jobs newer ON {self._same_task('j', 'newer')} "
                "WHERE j.id=? AND newer.id<>j.id AND (newer.status IN ('queued','running') "
                "OR (newer.created_at,newer.id)>(j.created_at,j.id)) "
                "ORDER BY (newer.status IN ('queued','running')) DESC,newer.created_at DESC,newer.id DESC LIMIT 1",
                (job_id,),
            ).fetchone()
            if newer:
                if newer["status"] in {"queued", "running"}:
                    return newer["id"]
                raise ValueError("该失败已被后续任务取代")
            return self.enqueue(
                row["kind"], payload, dedupe_key=self._retry_key(row, payload),
                priority=int(row["priority"]), connection=conn,
            )

    def update(self, job_id: str, progress: float, message: str = "") -> None:
        value = min(max(progress, 0), 1)
        now = time.monotonic()
        with self._progress_guard:
            previous_at, previous_value = self._progress_state.get(job_id, (0.0, -1.0))
            if value < 1 and now - previous_at < 2 and abs(value - previous_value) < 0.01:
                return
        try:
            self.db.write_with_retry(
                lambda conn: conn.execute(
                    "UPDATE jobs SET progress=?,message=?,heartbeat_at=? WHERE id=?",
                    (value, message[:500], utcnow(), job_id),
                ),
                timeout_seconds=5,
            )
        except DatabaseTransientError:
            logger.warning("skipped progress update after a transient PostgreSQL conflict for job %s", job_id)
        else:
            with self._progress_guard:
                self._progress_state[job_id] = (now, value)
            if self.events is not None:
                self.events.publish("jobs", job_id=job_id, action="progress", progress=value)

    def set_diagnostics(self, job_id: str, diagnostics: dict) -> None:
        """Persist privacy-safe inference metadata for task and UI diagnostics."""

        safe = {
            str(key): value
            for key, value in dict(diagnostics or {}).items()
            if key
            in {
                "requested_device",
                "actual_device",
                "fallback_scope",
                "fallback_reason",
            }
        }
        payload = json.dumps(safe, ensure_ascii=False, separators=(",", ":"), default=str)
        try:
            self.db.write_with_retry(
                lambda conn: conn.execute(
                    "UPDATE jobs SET diagnostics_json=?,heartbeat_at=? WHERE id=?",
                    (payload, utcnow(), job_id),
                ),
                timeout_seconds=5,
            )
        except DatabaseTransientError:
            # Diagnostics improve observability but are not part of the media
            # result. A short PostgreSQL conflict must not turn an otherwise
            # successful inference into a failed background job.
            logger.warning("skipped diagnostics update after a transient PostgreSQL conflict for job %s", job_id)

    def set_pause_reason(self, job_id: str, reason: str | None) -> None:
        now = time.monotonic()
        with self._progress_guard:
            previous = self._pause_state.get(job_id)
            if previous and previous[0] == reason and now - previous[1] < 15:
                return
        try:
            self.db.write_with_retry(
                lambda conn: conn.execute(
                    "UPDATE jobs SET pause_reason=?,heartbeat_at=?,message=coalesce(?,message) WHERE id=?",
                    (reason, utcnow(), reason, job_id),
                ),
                timeout_seconds=5,
            )
        except DatabaseTransientError:
            logger.warning("skipped pause heartbeat after a transient PostgreSQL conflict for job %s", job_id)
        else:
            with self._progress_guard:
                self._pause_state[job_id] = (reason, now)

    def _clear_runtime_state(self, job_id: str) -> None:
        with self._progress_guard:
            self._progress_state.pop(job_id, None)
            self._pause_state.pop(job_id, None)

    async def _write_critical(self, operation):
        """Persist a job state transition without blocking the ASGI loop.

        PostgreSQL can abort a transaction on a deadlock or serialization
        conflict. Keep retrying the complete state transition on a worker
        thread instead of killing a lane worker or blocking the ASGI loop.
        """

        while True:
            try:
                return await asyncio.to_thread(
                    self.db.write_with_retry,
                    operation,
                    timeout_seconds=5,
                )
            except DatabaseTransientError:
                if self._stopping.is_set():
                    return None
                logger.warning("retrying a job state after a transient PostgreSQL conflict")
                try:
                    await asyncio.wait_for(self._stopping.wait(), timeout=self.poll_seconds)
                except TimeoutError:
                    pass

    @staticmethod
    def _requeue_transient_job(conn, job_id: str) -> float:
        row = conn.execute(
            "SELECT attempts,cancel_requested FROM jobs WHERE id=?",
            (job_id,),
        ).fetchone()
        if row is None:
            return 0
        if row["cancel_requested"]:
            conn.execute(
                "UPDATE jobs SET status='cancelled',lease_owner=NULL,pause_reason=NULL,"
                "finished_at=?,heartbeat_at=?,message='已取消' WHERE id=?",
                (utcnow(), utcnow(), job_id),
            )
            return 0
        attempts = max(1, int(row["attempts"] or 1))
        delay = float(min(30, 5 * (2 ** min(attempts - 1, 3))))
        run_after = datetime.now(UTC) + timedelta(seconds=delay)
        conn.execute(
            "UPDATE jobs SET status='queued',run_after=?,started_at=NULL,finished_at=NULL,error=NULL,"
            "lease_owner=NULL,heartbeat_at=?,pause_reason=NULL,"
            "message='数据库事务冲突，已自动恢复，稍后重试' WHERE id=?",
            (run_after.isoformat(), utcnow(), job_id),
        )
        return delay

    @staticmethod
    def _finish_failed(conn, job_id: str, error: str) -> None:
        """Finish a worker failure without overriding a concurrent cancellation.

        Video deletion deliberately removes the database row and remote object
        immediately after requesting cancellation.  A running media handler can
        therefore observe ``video missing`` before reaching its next checkpoint.
        Resolve the final state atomically so that the already-committed cancel
        request wins over that expected teardown error.
        """

        now = utcnow()
        conn.execute(
            "UPDATE jobs SET status=CASE WHEN cancel_requested=1 THEN 'cancelled' ELSE 'failed' END,"
            "error=CASE WHEN cancel_requested=1 THEN NULL ELSE ? END,finished_at=?,pause_reason=NULL,"
            "lease_owner=NULL,heartbeat_at=?,message=CASE WHEN cancel_requested=1 THEN '已取消' ELSE message END "
            "WHERE id=?",
            (error, now, now, job_id),
        )

    @staticmethod
    def _finish_retry(conn, job_id: str, run_after: str, message: str) -> None:
        """Requeue a retry unless a concurrent caller has cancelled the job."""

        now = utcnow()
        conn.execute(
            "UPDATE jobs SET status=CASE WHEN cancel_requested=1 THEN 'cancelled' ELSE 'queued' END,"
            "run_after=?,started_at=NULL,"
            "finished_at=CASE WHEN cancel_requested=1 THEN ? ELSE NULL END,error=NULL,lease_owner=NULL,"
            "heartbeat_at=?,pause_reason=NULL,"
            "message=CASE WHEN cancel_requested=1 THEN '已取消' ELSE ? END WHERE id=?",
            (run_after, now, now, message, job_id),
        )

    @staticmethod
    def _finish_completed(conn, job_id: str) -> None:
        """Commit success unless cancellation was requested before finalization."""

        now = utcnow()
        conn.execute(
            "UPDATE jobs SET status=CASE WHEN cancel_requested=1 THEN 'cancelled' ELSE 'completed' END,"
            "progress=CASE WHEN cancel_requested=1 THEN progress ELSE 1 END,finished_at=?,pause_reason=NULL,"
            "lease_owner=NULL,heartbeat_at=?,error=NULL,"
            "message=CASE WHEN cancel_requested=1 THEN '已取消' ELSE message END WHERE id=?",
            (now, now, job_id),
        )

    @staticmethod
    def _finish_cancelled(conn, job_id: str) -> None:
        """Finish a cancellation unless its request was concurrently rolled back.

        Deletion compensation can clear ``cancel_requested`` after a running
        worker has already left its checkpoint. In that race the payload is
        still valid again, so return the job to the queue instead of committing
        a stale cancelled state after ``restore_cancelled`` has completed.
        """

        now = utcnow()
        conn.execute(
            "UPDATE jobs SET status=CASE WHEN cancel_requested=1 THEN 'cancelled' ELSE 'queued' END,"
            "started_at=CASE WHEN cancel_requested=1 THEN started_at ELSE NULL END,"
            "finished_at=CASE WHEN cancel_requested=1 THEN ? ELSE NULL END,lease_owner=NULL,"
            "heartbeat_at=?,pause_reason=NULL,error=NULL,"
            "message=CASE WHEN cancel_requested=1 THEN '已取消' ELSE '取消已回滚，任务重新排队' END "
            "WHERE id=?",
            (now, now, job_id),
        )

    def _job_state(self, job_id: str):
        with self.db.read() as conn:
            return conn.execute("SELECT kind,status,cancel_requested FROM jobs WHERE id=?", (job_id,)).fetchone()

    def _cancel_requested(self, job_id: str) -> bool:
        row = self._job_state(job_id)
        # Direct service-level maintenance/tests may use an ephemeral progress
        # id. A missing row is not a cancellation signal; real worker jobs are
        # retained for their full lifecycle.
        return bool(row and row["cancel_requested"])

    def checkpoint(self, job_id: str, message: str | None = None, *, persist: bool = True) -> None:
        state = self._job_state(job_id)
        if state and state["cancel_requested"]:
            raise JobCancelled("任务已取消")

        def paused(reason: str) -> None:
            self.set_pause_reason(job_id, reason)

        def resumed() -> None:
            self.set_pause_reason(job_id, None)

        # Resource pressure must only park work that has actually been leased
        # by the background worker. Direct maintenance calls and service-level
        # tests can legitimately use a queued or ephemeral progress id and
        # must not wait forever merely because their temporary filesystem is
        # smaller than the NAS reserve policy.
        if self.governor is not None and state is not None and state["status"] == "running":
            self.governor.wait_sync(
                lane=job_lane(state["kind"]),
                paused=paused,
                resumed=resumed,
                cancelled=lambda: self._cancel_requested(job_id) or self._stopping.is_set(),
            )
        if self._cancel_requested(job_id):
            raise JobCancelled("任务已取消")
        if persist:
            try:
                self.db.write_with_retry(
                    lambda conn: conn.execute(
                        "UPDATE jobs SET pause_reason=NULL,heartbeat_at=?,message=coalesce(?,message) WHERE id=?",
                        (utcnow(), message, job_id),
                    ),
                    timeout_seconds=5,
                )
            except DatabaseTransientError:
                logger.warning("skipped checkpoint heartbeat after a transient conflict for job %s", job_id)

    def request_cancel(self, job_id: str) -> None:
        with self.db.transaction() as conn:
            row = conn.execute("SELECT kind,status FROM jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                raise KeyError(job_id)
            if row["kind"] == "backup_export" and row["status"] == "running":
                raise ValueError("备份已经开始生成，不能中途取消")
            if row["status"] == "queued":
                now = utcnow()
                conn.execute(
                    "UPDATE jobs SET status='cancelled',cancel_requested=1,finished_at=?,message='已取消' WHERE id=?",
                    (now, job_id),
                )
                if row["kind"] == "backup_export":
                    conn.execute(
                        "UPDATE backup_exports SET status='failed',secret_blob=NULL,error='备份任务已取消',"
                        "finished_at=? WHERE id IN (SELECT resource_id FROM job_resources "
                        "WHERE job_id=? AND resource_type='backup')",
                        (now, job_id),
                    )
            elif row["status"] == "running":
                conn.execute("UPDATE jobs SET cancel_requested=1,message='正在安全停止' WHERE id=?", (job_id,))
            else:
                raise ValueError("该任务已经结束")
        if row["kind"] == "set_video_cover" and row["status"] == "queued" and getattr(self, "cover_cancelled", None):
            self.cover_cancelled(job_id)
        if self.events is not None:
            self.events.publish("jobs", job_id=job_id, action="cancel")

    def cancel_by_kind(self, kind: str) -> list[str]:
        with self.db.transaction() as conn:
            rows = conn.execute(
                "SELECT id,status FROM jobs WHERE kind=? AND status IN ('queued','running') ORDER BY created_at",
                (kind,),
            ).fetchall()
            cancelled: list[str] = []
            for row in rows:
                if row["status"] == "queued":
                    conn.execute(
                        "UPDATE jobs SET status='cancelled',cancel_requested=1,finished_at=?,"
                        "message='模型安装优先，已取消' WHERE id=?",
                        (utcnow(), row["id"]),
                    )
                else:
                    conn.execute(
                        "UPDATE jobs SET cancel_requested=1,message='模型安装优先，正在停止' WHERE id=?",
                        (row["id"],),
                    )
                cancelled.append(row["id"])
        return cancelled

    def cancel_for_video(
        self,
        video_id: str,
        *,
        exclude_job_ids: set[str] | None = None,
        connection=None,
    ) -> list[str]:
        excluded = exclude_job_ids or set()

        def cancel(conn) -> list[str]:
            rows = conn.execute(
                "SELECT DISTINCT j.id,j.status FROM jobs j JOIN job_resources r ON r.job_id=j.id "
                "WHERE r.resource_type='video' AND r.resource_id=? AND j.status IN ('queued','running')",
                (video_id,),
            ).fetchall()
            cancelled: list[str] = []
            now = utcnow()
            for row in rows:
                if row["id"] in excluded:
                    continue
                if row["status"] == "queued":
                    changed = conn.execute(
                        "UPDATE jobs SET status='cancelled',cancel_requested=1,finished_at=?,message='已取消' "
                        "WHERE id=? AND status='queued'",
                        (now, row["id"]),
                    ).rowcount
                else:
                    changed = conn.execute(
                        "UPDATE jobs SET cancel_requested=1,message='正在安全停止' WHERE id=? AND status='running'",
                        (row["id"],),
                    ).rowcount
                if changed:
                    cancelled.append(row["id"])
            return cancelled

        if connection is not None:
            return cancel(connection)
        with self.db.transaction() as conn:
            return cancel(conn)

    def restore_cancelled(self, job_ids: list[str]) -> int:
        """Undo a deletion-time cancellation after the delete is compensated.

        Queued jobs are returned to the queue with their original payload and
        priority. A running worker may already have observed the cancellation,
        so both the still-running and just-cancelled states are handled.
        Completed/failed jobs are intentionally left as historical truth.
        """

        identifiers = list(dict.fromkeys(str(value) for value in job_ids if value))
        if not identifiers:
            return 0
        placeholders = ",".join("?" for _ in identifiers)
        with self.db.transaction() as conn:
            restored = conn.execute(
                f"UPDATE jobs SET status=CASE WHEN status='cancelled' THEN 'queued' ELSE status END,"
                "cancel_requested=0,finished_at=CASE WHEN status='cancelled' THEN NULL ELSE finished_at END,"
                "lease_owner=CASE WHEN status='cancelled' THEN NULL ELSE lease_owner END,"
                "pause_reason=NULL,error=CASE WHEN status='cancelled' THEN NULL ELSE error END,"
                "message=CASE WHEN status='cancelled' THEN '删除已回滚，任务重新排队' ELSE message END "
                f"WHERE id IN ({placeholders}) AND status IN ('queued','running','cancelled')",
                identifiers,
            ).rowcount
        return int(restored)

    def delete(self, job_id: str) -> None:
        """删除一条终态任务。执行中/排队中的任务必须先取消（ValueError → 409）。"""

        with self.db.transaction() as conn:
            row = conn.execute("SELECT status FROM jobs WHERE id=?", (job_id,)).fetchone()
            if row is None:
                raise KeyError(job_id)
            if row["status"] not in JOB_TERMINAL_STATUSES:
                raise ValueError("任务尚未结束，请先取消再删除")
            conn.execute("DELETE FROM jobs WHERE id=?", (job_id,))

    def purge(
        self,
        *,
        scope: str = "terminal",
        older_than_days: int | None = None,
        dry_run: bool = False,
        allowed_kinds: frozenset[str] | None = None,
    ) -> dict:
        """按范围清理终态任务（dry_run 时只预览，job_ids 最多 50 条）。

        永不删除 queued/running；也永不删除 dedupe_key 仍有存活（queued/running）兄弟的行 ——
        那些行是去重的锚点，删掉会让同一个任务被重复排队。
        """

        statuses = {
            "failed": ("failed",),
            "completed": ("completed",),
            "terminal": JOB_TERMINAL_STATUSES,
        }.get(scope)
        if statuses is None:
            raise ValueError(f"未知的清理范围：{scope}")
        placeholders = ",".join("?" for _ in statuses)
        filters = [f"status IN ({placeholders})", "kind<>'search_request'"]
        parameters: list[object] = list(statuses)
        if allowed_kinds is not None:
            marks = ",".join("?" for _ in allowed_kinds)
            filters.append(f"kind IN ({marks})" if marks else "1=0")
            parameters.extend(sorted(allowed_kinds))
        if older_than_days is not None:
            cutoff = (datetime.now(UTC) - timedelta(days=max(0, int(older_than_days)))).isoformat()
            filters.append("coalesce(finished_at,created_at)<?")
            parameters.append(cutoff)
        where = " WHERE " + " AND ".join(filters)
        with self.db.transaction() as conn:
            matched_rows = conn.execute(
                f"SELECT id,status,dedupe_key FROM jobs{where}",
                parameters,
            ).fetchall()
            live_keys = {
                row["dedupe_key"]
                for row in conn.execute(
                    "SELECT DISTINCT dedupe_key FROM jobs WHERE status IN ('queued','running') "
                    "AND dedupe_key IS NOT NULL"
                ).fetchall()
            }
            removable: list[str] = []
            skipped_active = 0
            for row in matched_rows:
                if row["status"] not in JOB_TERMINAL_STATUSES:
                    skipped_active += 1
                    continue
                if row["dedupe_key"] and row["dedupe_key"] in live_keys:
                    skipped_active += 1
                    continue
                removable.append(row["id"])
            removed = 0
            if not dry_run:
                for start in range(0, len(removable), 500):
                    chunk = removable[start : start + 500]
                    marks = ",".join("?" for _ in chunk)
                    removed += conn.execute(f"DELETE FROM jobs WHERE id IN ({marks})", chunk).rowcount
        return {
            "matched": len(matched_rows),
            "removed": int(removed),
            "skipped_active": skipped_active,
            # 任务行本身不占文件字节；保留这两个键是为了和上传清理的形状一致。
            "freed_bytes": 0,
            **({"job_ids": removable[:50]} if dry_run else {}),
        }

    def purge_expired(self) -> dict:
        """定时清理：按 settings.job_retention_days 清理终态任务（0 = 永不自动清理）。"""

        days = int(getattr(self.settings, "job_retention_days", 0) or 0)
        if days <= 0:
            return {"matched": 0, "removed": 0, "skipped_active": 0, "freed_bytes": 0}
        return self.purge(scope="terminal", older_than_days=days, dry_run=False)

    def recover_lost_heartbeats(
        self,
        *,
        periods: int = STALE_HEARTBEAT_PERIODS,
        period_seconds: float = HEARTBEAT_PERIOD_SECONDS,
    ) -> dict[str, int]:
        """心跳超时的 running 行 = 拥有它的进程已经丢失。

        还在重试预算内的重新排队（心跳归零，等下一个 worker 领走），超过预算的标记失败并写明原因。
        与 recover_stale 共用同一套状态字段，不另起一条并行路径。
        """

        cutoff = (datetime.now(UTC) - timedelta(seconds=periods * period_seconds)).isoformat()
        with self.db.transaction() as conn:
            rows = conn.execute(
                "SELECT id,attempts,kind,cancel_requested FROM jobs "
                "WHERE status='running' AND (heartbeat_at IS NULL OR heartbeat_at<?)",
                (cutoff,),
            ).fetchall()
            requeued = 0
            failed = 0
            for row in rows:
                if row["kind"] == "search_request" and row["cancel_requested"]:
                    self._finish_cancelled(conn, row["id"])
                    continue
                if int(row["attempts"] or 0) < LOST_PROCESS_MAX_ATTEMPTS:
                    conn.execute(
                        "UPDATE jobs SET status='queued',started_at=NULL,lease_owner=NULL,heartbeat_at=NULL,"
                        "pause_reason=NULL,message='进程丢失，已重新排队' WHERE id=? AND status='running'",
                        (row["id"],),
                    )
                    requeued += 1
                else:
                    conn.execute(
                        "UPDATE jobs SET status='failed',finished_at=?,lease_owner=NULL,heartbeat_at=?,"
                        "pause_reason=NULL,error='进程丢失，已标记失败',message='进程丢失，已标记失败' "
                        "WHERE id=? AND status='running'",
                        (utcnow(), utcnow(), row["id"]),
                    )
                    failed += 1
        return {"requeued": requeued, "failed": failed, "checked": len(rows)}

    def cleanup_history(self, *, completed_days: int = 30, failed_days: int = 90) -> dict[str, int]:
        completed_cutoff = (datetime.now(UTC) - timedelta(days=max(1, completed_days))).isoformat()
        failed_cutoff = (datetime.now(UTC) - timedelta(days=max(1, failed_days))).isoformat()
        with self.db.transaction() as conn:
            completed = conn.execute(
                "DELETE FROM jobs WHERE status IN ('completed','cancelled') AND coalesce(finished_at,created_at)<?",
                (completed_cutoff,),
            ).rowcount
            failed = conn.execute(
                "DELETE FROM jobs WHERE status='failed' AND coalesce(finished_at,created_at)<?",
                (failed_cutoff,),
            ).rowcount
        return {"completed_cancelled": int(completed), "failed": int(failed)}

    def recover_stale(self, stale_seconds: int = 300) -> int:
        cutoff = (datetime.now(UTC) - timedelta(seconds=stale_seconds)).isoformat()
        with self.db.transaction() as conn:
            return conn.execute(
                "UPDATE jobs SET "
                "status=CASE WHEN kind='search_request' AND cancel_requested=1 THEN 'cancelled' ELSE 'queued' END,"
                "finished_at=CASE WHEN kind='search_request' AND cancel_requested=1 THEN ? ELSE NULL END,"
                "started_at=NULL,lease_owner=NULL,heartbeat_at=NULL,pause_reason=NULL,"
                "message=CASE WHEN kind='search_request' AND cancel_requested=1 THEN '已取消' "
                "ELSE '应用重启，等待继续执行' END,cancel_requested=0 "
                "WHERE status='running' AND (lease_owner IS NULL OR heartbeat_at IS NULL OR heartbeat_at<? "
                "OR (kind<>'search_request' AND lease_owner NOT LIKE ?))",
                (utcnow(), cutoff, f"{self.owner}:%"),
            ).rowcount

    def _claim(
        self,
        *,
        lane: str | None = None,
        allowed_kinds: frozenset[str] | None = None,
        excluded_kinds: frozenset[str] = frozenset(),
    ) -> tuple[str, str, dict] | None:
        lane_name = lane or "ai"
        if lane and allowed_kinds is None:
            allowed_kinds = LANE_KINDS[lane]
        if self.governor is not None:
            reason = self.governor.pressure_reason(lane=lane_name)
            if reason:
                if lane_name == "cover":
                    with self.db.transaction() as conn:
                        conn.execute(
                            "UPDATE jobs SET pause_reason=?,message=? WHERE kind='set_video_cover' AND status='queued'",
                            (reason, reason),
                        )
                return None
        filters = ["status='queued'", "cancel_requested=0", "run_after<=?"]
        parameters: list[str] = [utcnow()]
        if allowed_kinds:
            placeholders = ",".join("?" for _ in allowed_kinds)
            filters.append(f"kind IN ({placeholders})")
            parameters.extend(sorted(allowed_kinds))
        if excluded_kinds:
            placeholders = ",".join("?" for _ in excluded_kinds)
            filters.append(f"kind NOT IN ({placeholders})")
            parameters.extend(sorted(excluded_kinds))
        with self.db.transaction() as conn:
            if lane_name == "search":
                conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("search-lane-claim",))
                if conn.execute("SELECT 1 FROM jobs WHERE kind='search_request' AND status='running'").fetchone():
                    return None
            row = conn.execute(
                f"SELECT id,kind,payload_json FROM jobs WHERE {' AND '.join(filters)} "
                "ORDER BY priority,created_at LIMIT 1 FOR UPDATE SKIP LOCKED",
                parameters,
            ).fetchone()
            if not row:
                return None
            changed = conn.execute(
                "UPDATE jobs SET status='running',started_at=?,attempts=attempts+1,lease_owner=?,"
                "heartbeat_at=?,pause_reason=NULL WHERE id=? AND status='queued' AND cancel_requested=0",
                (utcnow(), f"{self.owner}:{lane_name}", utcnow(), row["id"]),
            ).rowcount
            if not changed:
                return None
        return row["id"], row["kind"], json.loads(row["payload_json"])

    async def _execute_claimed(self, job_id: str, kind: str, payload: dict) -> None:
        handler = self.handlers.get(kind)
        if handler is None:
            error = f"没有任务处理器：{kind}"
            await self._write_critical(
                lambda conn, error=error, job_id=job_id: self._finish_failed(conn, job_id, error)
            )
            self._clear_runtime_state(job_id)
            return
        try:
            gate = getattr(self, "storage_gate", None)
            admitted = gate is None or gate.enter()
            if not admitted:
                raise JobRetry("存储迁移中，等待文件目录切换", delay_seconds=3)
            await asyncio.to_thread(self.checkpoint, job_id)
            await handler(job_id, payload)
        except JobCancelled:
            await self._write_critical(lambda conn, job_id=job_id: self._finish_cancelled(conn, job_id))
        except JobRetry as exc:
            run_after = datetime.now(UTC) + timedelta(seconds=exc.delay_seconds)
            retry_message = str(exc)[:500]
            await self._write_critical(
                lambda conn, run_after=run_after, retry_message=retry_message, job_id=job_id: self._finish_retry(
                    conn, job_id, run_after.isoformat(), retry_message
                )
            )
        except DatabaseTransientError:
            delay = await self._write_critical(lambda conn, job_id=job_id: self._requeue_transient_job(conn, job_id))
            logger.warning(
                "job %s hit a transient PostgreSQL conflict and was requeued for %.0fs",
                job_id,
                delay or 0,
            )
        except asyncio.CancelledError:

            def release(conn, job_id=job_id):
                state = conn.execute("SELECT cancel_requested FROM jobs WHERE id=?", (job_id,)).fetchone()
                if state and state["cancel_requested"]:
                    conn.execute(
                        "UPDATE jobs SET status='cancelled',lease_owner=NULL,pause_reason=NULL,"
                        "finished_at=?,message='已取消' WHERE id=?",
                        (utcnow(), job_id),
                    )
                else:
                    conn.execute(
                        "UPDATE jobs SET status='queued',started_at=NULL,lease_owner=NULL,heartbeat_at=NULL,"
                        "pause_reason=NULL WHERE id=?",
                        (job_id,),
                    )

            await self._write_critical(release)
            raise
        except Exception as exc:
            logger.exception("job %s failed", job_id)
            # Full exception details belong in the service log. API clients
            # receive a short, actionable message without leaking paths,
            # credentials or an implementation traceback.
            error = str(exc).strip()[:1000] or "任务执行失败，请查看服务日志"
            await self._write_critical(
                lambda conn, error=error, job_id=job_id: self._finish_failed(conn, job_id, error)
            )
        else:
            await self._write_critical(lambda conn, job_id=job_id: self._finish_completed(conn, job_id))
        finally:
            if gate is not None and admitted:
                gate.leave()
            if kind == "set_video_cover" and getattr(self, "cover_cancelled", None):
                try:
                    await asyncio.to_thread(self.cover_cancelled, job_id)
                except Exception:
                    logger.exception("Unable to clean cancelled cover job %s", job_id)
            self._clear_runtime_state(job_id)
            if self.events is not None:
                self.events.publish("jobs", job_id=job_id, action="finished")

    async def run(
        self,
        *,
        lane: str | None = None,
        allowed_kinds: frozenset[str] | None = None,
        excluded_kinds: frozenset[str] = frozenset(),
    ) -> None:
        if lane and allowed_kinds is None:
            allowed_kinds = LANE_KINDS[lane]
        while not self._stopping.is_set():
            try:
                claimed = await asyncio.to_thread(
                    self._claim,
                    lane=lane,
                    allowed_kinds=allowed_kinds,
                    excluded_kinds=excluded_kinds,
                )
            except DatabaseTransientError:
                logger.warning("job lane %s is retrying after a PostgreSQL conflict", lane or "ai")
                try:
                    await asyncio.wait_for(self._stopping.wait(), timeout=self.poll_seconds)
                except TimeoutError:
                    pass
                continue
            except Exception:
                logger.exception("Unexpected claim failure in lane %s", lane)
                await asyncio.sleep(5)
                continue
            if not claimed:
                try:
                    await asyncio.wait_for(self._stopping.wait(), timeout=self.poll_seconds)
                except TimeoutError:
                    pass
                continue
            try:
                await self._execute_claimed(*claimed)
            except Exception:
                # Leave unresolved leases to recover_lost_heartbeats. Never
                # overwrite a result committed before notification failed.
                logger.exception("Worker %s failed after claiming %s", lane, claimed[0])
                await asyncio.sleep(5)

    def stop(self) -> None:
        self._stopping.set()
