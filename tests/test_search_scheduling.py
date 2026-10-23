import threading
import time

from imagefind.inference import InferenceGate, InferenceSupervisor
from imagefind.search_timing import interactive, search_trace, timings


def test_interactive_priority_is_fifo_and_cannot_starve_background():
    gate = InferenceGate(max_interactive=8)
    order = []
    gate.__enter__()

    def worker(name, priority):
        token = interactive.set(priority)
        try:
            with gate:
                order.append(name)
        finally:
            interactive.reset(token)

    threads = []
    for name, priority in [("background", False), *[(f"search-{index}", True) for index in range(6)]]:
        thread = threading.Thread(target=worker, args=(name, priority))
        thread.start()
        threads.append(thread)
        deadline = time.monotonic() + 2
        while sum(map(len, gate._waiting)) < len(threads) and time.monotonic() < deadline:
            time.sleep(0.001)
        assert sum(map(len, gate._waiting)) == len(threads)
    gate.__exit__(None, None, None)
    for thread in threads:
        thread.join(2)
        assert not thread.is_alive()
    assert order == ["search-0", "search-1", "search-2", "search-3", "background", "search-4", "search-5"]


def test_background_batches_yield_between_four_images():
    supervisor = object.__new__(InferenceSupervisor)
    supervisor._guard = InferenceGate()
    calls = []

    def execute(operation, **payload):
        calls.append(payload["paths"])
        return payload["paths"]

    supervisor._call_locked = execute
    with search_trace():
        result = supervisor.call("encode_images", paths=list(range(11)))
        assert "inference_queue_ms" in timings.get()
    assert result == list(range(11))
    assert list(map(len, calls)) == [4, 4, 3]
    assert timings.get() is None
    assert not interactive.get()


def test_gate_releases_after_inference_failure():
    gate = InferenceGate()
    try:
        with gate:
            raise ValueError("failed")
    except ValueError:
        pass
    with gate:
        assert gate._busy
