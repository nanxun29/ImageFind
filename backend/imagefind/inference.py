from __future__ import annotations

import gc
import logging
import os
import multiprocessing
import threading
import time
import traceback
import uuid
from multiprocessing.connection import Connection
from pathlib import Path
from typing import Any

from .accelerator import AcceleratorService
from .ai import EmbeddingService, FaceService, ModelUnavailable, OcrService
from .config import Settings
from .search_timing import cancellation, interactive, measure

logger = logging.getLogger(__name__)


class InferenceBusy(RuntimeError):
    pass


class InferenceResourceBusy(InferenceBusy):
    pass


class InferenceComponentError(RuntimeError):
    pass


class InferenceCancelled(RuntimeError):
    pass


def _worker(connection: Connection, settings: Settings, idle_seconds: float) -> None:
    """Own every heavy visual model and leave after an idle window."""

    accelerator = AcceleratorService(settings)
    embeddings = EmbeddingService(settings, accelerator)
    ocr = OcrService(settings, accelerator)
    faces = FaceService(settings, accelerator)
    last_activity = time.monotonic()
    try:
        while True:
            if not connection.poll(1.0):
                if time.monotonic() - last_activity >= idle_seconds:
                    return
                continue
            request = connection.recv()
            last_activity = time.monotonic()
            request_id = request.get("id")
            operation = request.get("operation")
            try:
                if operation == "close":
                    connection.send({"id": request_id, "ok": True, "result": None})
                    return
                if operation == "encode_text":
                    result = embeddings.encode_text(str(request["value"]))
                elif operation == "encode_image":
                    result = embeddings.encode_image(Path(request["path"]))
                elif operation == "encode_images":
                    result = embeddings.encode_images([Path(path) for path in request["paths"]])
                elif operation == "recognize":
                    result = ocr.recognize(Path(request["path"]))
                elif operation == "recognize_batch":
                    result = ocr.recognize_batch([Path(path) for path in request["paths"]])
                elif operation == "detect_faces":
                    result = faces.detect_and_embed(Path(request["path"]))
                elif operation == "detect_faces_batch":
                    result = faces.detect_and_embed_batch([Path(path) for path in request["paths"]])
                elif operation == "verify_visual":
                    result = embeddings.verify_acceleration()
                elif operation == "reset":
                    component = str(request["component"])
                    {"visual": embeddings.reset, "ocr": ocr.reset, "faces": faces.reset}[component]()
                    gc.collect()
                    result = None
                else:
                    raise ValueError(f"未知推理操作：{operation}")
                connection.send(
                    {
                        "id": request_id,
                        "ok": True,
                        "result": result,
                        "accelerator": accelerator.status(),
                    }
                )
            except BaseException as exc:
                connection.send(
                    {
                        "id": request_id,
                        "ok": False,
                        "error_type": type(exc).__name__,
                        "error": " ".join(str(exc).split())[:2000],
                        "traceback": traceback.format_exc(limit=8)[-8000:],
                        "accelerator": accelerator.status(),
                    }
                )
    except (EOFError, BrokenPipeError, OSError):
        return
    finally:
        connection.close()


class InferenceGate:
    """Non-preemptive interactive priority, FIFO per class, bounded starvation."""

    def __init__(self, max_interactive=2, queue_timeout=10.0):
        self.max_interactive = max_interactive
        self.queue_timeout = queue_timeout
        self._condition = threading.Condition()
        self._busy = False
        self._waiting = [[], []]
        self._streak = 0

    def __enter__(self):
        priority = 0 if interactive.get() else 1
        ticket = object()
        with self._condition:
            queue = self._waiting[priority]
            if priority == 0 and len(queue) >= self.max_interactive:
                raise InferenceBusy("搜索繁忙，请稍后主动重试")
            queue.append(ticket)
            deadline = time.monotonic() + self.queue_timeout
            while True:
                event = cancellation.get()
                if event is not None and event.is_set():
                    queue.remove(ticket)
                    self._condition.notify_all()
                    raise InferenceCancelled("搜索已取消")
                if priority == 0 and time.monotonic() >= deadline:
                    queue.remove(ticket)
                    self._condition.notify_all()
                    raise InferenceBusy("搜索排队超时，请稍后主动重试")
                chosen = 0 if self._waiting[0] and (self._streak < 4 or not self._waiting[1]) else 1
                if not self._busy and priority == chosen and queue[0] is ticket:
                    queue.pop(0)
                    self._busy = True
                    self._streak = self._streak + 1 if priority == 0 else 0
                    return self
                self._condition.wait(0.1)

    def __exit__(self, *args):
        with self._condition:
            self._busy = False
            self._condition.notify_all()


