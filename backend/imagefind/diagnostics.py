from __future__ import annotations

import asyncio
import math
import threading
import time
from collections import deque
from pathlib import Path
from typing import Any

from starlette.types import ASGIApp, Message, Receive, Scope, Send

from .database import utcnow


def _is_streaming_path(path: str) -> bool:
    """长连接端点（SSE）：不纳入慢请求统计。"""

    return ("/v1/events" in path) or path.endswith("/events")


class Diagnostics:
    def __init__(self) -> None:
        self._guard = threading.Lock()
        self._requests: deque[dict[str, Any]] = deque(maxlen=200)
        self._sse_requests: deque[dict[str, Any]] = deque(maxlen=50)
        self._active_sse = 0
        self._loop_lag_ms = 0.0
        self._loop_max_lag_ms = 0.0

    def record_request(
        self, method: str, path: str, status: int, duration_ms: float, *, stream_end: str | None = None
    ) -> None:
        with self._guard:
            window = self._sse_requests if _is_streaming_path(path) else self._requests
            window.append(
                {
                    "method": method,
                    "path": path,
                    "status": status,
                    "duration_ms": round(duration_ms, 2),
                    "at": time.time(),
                    **({"stream_end": stream_end} if stream_end is not None else {}),
                }
            )

    def stream_opened(self) -> None:
        with self._guard:
            self._active_sse += 1

    def stream_closed(self) -> None:
        with self._guard:
            self._active_sse = max(0, self._active_sse - 1)

    async def monitor(self, stopping: asyncio.Event) -> None:
        interval = 1.0
        expected = time.monotonic() + interval
        while not stopping.is_set():
            try:
                await asyncio.wait_for(stopping.wait(), timeout=interval)
                break
            except TimeoutError:
                pass
            now = time.monotonic()
            lag = max(0.0, (now - expected) * 1000)
            expected = now + interval
            with self._guard:
                self._loop_lag_ms = lag
                self._loop_max_lag_ms = max(self._loop_max_lag_ms, lag)

    @staticmethod
    def _rss_bytes() -> int:
        try:
            for line in Path("/proc/self/status").read_text(encoding="utf-8").splitlines():
                if line.startswith("VmRSS:"):
                    return int(line.split()[1]) * 1024
        except (OSError, ValueError, IndexError):
            pass
        return 0

    def status(self) -> dict[str, Any]:
        with self._guard:
            ordinary = list(self._requests)
            streams = list(self._sse_requests)
            requests = sorted([*ordinary, *streams], key=lambda item: item["at"])
            active_sse = self._active_sse
            lag = self._loop_lag_ms
            max_lag = self._loop_max_lag_ms
        durations = sorted(float(item["duration_ms"]) for item in ordinary)
        p95_index = max(0, math.ceil(len(durations) * 0.95) - 1)
        return {
            "process_rss_bytes": self._rss_bytes(),
            "event_loop_lag_ms": round(lag, 2),
            "event_loop_max_lag_ms": round(max_lag, 2),
            "request_count_window": len(ordinary),
            "sse_count_window": len(streams),
            "sse_active_connections": active_sse,
            "recent_sse": streams[-20:],
            "request_p95_ms": durations[p95_index] if durations else 0,
            # /v1/events 是长连接 SSE：它的"耗时"等于连接存活时间，会把慢请求指标彻底带偏。
            # 这类流单独分类，不参与 slow_requests。
            "slow_requests": [
                item for item in requests if item["duration_ms"] >= 1000 and not _is_streaming_path(str(item["path"]))
            ][-30:],
            "recent_errors": [item for item in requests if item["status"] >= 500][-20:],
        }


class MaintenanceState:
    """定时清理/清理最近一次运行的时间与数量（/v1/system/diagnostics 直接读它）。"""

    def __init__(self) -> None:
        self._guard = threading.Lock()
        self._state: dict[str, Any] = {
            "last_upload_cleanup_at": None,
            "last_upload_cleanup_removed": 0,
            "last_job_purge_at": None,
            "last_job_purge_removed": 0,
            "last_lost_process_recovery_at": None,
            "last_lost_process_requeued": 0,
            "last_lost_process_failed": 0,
        }

    def record_upload_cleanup(self, removed: int) -> None:
        with self._guard:
            self._state["last_upload_cleanup_at"] = utcnow()
            self._state["last_upload_cleanup_removed"] = int(removed)

    def record_job_purge(self, removed: int) -> None:
        with self._guard:
            self._state["last_job_purge_at"] = utcnow()
            self._state["last_job_purge_removed"] = int(removed)

    def record_lost_process_recovery(self, requeued: int, failed: int) -> None:
        with self._guard:
            self._state["last_lost_process_recovery_at"] = utcnow()
            self._state["last_lost_process_requeued"] = int(requeued)
            self._state["last_lost_process_failed"] = int(failed)

    def status(self) -> dict[str, Any]:
        with self._guard:
            return dict(self._state)


class ObservabilityMiddleware:
    SECURITY_HEADERS = (
        (b"x-content-type-options", b"nosniff"),
        (b"referrer-policy", b"same-origin"),
        (b"permissions-policy", b"camera=(), microphone=(), geolocation=()"),
        (
            b"content-security-policy",
            b"default-src 'self'; script-src 'self' 'unsafe-inline'; style-src 'self' 'unsafe-inline'; "
            b"img-src 'self' data: blob:; media-src 'self' blob: https:; connect-src 'self' https:; "
            b"font-src 'self'; frame-ancestors 'self'",
        ),
    )

    def __init__(self, app: ASGIApp, diagnostics: Diagnostics):
        self.app = app
        self.diagnostics = diagnostics

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return
        streaming = _is_streaming_path(str(scope.get("path", "")))
        if streaming:
            self.diagnostics.stream_opened()
        started = time.monotonic()
        status = 500

        async def observed(message: Message) -> None:
            nonlocal status
            if message["type"] == "http.response.start":
                status = int(message["status"])
                headers = list(message.get("headers", []))
                existing = {name.lower() for name, _ in headers}
                headers.extend(header for header in self.SECURITY_HEADERS if header[0] not in existing)
                message = {**message, "headers": headers}
            await send(message)

        stream_end = "completed"
        try:
            await self.app(scope, receive, observed)
        except asyncio.CancelledError:
            stream_end = "cancelled"
            raise
        except Exception:
            stream_end = "error"
            raise
        finally:
            if streaming:
                self.diagnostics.stream_closed()
            duration_ms = (time.monotonic() - started) * 1000
            self.diagnostics.record_request(
                str(scope.get("method") or ""),
                str(scope.get("path") or "")[:500],
                status,
                duration_ms,
                stream_end=stream_end if streaming else None,
            )
