from __future__ import annotations

import gc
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


class InferenceSupervisor:
    """Serialize IPC to a lazily spawned, self-reaping inference process."""

    def __init__(
        self,
        settings: Settings,
        accelerator: AcceleratorService,
        *,
        idle_seconds: float = 120.0,
        response_timeout: float = 900.0,
    ):
        self.settings = settings
        self.accelerator = accelerator
        self.idle_seconds = max(5.0, idle_seconds)
        self.response_timeout = max(30.0, response_timeout)
        self._context = multiprocessing.get_context("spawn")
        self._guard = threading.Lock()
        self._process: multiprocessing.Process | None = None
        self._connection: Connection | None = None

    def _discard(self) -> None:
        connection, process = self._connection, self._process
        self._connection = None
        self._process = None
        if connection is not None:
            try:
                connection.close()
            except OSError:
                pass
        if process is not None:
            process.join(timeout=0.2)

    def _ensure(self) -> Connection:
        if self._process is not None and self._process.is_alive() and self._connection is not None:
            return self._connection
        self._discard()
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
        with self._guard:
            for attempt in range(2):
                connection = self._ensure()
                request_id = uuid.uuid4().hex
                try:
                    connection.send({"id": request_id, "operation": operation, **payload})
                    if not connection.poll(self.response_timeout):
                        raise TimeoutError(f"AI 推理超时：{operation}")
                    response = connection.recv()
                except (EOFError, BrokenPipeError, OSError):
                    self._discard()
                    if attempt == 0:
                        continue
                    raise RuntimeError("AI 推理进程意外退出") from None
                if response.get("id") != request_id:
                    self._discard()
                    raise RuntimeError("AI 推理进程返回了无效响应")
                status = response.get("accelerator")
                if isinstance(status, dict):
                    self.accelerator.merge_worker_status(status)
                if response.get("ok"):
                    return response.get("result")
                detail = str(response.get("error") or "AI 推理失败")
                if response.get("error_type") == "ModelUnavailable":
                    raise ModelUnavailable(detail)
                raise RuntimeError(detail)
        raise RuntimeError("AI 推理进程不可用")

    def reset(self, component: str) -> None:
        with self._guard:
            if self._process is None or not self._process.is_alive() or self._connection is None:
                self._discard()
                self.accelerator.reset(component)
                return
        self.call("reset", component=component)

    def close(self) -> None:
        with self._guard:
            connection, process = self._connection, self._process
            if connection is not None and process is not None and process.is_alive():
                request_id = uuid.uuid4().hex
                try:
                    connection.send({"id": request_id, "operation": "close"})
                    if connection.poll(3):
                        connection.recv()
                except (EOFError, BrokenPipeError, OSError):
                    pass
            self._discard()
            if process is not None and process.is_alive():
                process.terminate()
                process.join(timeout=3)

    def status(self) -> dict[str, Any]:
        with self._guard:
            process = self._process
            return {
                "running": bool(process and process.is_alive()),
                "pid": process.pid if process and process.is_alive() else None,
                "idle_timeout_seconds": self.idle_seconds,
            }


class IsolatedEmbeddingService(EmbeddingService):
    def __init__(self, settings: Settings, accelerator: AcceleratorService, supervisor: InferenceSupervisor):
        super().__init__(settings, accelerator)
        self.supervisor = supervisor

    def encode_text(self, text: str) -> list[float]:
        if self.settings.embedding_backend == "hash":
            return super().encode_text(text)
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