class InferenceSupervisor:
    """Serialize IPC to a lazily spawned, self-reaping inference process."""

    def __init__(
        self,
        settings: Settings,
        accelerator: AcceleratorService,
        *,
        idle_seconds: float = 120.0,
        response_timeout: float = 120.0,
        governor=None,
    ):
        self.settings = settings
        self.governor = governor
        self._cooldown_until = 0.0
        self.compile_cache_status: dict[str, Any] = {}
        self._component_cooldown: dict[str, float] = {}
        self._loaded = set()
        self._snapshot = {"phase": "idle"}
        self.accelerator = accelerator
        self.idle_seconds = max(5.0, idle_seconds)
        self.response_timeout = max(30.0, response_timeout)
        self._context = multiprocessing.get_context("spawn")
        self._guard = InferenceGate()
        self._process: multiprocessing.Process | None = None
        self._connection: Connection | None = None

    def _discard(self) -> bool:
        process = self._process
        if process is not None and process.is_alive():
            process.terminate()
            process.join(timeout=3)
            if process.is_alive():
                process.kill()
                process.join(timeout=2)
            if process.is_alive():
                self._snapshot = {"phase": "reap_failed", "pid": process.pid}
                logger.error("inference_reap_failed pid=%s", process.pid)
                return False
        if process is not None:
            process.join(timeout=0.2)
            logger.info("inference_reaped pid=%s", process.pid)
        if self._connection is not None:
            self._connection.close()
        self._process = self._connection = None
        self._loaded.clear()
        return True

    def _memory_ok(self, cold=False):
        if self.governor is None:
            return True
        sample, policy = self.governor.sample(), self.governor.policy()
        absolute = policy.memory_reserve_mb * 1024**2
        floor = (
            max(absolute + 2 * 1024**3, sample["memory_total_bytes"] * policy.memory_reserve_percent / 100)
            if cold
            else max(absolute, 1024**3)
        )
        return not sample["memory_total_bytes"] or sample["memory_available_bytes"] >= floor

    def _ensure(self) -> Connection:
        if self._process is not None and self._process.is_alive() and self._connection is not None:
            return self._connection
        if not self._discard():
            raise InferenceBusy("旧推理进程尚未退出，请稍后重试")
        parent, child = self._context.Pipe(duplex=True)
        process = self._context.Process(
            target=_worker,
            args=(child, self.settings, self.idle_seconds),
            name="imagefind-inference",
            daemon=True,
        )
        process.start()
        child.close()
        self._process = process
        self._connection = parent
        return parent

    def call(self, operation: str, **payload: Any):
        batched = operation in {"encode_images", "recognize_batch", "detect_faces_batch"}
        if batched and len(payload.get("paths", [])) > 4:
            paths = payload["paths"]
            return [
                value
                for offset in range(0, len(paths), 4)
                for value in self.call(operation, **{**payload, "paths": paths[offset : offset + 4]})
            ]
        with measure("inference_queue_ms"):
            self._guard.__enter__()
        try:
            with measure("inference_execution_ms"):
                return self._call_locked(operation, **payload)
        finally:
            self._guard.__exit__(None, None, None)

    def _call_locked(self, operation: str, **payload: Any):
        if time.monotonic() < self._cooldown_until:
            raise InferenceBusy("AI 正在冷却，请 60 秒后主动重试")
        if self._snapshot.get("phase") == "reap_failed":
            if not self._discard():
                raise InferenceBusy("旧推理进程尚未退出，请稍后重试")
        component = (
            "text" if operation == "encode_text" else "image" if operation.startswith("encode_image") else operation
        )
        scope = {"image": "visual", "text": "visual", "verify_visual": "visual",
                 "recognize": "ocr", "recognize_batch": "ocr",
                 "detect_faces": "faces", "detect_faces_batch": "faces"}.get(component)
        if scope and time.monotonic() < self._component_cooldown.get(scope, 0):
            raise InferenceComponentError(f"{scope} 推理正在冷却，请稍后重试")
        cold = not self._process or not self._process.is_alive() or component not in self._loaded
        if not self._memory_ok(cold=cold):
            raise InferenceResourceBusy("可用内存不足，请稍后主动重试")
        request_id, started = uuid.uuid4().hex, time.monotonic()
        self._snapshot = {"phase": "loading" if cold else "inference", "request_id": request_id, "operation": operation}
        deadline = started + (min(120.0, self.response_timeout) if cold else min(30.0, self.response_timeout))
        low_samples = 0
        next_sample = started
        try:
            connection = self._ensure()
            logger.info(
                "inference_start request=%s pid=%s operation=%s cold=%s resource=%s",
                request_id,
                self._process.pid,
                operation,
                cold,
                self.governor.sample() if self.governor else {},
            )
            connection.send({"id": request_id, "operation": operation, **payload})
            while not connection.poll(0.1):
                event = cancellation.get()
                if event is not None and event.is_set():
                    raise InferenceCancelled("搜索已取消")
                now = time.monotonic()
                if now >= deadline:
                    raise TimeoutError("AI 推理超时，请稍后主动重试")
                if now >= next_sample:
                    low_samples = low_samples + 1 if not self._memory_ok() else 0
                    next_sample = now + max(1.0, getattr(self.settings, "resource_sample_seconds", 1.0))
                    if low_samples >= 2:
                        raise InferenceResourceBusy("推理期间可用内存不足，已停止推理")
            response = connection.recv()
            if response.get("id") != request_id:
                raise OSError("invalid inference response")
            status = response.get("accelerator")
            if isinstance(status, dict):
                self.accelerator.merge_worker_status(status)
            if response.get("ok"):
                if operation == "reset":
                    self._loaded.clear()
                else:
                    self._loaded.add(component)
                return response.get("result")
            if scope:
                self._component_cooldown[scope] = time.monotonic() + 60
                logger.warning("inference_component_failed component=%s error_type=%s",
                               scope, response.get("error_type"))
            if response.get("error_type") == "ModelUnavailable":
                raise ModelUnavailable(str(response.get("error") or "模型不可用"))
            raise InferenceComponentError("AI 推理失败，请查看服务日志")
        except (
            TimeoutError,
            EOFError,
            BrokenPipeError,
            OSError,
            InferenceBusy,
            InferenceCancelled,
        ) as exc:
            if not isinstance(exc, InferenceCancelled):
                self._cooldown_until = time.monotonic() + 60
            self._discard()
            if isinstance(exc, (EOFError, BrokenPipeError, OSError)) and not isinstance(exc, TimeoutError):
                raise InferenceBusy("AI 推理进程意外退出，请稍后主动重试") from None
            raise
        finally:
            if self._snapshot.get("phase") != "reap_failed":
                self._snapshot = {"phase": "idle"}
            logger.info("inference_end request=%s elapsed_ms=%.1f", request_id, (time.monotonic() - started) * 1000)

    def reset(self, component: str) -> None:
        with self._guard:
            if self._process is None or not self._process.is_alive() or self._connection is None:
                self._discard()
                self.accelerator.reset(component)
                return
        self.call("reset", component=component)

    def select_gpu(self, device: str, persist) -> None:
        # The request guard waits for an in-flight inference before replacing
        # its process and configuration. Newly spawned workers receive Settings.
        with self._guard:
            if not self._discard():
                raise ValueError("旧推理进程尚未退出，请稍后重试切换显卡")
            persist(device)
            self.settings.ai_gpu_device = device
            self.accelerator.select_device(device)

    def cleanup_compile_cache(self, *, force: bool = False) -> dict:
        with self._guard:
            if self._process and self._process.is_alive():
                return {"skipped_active": 1, "freed_bytes": 0, "removed": 0}
            freed = removed = 0
            usage = {}
            for root, budget in (
                (self.settings.runtime_dir / "openvino-cache", 2 * 1024**3),
                (self.settings.runtime_dir.parent / "cache" / "neo_compiler_cache", 1024**3),
            ):
                files = []
                if root.is_dir() and root.resolve() == root.absolute():
                    for directory, _, names in os.walk(root, followlinks=False):
                        for name in names:
                            path = Path(directory) / name
                            if path.suffix not in {".blob", ".cl_cache"} or path.is_symlink() or not path.is_file():
                                continue
                            try:
                                info = path.stat()
                            except FileNotFoundError:
                                continue
                            files.append((max(info.st_atime, info.st_mtime), path, info.st_size))
                total = sum(size for _, _, size in files)
                for _, path, size in sorted(files):
                    if total <= (0 if force else budget):
                        break
                    try:
                        path.unlink()
                    except FileNotFoundError:
                        continue
                    total -= size
                    freed += size
                    removed += 1
                usage[root.name] = {"used_bytes": total, "limit_bytes": budget}
            self.compile_cache_status = {
                "usage": usage, "freed_bytes": freed, "removed": removed,
                "skipped_active": 0, "checked_at": time.time(),
            }
            return dict(self.compile_cache_status)

    def close(self) -> None:
        with self._guard:
            self._discard()

    def status(self) -> dict[str, Any]:
        # Never acquire the inference gate for diagnostics.
        process = self._process
        return {
            **self._snapshot,
            "running": bool(process and process.is_alive()),
            "pid": process.pid if process else None,
            "idle_timeout_seconds": self.idle_seconds,
            "cooldown_seconds": max(0, round(self._cooldown_until - time.monotonic())),
        }


