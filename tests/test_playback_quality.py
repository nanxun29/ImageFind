from __future__ import annotations

import asyncio
import threading
import time
from pathlib import Path
from types import SimpleNamespace

import httpx
import pytest
from fastapi import FastAPI
from imagefind.api import require_auth, router, services
from imagefind.playback_quality import PlaybackQualityService, output_size


class FakeMedia:
    def probe(self, _):
        return {"width": 1920, "height": 1080, "duration_ms": 60000}

    def input_for(self, video):
        return video


@pytest.fixture
def quality(tmp_path, monkeypatch):
    video = {"id": "v", "fingerprint": "one", "width": 1920, "height": 1080, "duration_ms": 60000}
    preview = SimpleNamespace(
        _video=lambda _: dict(video),
        _available_encoders=lambda: {"libx264"},
        _lock=threading.RLock(),
        settings=SimpleNamespace(preview_dir=tmp_path, preview_window_seconds=180),
        media=FakeMedia(),
    )
    service = PlaybackQualityService(preview)
    service._thread = SimpleNamespace(join=lambda **_: None)
    return service, video


@pytest.mark.parametrize(
    "width,height,profile,expected",
    [
        (3840, 2160, "1080p", (1920, 1080)),
        (1080, 1920, "720p", (720, 1280)),
        (640, 360, "720p", (640, 360)),
        (1921, 1081, "480p", (852, 480)),
    ],
)
def test_preserves_aspect_even_dimensions_and_never_upscales(width, height, profile, expected):
    assert output_size(width, height, profile) == expected


def test_compatible_supports_small_video_and_independent_release(quality):
    service, video = quality
    video.update(width=320, height=180, fingerprint="small")
    first = service.create("v", "compatible", 12000)
    second = service.create("v", "compatible", 12000)
    assert (first["width"], first["height"]) == (320, 180)
    key = service._sessions[first["session_id"]]["key"]
    stopped = []
    task = service._tasks[key]
    task.update(status="ready", process=SimpleNamespace(poll=lambda: None, terminate=lambda: stopped.append(True)))
    service.release(first["session_id"])
    assert not stopped
    assert service.status(second["session_id"])["status"] == "ready"
    service.release(second["session_id"])
    assert stopped == [True]
    assert task["status"] == "cancelled"
    service.release(second["session_id"])
    assert stopped == [True]
    replacement = service.create("v", "compatible", 12000)
    assert replacement["status"] == "queued"
    assert service._tasks[key] is not task


def test_media_reads_only_renew_legacy_leases(quality):
    service, _ = quality
    old = service.create("v", "compatible", 0, legacy=True)
    current = service.create("v", "compatible", 0)
    key = service._sessions[old["session_id"]]["key"]
    soon = time.monotonic() + 2
    for lease in service._sessions.values():
        lease["expires"] = soon
    service.touch_legacy(key)
    assert service._sessions[old["session_id"]]["expires"] > soon + 80
    assert service._sessions[current["session_id"]]["expires"] == soon


def test_cancelled_task_never_starts_encoder(quality, monkeypatch):
    service, _ = quality
    result = service.create("v", "compatible", 0)
    key = service._sessions[result["session_id"]]["key"]
    task = service._tasks[key]
    service.release(result["session_id"])
    monkeypatch.setattr(
        "imagefind.playback_quality.subprocess.Popen", lambda *a, **k: pytest.fail("started after release")
    )
    service._encode(task, False)
    assert not service._queue


@pytest.mark.parametrize("ready", [False, True])
def test_last_release_reaps_uncooperative_encoder(quality, monkeypatch, ready):
    import subprocess

    service, _ = quality
    result = service.create("v", "compatible", 0)
    task = service._tasks[service._sessions[result["session_id"]]["key"]]
    started = threading.Event()
    events = []

    class Process:
        killed = False

        def poll(self):
            return 0 if self.killed else None

        def terminate(self):
            events.append("terminate")

        def wait(self, timeout=None):
            if not self.killed:
                raise subprocess.TimeoutExpired("ffmpeg", timeout)
            events.append("wait")
            return 0

        def kill(self):
            self.killed = True
            events.append("kill")

    process = Process()

    def launch(*args, **kwargs):
        if ready:
            directory = service.preview.settings.preview_dir / task["key"]
            (directory / "index.m3u8").write_text("#EXTM3U\n#EXTINF:15,\nsegment-00000.ts\n")
        started.set()
        return process

    service.preview.media.ffmpeg_path = lambda: "ffmpeg"
    service.preview.media.input_for = lambda _: SimpleNamespace(ffmpeg_args=lambda: ["-i", "source.mp4"])
    monkeypatch.setattr("imagefind.playback_quality.subprocess.Popen", launch)
    service._queue.clear()  # The real worker dequeues this task before encoding.
    if ready:
        service.create("v", "480p", 0)
    worker = threading.Thread(target=service._encode, args=(task, False))
    worker.start()
    assert started.wait(2)
    if ready:
        deadline = time.monotonic() + 2
        while task["status"] != "ready" and time.monotonic() < deadline:
            time.sleep(0.01)
        assert task["status"] == "ready"
        time.sleep(0.02)
        assert not events  # Compatibility playback cannot end early for a queued quality switch.
    service.release(result["session_id"])
    worker.join(2)
    assert not worker.is_alive()
    assert events[-2:] == ["kill", "wait"]
    assert task["process"] is None
    assert not (service.preview.settings.preview_dir / task["key"] / "index.m3u8").exists()
    assert task["key"] not in service.preview._quality_pins


