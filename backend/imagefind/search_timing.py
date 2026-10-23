"""Request-local timings and interactive inference priority, without query data."""

import logging
import time
from contextlib import contextmanager
from contextvars import ContextVar

cancellation = ContextVar("search_cancellation", default=None)
interactive = ContextVar("interactive_search", default=False)
timings = ContextVar("search_timings", default=None)
logger = logging.getLogger(__name__)


@contextmanager
def measure(stage):
    start = time.perf_counter()
    try:
        yield
    finally:
        values = timings.get()
        if values is not None:
            values[stage] = values.get(stage, 0) + (time.perf_counter() - start) * 1000


@contextmanager
def search_trace():
    values = {}
    token = timings.set(values)
    priority = interactive.set(True)
    try:
        with measure("total_ms"):
            yield
    finally:
        logger.info("search_timing %s", {key: round(value, 2) for key, value in values.items()})
        timings.reset(token)
        interactive.reset(priority)