class IsolatedEmbeddingService(EmbeddingService):
    def __init__(self, settings: Settings, accelerator: AcceleratorService, supervisor: InferenceSupervisor):
        super().__init__(settings, accelerator)
        self.supervisor = supervisor

    def encode_text(self, text: str) -> list[float]:
        if self.settings.embedding_backend == "hash":
            return super().encode_text(text)
        if not self.text_path.exists():
            raise ModelUnavailable("视觉模型尚未下载，请先在设置中安装模型包")
        return self.supervisor.call("encode_text", value=text)

    def encode_image(self, image) -> list[float]:
        if self.settings.embedding_backend == "hash":
            return super().encode_image(image)
        if not isinstance(image, Path):
            raise TypeError("隔离推理仅接受本地图像路径")
        return self.supervisor.call("encode_image", path=str(image))

    def encode_images(self, images: list[Path]) -> list[list[float]]:
        if self.settings.embedding_backend == "hash":
            return super().encode_images(images)
        if not all(isinstance(image, Path) for image in images):
            raise TypeError("隔离推理仅接受本地图像路径")
        return self.supervisor.call("encode_images", paths=[str(image) for image in images])

    def verify_acceleration(self) -> dict:
        if self.settings.embedding_backend == "hash":
            return super().verify_acceleration()
        return self.supervisor.call("verify_visual")

    def reset(self) -> None:
        self.supervisor.reset("visual")


