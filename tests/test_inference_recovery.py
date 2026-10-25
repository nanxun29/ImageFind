import multiprocessing
import signal
import threading
import time
from types import SimpleNamespace

import imagefind.inference as module
import pytest
from imagefind.inference import InferenceBusy, InferenceCancelled, InferenceGate, InferenceSupervisor
from imagefind.search_timing import cancellation, interactive


def light_worker(conn, settings, idle):
    request = conn.recv()
    operation = request["operation"]
    if operation == "exit":
        conn.close()
        return
    if operation == "ignore":
        signal.signal(signal.SIGTERM, signal.SIG_IGN)
    if operation in {"hang", "ignore"}:
        while True:
            time.sleep(0.01)
    conn.send({"id": request["id"], "ok": True, "result": [1.0]})
    while True:
        time.sleep(0.01)


def supervisor(monkeypatch):
    monkeypatch.setattr(module, "_worker", light_worker)
    value = InferenceSupervisor(SimpleNamespace(resource_sample_seconds=0.01), SimpleNamespace())
    value._context = multiprocessing.get_context("fork")
    value.response_timeout = 0.15
    return value


@pytest.mark.parametrize("operation", ["hang", "ignore", "exit"])
def test_timeout_or_exit_reaps_before_cooldown_and_next_process(monkeypatch, operation):
    value = supervisor(monkeypatch)
    try:
        with pytest.raises(InferenceBusy if operation == "exit" else TimeoutError):
            value.call(operation)
        assert value._process is None
        assert value.status()["cooldown_seconds"] > 0
        with pytest.raises(InferenceBusy):
            value.call("ok")
        value._cooldown_until = 0
        assert value.call("ok") == [1.0]
    finally:
        value.close()


def test_refusing_to_die_keeps_tracking_and_cannot_spawn(monkeypatch):
    value = supervisor(monkeypatch)
    process = SimpleNamespace(
        pid=123, is_alive=lambda: True, terminate=lambda: None, kill=lambda: None, join=lambda **k: None
    )
    value._process = process
    assert not value._discard()
    assert value._process is process
    with pytest.raises(InferenceBusy):
        value.call("ok")
    assert value._process is process
    assert value.status()["phase"] == "reap_failed"


def test_status_and_matching_cancellation_remain_responsive(monkeypatch):
    value = supervisor(monkeypatch)
    value.response_timeout = 10
    cancelled = threading.Event()
    errors = []

    def run():
        token = cancellation.set(cancelled)
        try:
            value.call("hang")
        except Exception as error:
            errors.append(error)
        finally:
            cancellation.reset(token)

    thread = threading.Thread(target=run)
    thread.start()
    deadline = time.monotonic() + 3
    while not value.status()["running"] and time.monotonic() < deadline:
        time.sleep(0.01)
    start = time.monotonic()
    assert value.status()["running"]
    assert time.monotonic() - start < 0.1
    # Cancelling a different request has no effect on this request.
    threading.Event().set()
    assert thread.is_alive()
    cancelled.set()
    thread.join(4)
    assert not thread.is_alive() and isinstance(errors[0], InferenceCancelled)
    assert value._process is None


def test_cold_admission_and_two_low_samples_stop_execution(monkeypatch):
    value = supervisor(monkeypatch)
    sample = {"memory_total_bytes": 8 * 1024**3, "memory_available_bytes": 2 * 1024**3}
    value.governor = SimpleNamespace(
        sample=lambda: sample, policy=lambda: SimpleNamespace(memory_reserve_mb=512, memory_reserve_percent=10)
    )
    with pytest.raises(InferenceBusy):
        value.call("ok")
    assert value._process is None
    sample["memory_available_bytes"] = 4 * 1024**3
    checks = iter([True, False, False])
    value._memory_ok = lambda **k: next(checks)
    value.response_timeout = 3
    with pytest.raises(InferenceBusy):
        value.call("hang")
    assert value._process is None and value.status()["cooldown_seconds"] > 0


def test_interactive_queue_bound_and_timeout_remove_tickets():
    gate = InferenceGate(queue_timeout=0.15)
    gate.__enter__()
    errors = []

    def run():
        token = interactive.set(True)
        try:
            with gate:
                pass
        except InferenceBusy as error:
            errors.append(error)
        finally:
            interactive.reset(token)

    threads = [threading.Thread(target=run) for _ in range(3)]
    try:
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join(1)
        assert len(errors) == 3
        assert not gate._waiting[0]
    finally:
        gate.__exit__(None, None, None)