def test_options_probe_filter_and_portrait(quality):
    service, video = quality
    assert [item["id"] for item in service.options("v")["items"]] == ["original", "1080p", "720p", "480p"]
    video.update(width=480, height=854, fingerprint="two")
    options = service.options("v")
    assert [item["id"] for item in options["items"]] == ["original", "480p"]
    assert options["items"][1]["width"] == 480
    video.update(width=0, height=0, fingerprint="three")
    assert service.options("v")["height"] == 1080


def test_probe_failure_keeps_original(quality):
    service, video = quality
    video.update(width=0, height=0)
    service.preview.media.probe = lambda _: (_ for _ in ()).throw(RuntimeError("offline"))
    assert [item["id"] for item in service.options("v")["items"]] == ["original"]
    with pytest.raises(ValueError):
        service.create("v", "720p", 0)


def test_no_encoder_only_original(quality):
    service, _ = quality
    service.preview._available_encoders = lambda: set()
    assert len(service.options("v")["items"]) == 1


def test_identical_requests_merge_but_leases_are_independent(quality):
    service, video = quality
    first = service.create("v", "720p", 12000)
    second = service.create("v", "720p", 12000)
    assert first["session_id"] != second["session_id"]
    assert len(service._tasks) == len(service._queue) == 1
    assert first["source_start_ms"] == 7000
    service.release(first["session_id"])
    assert service.status(second["session_id"])["status"] == "queued"
    service.create("v", "480p", 12000)
    video["fingerprint"] = "changed"
    service.create("v", "720p", 12000)
    assert len(service._tasks) == 3


def test_expiry_stops_encoder_and_unpins_cache(quality):
    service, _ = quality
    result = service.create("v", "720p", 12000)
    key = service._sessions[result["session_id"]]["key"]
    stopped = []
    service._tasks[key]["process"] = SimpleNamespace(poll=lambda: None, terminate=lambda: stopped.append(True))
    service._sessions[result["session_id"]]["expires"] = time.monotonic() - 1
    with pytest.raises(KeyError):
        service.status(result["session_id"])
    assert stopped
    assert key not in service.preview._quality_pins


def test_status_renews_and_video_deletion_releases(quality):
    service, _ = quality
    result = service.create("v", "480p", 0)
    service._sessions[result["session_id"]]["expires"] = time.monotonic() + 1
    service.status(result["session_id"])
    assert service._sessions[result["session_id"]]["expires"] > time.monotonic() + 80
    service.remove_video("v")
    assert not service._sessions
    assert not service.preview._quality_pins


def test_worker_serializes_requests_and_falls_back_from_hardware(quality):
    service, _ = quality
    service.create("v", "720p", 10000)
    service.create("v", "480p", 10000)
    service._hardware_available = lambda: True
    service.preview._evict = lambda: None
    calls = []

    def encode(task, hardware):
        calls.append((task["quality"], hardware))
        if hardware:
            raise RuntimeError("device failed")
        task.update(status="ready", end=30000, finished=True)
        if task["quality"] == "480p":
            service._closed = True

    service._encode = encode
    service._run()
    assert calls == [("720p", True), ("720p", False), ("480p", True), ("480p", False)]
    assert all(task["status"] == "ready" for task in service._tasks.values())


