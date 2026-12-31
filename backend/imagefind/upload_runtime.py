"""Per-process admission and worker isolation for HTTP chunk uploads."""

import asyncio
import threading
import time
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager

from fastapi import HTTPException


class UploadRuntime:
    def __init__(self, settings):
        self.pool = ThreadPoolExecutor(settings.upload_workers, thread_name_prefix="imagefind-upload")
        self.limit = settings.upload_max_inflight
        self.per_task = settings.upload_max_inflight_per_task
        self.budget = settings.upload_memory_budget_mb * 1024**2
        self.chunk_size = max(1, settings.upload_chunk_mb) * 1024**2
        self.lock = threading.RLock()
        self.active = Counter()
        self.used = 0
        self.slow_until = 0.0
        if self.chunk_size > self.budget:
            raise ValueError("upload_memory_budget_mb 必须至少容纳一个分块")
        self.per_task = min(self.limit, self.per_task, self.budget // self.chunk_size)

    def feedback(self):
        with self.lock:
            pressure = max(self.used / self.budget, self.active.total() / self.limit)
            full = self.used + self.chunk_size > self.budget or self.active.total() >= self.limit
            busy = pressure >= 0.75 or time.monotonic() < self.slow_until
            return dict(
                load_level="overloaded" if full else "busy" if busy else "normal",
                recommended_parallel=0 if full else 1 if busy else self.per_task,
                retry_after_ms=1000 if full else 0,
            )

    def busy(self):
        raise HTTPException(429, {"code": "UPLOAD_BUSY", "retryable": True}, headers={"Retry-After": "1"})

    @contextmanager
    def reserve(self, key):
        with self.lock:
            if self.active.total() >= self.limit or self.active[key] >= self.per_task:
                self.busy()
            self.active[key] += 1
        size = 0

        def allocate(n):
            nonlocal size
            with self.lock:
                if n > self.budget:
                    raise HTTPException(413, "分块超过服务端内存预算")
                if self.used + n > self.budget:
                    self.busy()
                self.used += n
                size += n

        try:
            yield allocate
        finally:
            with self.lock:
                self.used -= size
                self.active[key] -= 1
                if not self.active[key]:
                    del self.active[key]

    async def run(self, func, *args):
        started = time.monotonic()
        future = asyncio.get_running_loop().run_in_executor(self.pool, func, *args)
        # Cancelling the HTTP task cannot stop an already running worker.
        try:
            return await asyncio.shield(future)
        except asyncio.CancelledError:
            while not future.done():
                try:
                    await asyncio.shield(future)
                except asyncio.CancelledError:
                    continue
            raise
        finally:
            if time.monotonic() - started >= 1:
                with self.lock:
                    self.slow_until = time.monotonic() + 5
