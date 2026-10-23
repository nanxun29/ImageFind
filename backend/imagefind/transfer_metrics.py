"""Stage-local byte rates. Persist the last snapshot, never credentials or payloads."""

from __future__ import annotations

import json
import threading
import time
from collections import deque


class TransferRates:
    def __init__(self):
        self._samples = {}
        self._lock = threading.Lock()

    def sample(self, key: str, phase: str, done: int, total: int) -> str:
        now = time.monotonic()
        with self._lock:
            previous_phase, points = self._samples.get(key, (phase, deque()))
            if phase != previous_phase or (points and done < points[-1][1]):
                points = deque()
            points.append((now, done))
            while len(points) > 2 and now - points[1][0] >= 8:
                points.popleft()
            speed = None
            if len(points) > 1 and now > points[0][0]:
                speed = max(0, (done - points[0][1]) / (now - points[0][0]))
            self._samples[key] = (phase, points)
            # Bound memory across long-running installations.
            if len(self._samples) > 2048:
                self._samples.pop(next(iter(self._samples)))
        return json.dumps(
            dict(
                transfer_phase=phase,
                transfer_done_bytes=done,
                transfer_total_bytes=total,
                transfer_speed=speed,
                transfer_sample_at=time.time(),
            )
        )


def public_metrics(row: dict, *, active: bool) -> dict:
    metrics = json.loads(row.pop("transfer_metrics_json", "{}") or "{}")
    if not active:
        metrics["transfer_speed"] = None
    elif metrics and time.time() - metrics.get("transfer_sample_at", 0) > 3:
        metrics["transfer_speed"] = 0
    return metrics