class IsolatedOcrService(OcrService):
    def __init__(self, settings: Settings, accelerator: AcceleratorService, supervisor: InferenceSupervisor):
        super().__init__(settings, accelerator)
        self.supervisor = supervisor

    def recognize(self, image: Path) -> list[tuple[str, float]]:
        if not self.ready():
            return []
        return [tuple(value) for value in self.supervisor.call("recognize", path=str(image))]

    def recognize_batch(self, images: list[Path]) -> list[list[tuple[str, float]]]:
        if not self.ready():
            return [[] for _ in images]
        results = self.supervisor.call("recognize_batch", paths=[str(image) for image in images])
        return [[tuple(value) for value in result] for result in results]

    def reset(self) -> None:
        self.supervisor.reset("ocr")


class IsolatedFaceService(FaceService):
    def __init__(self, settings: Settings, accelerator: AcceleratorService, supervisor: InferenceSupervisor):
        super().__init__(settings, accelerator)
        self.supervisor = supervisor

    def detect_and_embed(self, image_path: Path) -> list[dict]:
        if not self.ready():
            return []
        return self.supervisor.call("detect_faces", path=str(image_path))

    def detect_and_embed_batch(self, image_paths: list[Path]) -> list[list[dict]]:
        if not self.ready():
            return [[] for _ in image_paths]
        return self.supervisor.call("detect_faces_batch", paths=[str(image) for image in image_paths])

    def reset(self) -> None:
        self.supervisor.reset("faces")