def test_api_validation_auth_and_expired_session(quality):
    service, _ = quality
    app = FastAPI()
    app.include_router(router)
    app.dependency_overrides[services] = lambda: SimpleNamespace(playback_quality=service)

    async def exercise():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            app.state.services = SimpleNamespace(auth=SimpleNamespace(session=lambda _: None, api_token=lambda _: None))
            response = await client.get("/api/v1/videos/v/qualities")
            assert response.status_code in {401, 403}
            app.dependency_overrides[require_auth] = lambda: {"id": "admin"}
            assert (await client.get("/api/v1/videos/v/qualities")).status_code == 200
            assert (await client.post("/api/v1/videos/v/playback-sessions", json={"quality": "4k"})).status_code == 422
            assert (
                await client.post("/api/v1/videos/v/playback-sessions", json={"quality": "480p", "start_ms": -1})
            ).status_code == 422
            result = (
                await client.post("/api/v1/videos/v/playback-sessions", json={"quality": "720p", "start_ms": 20000})
            ).json()
            assert result["source_start_ms"] == 15000
            preview = (
                await client.post("/api/v1/videos/v/preview", json={"start_ms": 10000, "wait_ready": False})
            ).json()
            assert preview["quality"] == "compatible"
            assert preview["status"] == "queued"
            assert (await client.delete("/api/v1/playback-sessions/" + preview["session_id"])).status_code == 200
            assert (await client.delete("/api/v1/playback-sessions/" + result["session_id"])).status_code == 200
            assert (await client.get("/api/v1/playback-sessions/" + result["session_id"])).status_code == 404

    asyncio.run(exercise())


def test_real_transcoding_dimensions_and_hls_window(tmp_path):
    """Use downloaded project-pinned FFmpeg for an actual media regression."""
    import os
    import subprocess

    from imagefind.config import Settings
    from imagefind.media import MediaService
    from imagefind.preview import PreviewService

    ffmpeg = os.environ.get("IMAGEFIND_TEST_FFMPEG", "")
    if not ffmpeg or not Path(ffmpeg).is_file():
        pytest.skip("Set IMAGEFIND_TEST_FFMPEG for actual FFmpeg integration")
    ffprobe = os.environ.get("IMAGEFIND_TEST_FFPROBE", str(Path(ffmpeg).with_name("ffprobe")))
    source = tmp_path / "source.mp4"
    subprocess.run(
        [
            ffmpeg,
            "-v",
            "error",
            "-f",
            "lavfi",
            "-i",
            "testsrc2=size=1280x720:rate=24",
            "-t",
            "24",
            "-c:v",
            "libx264",
            "-preset",
            "ultrafast",
            "-threads",
            "2",
            str(source),
        ],
        check=True,
    )
    settings = Settings(data_dir=tmp_path / "data", ffmpeg_path=ffmpeg, ffprobe_path=ffprobe)
    settings.preview_dir.mkdir(parents=True)
    media = MediaService(settings)
    preview = PreviewService(None, settings, media)
    preview._video = lambda _: {
        "id": "real",
        "fingerprint": "one",
        "location": str(source),
        "width": 1280,
        "height": 720,
        "duration_ms": 24000,
    }
    service = PlaybackQualityService(preview)
    try:
        result = service.create("real", "480p", 10000)
        deadline = time.monotonic() + 30
        while result["status"] != "ready" and time.monotonic() < deadline:
            time.sleep(0.1)
            result = service.status(result["session_id"])
            assert result["status"] != "failed", result["error"]
        assert result["status"] == "ready"
        assert result["source_start_ms"] == 5000
        assert result["source_end_ms"] > 10000
        playlist = settings.preview_dir / result["playlist_url"].split("/")[-2] / "index.m3u8"
        probed = media.probe(SimpleNamespace(ffmpeg_args=lambda: ["-i", str(playlist)]))
        assert (probed["width"], probed["height"]) == (852, 480)
        assert probed["codec"] == "h264"
        subprocess.run(
            [
                os.environ.get("IMAGEFIND_TEST_DECODER", ffmpeg),
                "-v",
                "error",
                "-i",
                str(playlist),
                "-t",
                "1",
                "-f",
                "null",
                "-",
            ],
            check=True,
        )
        export = os.environ.get("IMAGEFIND_TEST_QUALITY_EXPORT")
        if export:
            import shutil

            while not result["finished"] and time.monotonic() < deadline:
                time.sleep(0.1)
                result = service.status(result["session_id"])
            destination = Path(export)
            destination.mkdir(parents=True, exist_ok=True)
            shutil.copy2(source, destination / "source.mp4")
            for file in playlist.parent.glob("*"):
                if file.suffix in {".m3u8", ".ts"}:
                    shutil.copy2(file, destination / file.name)
    finally:
        service.close()
