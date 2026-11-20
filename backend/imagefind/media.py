from __future__ import annotations

import json
import os
import re
import shutil
import subprocess
import tempfile
import warnings
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from .config import Settings
from .runtime import RuntimeToolManager
from .subtitles import SubtitleCue, parse_subtitles

_PTS = re.compile(r"\bpts_time:([0-9.]+)")
TEXT_SUBTITLE_CODECS = {"ass", "ssa", "subrip", "srt", "webvtt", "mov_text", "text"}


@dataclass(slots=True)
class ExtractedFrame:
    path: Path
    timestamp_ms: int
    segment_start_ms: int
    segment_end_ms: int


@dataclass(slots=True)
class MediaInput:
    value: str
    headers: str | None = None

    def ffmpeg_args(self) -> list[str]:
        return ["-headers", self.headers, "-i", self.value] if self.headers else ["-i", self.value]


@dataclass(slots=True)
class MediaLease:
    input: MediaInput
    _lease: Any = None

    def close(self) -> None:
        if self._lease is not None:
            self._lease.close()
            self._lease = None


class MediaService:
    def __init__(self, settings: Settings, tools: RuntimeToolManager | None = None, remote_cache=None):
        self.settings = settings
        self.tools = tools
        self.remote_cache = remote_cache

    def ffmpeg_path(self) -> str:
        return self.tools.ffmpeg() if self.tools is not None else self.settings.ffmpeg_path

    def ffprobe_path(self) -> str:
        return self.tools.ffprobe() if self.tools is not None else self.settings.ffprobe_path

    def input_for(self, video: dict) -> MediaInput:
        if video.get("source_kind") == "webdav":
            # CLI startup assigns a private random loopback port. Falling back
            # to the direct port keeps ASGI/dev-server usage backwards
            # compatible when it does not use ImageFind's socket orchestrator.
            port = self.settings.internal_media_port or self.settings.port
            url = f"http://127.0.0.1:{port}/api/internal/remote/{video['id']}"
            return MediaInput(url, f"X-ImageFind-Internal: {self.settings.internal_token()}\r\n")
        return MediaInput(video["location"])

    def acquire_input(self, video: dict, *, progress=None, cancelled=None) -> MediaLease:
        if video.get("source_kind") != "webdav" or self.remote_cache is None:
            return MediaLease(self.input_for(video))
        lease = self.remote_cache.acquire(video, progress=progress, cancelled=cancelled)
        return MediaLease(MediaInput(str(lease.path)), lease)

    def _run(self, command: list[str], timeout: int | None = None) -> subprocess.CompletedProcess:
        try:
            return subprocess.run(
                command,
                check=True,
                capture_output=True,
                timeout=timeout,
                preexec_fn=self._demote,
            )
        except FileNotFoundError as exc:
            raise RuntimeError(f"缺少媒体工具：{command[0]}") from exc
        except subprocess.CalledProcessError as exc:
            lines = exc.stderr.decode("utf-8", errors="replace").splitlines()
            failures = [
                line
                for line in lines
                if re.search(r"error|failed|invalid|corrupt|denied|no space|not found", line, re.IGNORECASE)
                and "Parsed_showinfo" not in line
            ]
            detail = self._redact_media_error("\n".join(failures or lines[-8:]))[-800:]
            raise RuntimeError(f"媒体处理失败（退出码 {exc.returncode}）：{detail}") from exc
        except subprocess.TimeoutExpired as exc:
            raise RuntimeError(f"媒体处理超时：超过 {timeout or 0} 秒未完成") from exc

    @staticmethod
    def _redact_media_error(value: str) -> str:
        value = re.sub(r"(?i)(X-ImageFind-Internal\s*:\s*)[^\r\n ]+", r"\1[REDACTED]", value)
        value = re.sub(r"(?i)(Authorization\s*:\s*)[^\r\n]+", r"\1[REDACTED]", value)
        return value

    @staticmethod
    def _demote() -> None:
        try:
            os.nice(15)
        except OSError:
            pass

    def probe(self, media: MediaInput) -> dict:
        command = [self.ffprobe_path(), "-v", "error", "-show_format", "-show_streams", "-of", "json"]
        command.extend(media.ffmpeg_args())
        result = self._run(command, timeout=120)
        payload = json.loads(result.stdout)
        video_stream = next((s for s in payload.get("streams", []) if s.get("codec_type") == "video"), {})
        duration = payload.get("format", {}).get("duration") or video_stream.get("duration") or 0
        return {
            "raw": payload,
            "duration_ms": int(float(duration) * 1000),
            "width": video_stream.get("width"),
            "height": video_stream.get("height"),
            "video_bitrate_bps": _bitrate(video_stream.get("bit_rate")),
            "container_bitrate_bps": _bitrate(payload.get("format", {}).get("bit_rate")),
            "codec": video_stream.get("codec_name"),
            "container": payload.get("format", {}).get("format_name"),
        }

    def extract_image(self, media: MediaInput, destination: Path):
        """Decode one still, preserving the original and publishing preview atomically."""
        from PIL import Image, ImageOps

        try:
            import pillow_heif

            pillow_heif.register_heif_opener()
        except ImportError:
            pass  # Other formats still work if an installation needs repair.
        temporary = Path(tempfile.mkdtemp(prefix="imagefind-image-"))
        try:
            # acquire_input normally supplies a local lease. The loopback fallback
            # is bounded and authenticated; never hand remote URLs to Pillow.
            source = Path(media.value)
            if media.value.startswith("http://127.0.0.1:"):
                import httpx

                source = temporary / "original"
                headers = {}
                for line in (media.headers or "").splitlines():
                    if ":" in line:
                        key, value = line.split(":", 1)
                        headers[key] = value.strip()
                with httpx.stream("GET", media.value, headers=headers, timeout=120) as response:
                    response.raise_for_status()
                    total = 0
                    with source.open("wb") as output:
                        for chunk in response.iter_bytes(1024 * 1024):
                            total += len(chunk)
                            if total > 1024**3:
                                raise ValueError("图片原件超过 1 GiB 解码限制")
                            output.write(chunk)
            with warnings.catch_warnings():
                warnings.simplefilter("error", Image.DecompressionBombWarning)
                with Image.open(source) as opened:
                    if opened.width * opened.height > 100_000_000:
                        raise ValueError("图片超过 1 亿像素解码限制")
                    image_format = opened.format
                    mime = Image.MIME.get(
                        image_format, "image/heif" if image_format == "HEIF" else "application/octet-stream"
                    )
                    opened.seek(0)
                    image = ImageOps.exif_transpose(opened).convert("RGBA")
                    width, height = image.size
                    image.thumbnail((2560, 2560))
                    destination.mkdir(parents=True, exist_ok=True)
                    preview = destination / "image-preview.webp"
                    pending = destination / "image-preview.pending.webp"
                    image.save(pending, "WEBP", quality=88)
                    os.replace(pending, preview)
                    frame = temporary / "image.png"
                    image.save(frame, "PNG")
            return (
                temporary,
                [ExtractedFrame(frame, 0, 0, 0)],
                {
                    "duration_ms": None,
                    "width": width,
                    "height": height,
                    "codec": image_format,
                    "container": image_format,
                    "mime_type": mime,
                },
            )
        except Exception:
            shutil.rmtree(temporary, ignore_errors=True)
            raise

    def extract_frames(self, media: MediaInput, duration_ms: int) -> tuple[Path, list[ExtractedFrame]]:
        temporary = Path(tempfile.mkdtemp(prefix="imagefind-frames-"))
        output = temporary / "frame-%08d.jpg"
        expression = "isnan(prev_selected_t)+gte(t-prev_selected_t\\,8)+gt(scene\\,0.30)*gte(t-prev_selected_t\\,1)"
        command = [
            self.ffmpeg_path(),
            "-hide_banner",
            "-loglevel",
            "info",
            "-threads",
            str(self.settings.ai_cpu_threads),
        ]
        command.extend(media.ffmpeg_args())
        command.extend(
            [
                "-an",
                "-sn",
                "-vf",
                f"scale='min(640,iw)':-2,select='{expression}',showinfo",
                "-fps_mode",
                "vfr",
                "-q:v",
                "4",
                "-threads",
                str(self.settings.ai_cpu_threads),
                str(output),
            ]
        )
        try:
            result = self._run(command)
        except Exception:
            shutil.rmtree(temporary, ignore_errors=True)
            raise
        times = [int(float(value) * 1000) for value in _PTS.findall(result.stderr.decode(errors="replace"))]
        files = sorted(temporary.glob("frame-*.jpg"))
        if len(times) != len(files):
            times = [min(index * 8000, max(0, duration_ms - 1)) for index in range(len(files))]
        frames = []
        for index, (path, timestamp) in enumerate(zip(files, times, strict=True)):
            next_time = times[index + 1] if index + 1 < len(times) else min(duration_ms, timestamp + 8000)
            frames.append(ExtractedFrame(path, timestamp, timestamp, max(timestamp + 1, next_time)))
        return temporary, frames

    def extract_embedded_subtitles(self, media: MediaInput, probe: dict) -> list[SubtitleCue]:
        cues: list[SubtitleCue] = []
        for stream in probe["raw"].get("streams", []):
            if stream.get("codec_type") != "subtitle" or stream.get("codec_name") not in TEXT_SUBTITLE_CODECS:
                continue
            command = [self.ffmpeg_path(), "-v", "error"]
            command.extend(media.ffmpeg_args())
            command.extend(["-map", f"0:{stream['index']}", "-f", "webvtt", "pipe:1"])
            try:
                result = self._run(command)
            except RuntimeError:
                continue
            cues.extend(parse_subtitles(result.stdout.decode("utf-8", errors="replace"), "vtt"))
        return cues

    def sidecar_subtitles(self, video: dict) -> list[SubtitleCue]:
        if video.get("source_kind") != "local":
            return []
        path = Path(video["location"])
        cues: list[SubtitleCue] = []
        for suffix in (".srt", ".vtt", ".ass", ".ssa"):
            for candidate in path.parent.glob(path.stem + "*" + suffix):
                try:
                    content = candidate.read_text(encoding="utf-8-sig", errors="replace")
                    cues.extend(parse_subtitles(content, suffix.lstrip(".")))
                except OSError:
                    continue
        return cues


def _bitrate(value) -> int | None:
    try:
        parsed = int(value or 0)
        return parsed if parsed > 0 else None
    except (ValueError, TypeError):
        return None
