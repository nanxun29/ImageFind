"""Leased, serial on-demand HLS playback; no persistent database state."""

from __future__ import annotations

import hashlib
import json
import secrets
import shutil
import subprocess
import threading
import time
from collections import deque
from pathlib import Path

PROFILES = {"1080p": (1080, 1920, "5000k"), "720p": (720, 1280, "2500k"), "480p": (480, 854, "1000k")}


def output_size(width: int, height: int, quality: str) -> tuple[int, int]:
    short, long, _ = PROFILES[quality]
    ratio = min(1, short / min(width, height), long / max(width, height))
    return max(2, int(width * ratio + 1e-6) // 2 * 2), max(2, int(height * ratio + 1e-6) // 2 * 2)


class PlaybackQualityService:
    def __init__(self, preview):
        self.preview = preview
        self._lock = threading.RLock()
        self._wake = threading.Event()
        self._closed = False
        self._sessions: dict[str, dict] = {}
        self._tasks: dict[str, dict] = {}
        self._queue: deque[str] = deque()
        self._thread: threading.Thread | None = None
        self._dimensions: dict[tuple, dict] = {}
        self.preview._quality_pins = set()
        self.preview.quality_service = self

    def options(self, video_id: str) -> dict:
        video = self.preview._video(video_id)
        key = (video_id, video.get("fingerprint"))
        with self._lock:
            cached = self._dimensions.get(key)
        if cached:
            return dict(cached)
        width, height = int(video.get("width") or 0), int(video.get("height") or 0)
        duration = int(video.get("duration_ms") or 0)
        if not width or not height or not duration:
            try:
                probed = self.preview.media.probe(self.preview.media.input_for(video))
                width, height = int(probed.get("width") or 0), int(probed.get("height") or 0)
                duration = int(probed.get("duration_ms") or duration)
            except (RuntimeError, OSError, ValueError):
                width = height = 0
        items = [{"id": "original", "label": "原画", "width": width, "height": height}]
        encoders = self.preview._available_encoders()
        usable = bool(encoders & {"libx264", "libopenh264"}) or (self._hardware_available())
        if width >= 2 and height >= 2 and usable:
            for quality, (short, _, _) in PROFILES.items():
                if min(width, height) >= short:
                    w, h = output_size(width, height, quality)
                    items.append({"id": quality, "label": quality.upper(), "width": w, "height": h})
        result = {"width": width, "height": height, "duration_ms": duration, "items": items}
        if width and height:
            with self._lock:
                # Bound process-local probe memory.
                if len(self._dimensions) >= 128:
                    self._dimensions.pop(next(iter(self._dimensions)))
                self._dimensions[key] = result
        return result

    def create(self, video_id: str, quality: str, start_ms: int, *, legacy: bool = False) -> dict:
        options = self.options(video_id)
        item = next((item for item in options["items"] if item["id"] == quality), None)
        if quality == "compatible":
            width, height = options["width"], options["height"]
            if width < 2 or height < 2:
                raise ValueError("无法读取视频尺寸，请重试")
            ratio = min(1, 1280 / max(width, height))
            item = {"width": max(2, int(width * ratio) // 2 * 2), "height": max(2, int(height * ratio) // 2 * 2)}
        elif quality not in PROFILES or item is None:
            raise ValueError("此视频不支持该画质")
        video = self.preview._video(video_id)
        duration = options["duration_ms"]
        if duration:
            start_ms = min(start_ms, max(0, duration - 1000))
        start = max(0, start_ms // 1000 - 5) * 1000
        key = hashlib.sha256(
            f"{video_id}:{video.get('fingerprint')}:{quality}:{start}:h264-aac-window-v1".encode()
        ).hexdigest()[:32]
        with self._lock:
            if self._closed:
                raise RuntimeError("播放服务已关闭")
            task = self._tasks.get(key)
            if task is None or task["status"] in {"failed", "cancelled"}:
                task = {
                    "key": key,
                    "video": video,
                    "quality": quality,
                    "start": start,
                    "requested": start_ms,
                    "duration": duration,
                    "width": item["width"],
                    "height": item["height"],
                    "status": "queued",
                    "error": None,
                    "process": None,
                    "end": start,
                    "finished": False,
                }
                self._tasks[key] = task
                self._queue.append(key)
            session = secrets.token_hex(24)
            self._sessions[session] = {"key": key, "expires": time.monotonic() + 90, "legacy": legacy}
            with self.preview._lock:
                self.preview._quality_pins.add(key)
            if self._thread is None:
                self._thread = threading.Thread(target=self._run, name="playback-quality", daemon=True)
                self._thread.start()
            self._wake.set()
            return self._result(session, task)

    def _result(self, session: str, task: dict) -> dict:
        return {
            "session_id": session,
            "status": task["status"],
            "quality": task["quality"],
            "width": task["width"],
            "height": task["height"],
            "source_start_ms": task["start"],
            "source_end_ms": task["end"],
            "duration_ms": task["duration"],
            "finished": task["finished"],
            "error": task["error"],
            "playlist_url": f"/api/v1/previews/{task['key']}/index.m3u8" if task["status"] == "ready" else None,
        }

    def status(self, session: str) -> dict:
        with self._lock:
            self._expire()
            lease = self._sessions.get(session)
            if not lease:
                raise KeyError(session)
            lease["expires"] = time.monotonic() + 90
            return self._result(session, self._tasks[lease["key"]])

    def touch_legacy(self, key: str) -> None:
        """Older clients renew through media reads; current clients release explicitly."""
        with self._lock:
            self._expire()
            for lease in self._sessions.values():
                if lease["key"] == key and lease.get("legacy"):
                    lease["expires"] = time.monotonic() + 90

    def release(self, session: str) -> None:
        with self._lock:
            self._sessions.pop(session, None)
            self._expire()
            self._wake.set()

    def _used(self, key: str) -> bool:
        return any(lease["key"] == key for lease in self._sessions.values())

    def _expire(self) -> None:
        now = time.monotonic()
        for session, lease in list(self._sessions.items()):
            if lease["expires"] <= now:
                self._sessions.pop(session)
        for key, task in list(self._tasks.items()):
            if not self._used(key):
                if task["process"] is not None and task["process"].poll() is None and not task.get("stop_requested"):
                    task["process"].terminate()
                    task["stop_requested"] = True
                task["status"] = "cancelled"
                with self.preview._lock:
                    self.preview._quality_pins.discard(key)
                if task["process"] is None:
                    self._tasks.pop(key, None)
        self._queue = deque(key for key in self._queue if key in self._tasks and self._used(key))

    def _hardware_available(self) -> bool:
        return Path("/dev/dri/renderD128").exists() and "h264_vaapi" in self.preview._available_encoders()

    def _encoder_args(self, task: dict, hardware: bool) -> list[str]:
        size = f"{task['width']}:{task['height']}"
        bitrate = PROFILES.get(task["quality"], (720, 1280, "2500k"))[2]
        encoders = self.preview._available_encoders()
        if hardware:
            return ["-vf", f"format=nv12,hwupload,scale_vaapi={size}", "-c:v", "h264_vaapi", "-b:v", bitrate]
        encoder = "libx264" if "libx264" in encoders else "libopenh264"
        args = [
            "-vf",
            f"scale={size}",
            "-c:v",
            encoder,
            "-b:v",
            bitrate,
            "-maxrate",
            bitrate,
            "-bufsize",
            str(int(bitrate[:-1]) * 2) + "k",
            "-threads",
            "2",
        ]
        if encoder == "libx264":
            args += ["-preset", "veryfast", "-pix_fmt", "yuv420p"]
        return args

    @staticmethod
    def _end(playlist: Path, start: int) -> tuple[int, bool]:
        try:
            text = playlist.read_text()
        except OSError:
            return start, False
        seconds = sum(
            float(line.split(":", 1)[1].rstrip(",")) for line in text.splitlines() if line.startswith("#EXTINF:")
        )
        return start + int(seconds * 1000), "#EXT-X-ENDLIST" in text

    def _encode(self, task: dict, hardware: bool) -> None:
        with self._lock:
            if self._closed or not self._used(task["key"]):
                return
        directory = self.preview.settings.preview_dir / task["key"]
        directory.mkdir(parents=True, exist_ok=True)
        playlist = directory / "index.m3u8"
        end, complete = self._end(playlist, task["start"])
        if complete and end > task["requested"]:
            with self._lock:
                task.update(status="ready", end=end, finished=True)
            return
        # Discard incomplete output only after its last user has released it.
        for path in directory.glob("segment-*.ts"):
            path.unlink(missing_ok=True)
        playlist.unlink(missing_ok=True)
        metadata = {"video_id": task["video"]["id"], "source_start_ms": task["start"], "quality": task["quality"]}
        (directory / "metadata.json").write_text(json.dumps(metadata))
        command = ["nice", "-n", "10", self.preview.media.ffmpeg_path(), "-hide_banner", "-loglevel", "error", "-y"]
        if hardware:
            command += ["-vaapi_device", "/dev/dri/renderD128"]
        command += ["-ss", str(task["start"] / 1000)]
        command += self.preview.media.input_for(task["video"]).ffmpeg_args()
        command += ["-map", "0:v:0", "-map", "0:a:0?"]
        if task["quality"] != "compatible":
            command += ["-t", str(max(20, self.preview.settings.preview_window_seconds))]
        command += self._encoder_args(task, hardware)
        command += [
            "-c:a",
            "aac",
            "-b:a",
            "128k",
            "-force_key_frames",
            "expr:gte(t,n_forced*4)",
            "-f",
            "hls",
            "-hls_time",
            "4",
            "-hls_playlist_type",
            "event",
            "-hls_list_size",
            "0",
            "-hls_flags",
            "independent_segments+temp_file",
            "-hls_segment_filename",
            str(directory / "segment-%05d.ts"),
            str(playlist),
        ]
        with (directory / "ffmpeg.log").open("wb") as log:
            with self._lock:
                if self._closed or not self._used(task["key"]) or task["status"] == "cancelled":
                    return
                process = subprocess.Popen(command, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
                task["process"] = process
            started = time.monotonic()
            failed = True
            try:
                while True:
                    end, complete = self._end(playlist, task["start"])
                    with self._lock:
                        self._expire()
                        task["end"] = end
                        enough = end >= task["requested"] + 10000 or (complete and end > task["requested"])
                        if enough and task["status"] != "cancelled":
                            task["status"] = "ready"
                        used = self._used(task["key"])
                        preempt = (
                            task["quality"] != "compatible" and enough and any(self._used(key) for key in self._queue)
                        )
                        stopped = self._closed or not used
                    if process.poll() is not None:
                        if process.returncode != 0 and not stopped:
                            raise RuntimeError(
                                "转码失败："
                                + self.preview.media._redact_media_error(
                                    (directory / "ffmpeg.log").read_text(errors="replace")[-1800:]
                                )
                            )
                        if not enough and not stopped:
                            raise RuntimeError("未生成可播放的视频片段")
                        failed = False
                        break
                    if stopped or preempt:
                        process.terminate()
                        failed = False
                        break
                    if not enough and time.monotonic() - started > 60:
                        raise RuntimeError("画质准备超时")
                    self._wake.wait(0.1)
                    self._wake.clear()
            finally:
                if process.poll() is None:
                    process.terminate()
                    try:
                        process.wait(timeout=5)
                    except subprocess.TimeoutExpired:
                        process.kill()
                        process.wait()
                # A released partial encode must never look like a completed video.
                abandoned = self._closed or task["status"] == "cancelled"
                complete = playlist.is_file() and "#EXT-X-ENDLIST" in playlist.read_text()
                if not failed and not abandoned and playlist.is_file() and not complete:
                    with playlist.open("a") as handle:
                        handle.write("\n#EXT-X-ENDLIST\n")
                with self._lock:
                    task["process"] = None
                    task["end"], _ = self._end(playlist, task["start"])
                    task["finished"] = not failed and not abandoned
                if failed or (abandoned and not complete):
                    playlist.unlink(missing_ok=True)

    def _run(self) -> None:
        while True:
            with self._lock:
                self._expire()
                if self._closed:
                    return
                key = self._queue.popleft() if self._queue else None
                task = self._tasks.get(key) if key else None
                if task is not None and self._used(key):
                    task["status"] = "preparing"
                else:
                    task = None
            if task is None:
                self._wake.wait(1)
                self._wake.clear()
                continue
            try:
                hardware = self._hardware_available()
                try:
                    self._encode(task, hardware)
                except (RuntimeError, OSError):
                    if not hardware or not (self.preview._available_encoders() & {"libx264", "libopenh264"}):
                        raise
                    with self._lock:
                        task["status"] = "preparing"
                    self._encode(task, False)
            except (RuntimeError, OSError, ValueError) as exc:
                with self._lock:
                    if self._used(task["key"]):
                        task.update(status="failed", error=str(exc))
            with self._lock:
                self._expire()
            if task.get("deleted"):
                shutil.rmtree(self.preview.settings.preview_dir / task["key"], ignore_errors=True)
            try:
                with self.preview._lock:
                    self.preview._evict()
            except OSError:
                pass  # Concurrent deletion or a full cache must not stop the queue.

    def remove_video(self, video_id: str) -> None:
        with self._lock:
            for task in self._tasks.values():
                if task["video"]["id"] == video_id:
                    task["deleted"] = True
            for session, lease in list(self._sessions.items()):
                if self._tasks[lease["key"]]["video"]["id"] == video_id:
                    self._sessions.pop(session)
            self._expire()
            self._wake.set()

    def close(self) -> None:
        with self._lock:
            self._closed = True
            self._sessions.clear()
            self._expire()
            self._wake.set()
        if self._thread:
            self._thread.join(timeout=10)
