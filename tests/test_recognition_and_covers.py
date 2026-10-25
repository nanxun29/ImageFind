from __future__ import annotations

import asyncio
import io
import json

import httpx
import pytest
from imagefind.config import Settings
from imagefind.covers import CoverService
from imagefind.database import utcnow
from imagefind.main import create_app
from imagefind.media import ExtractedFrame
from imagefind.recognition import recognition_config
from PIL import Image


def setup(tmp_path):
    settings = Settings(data_dir=tmp_path / "data", embedding_backend="hash", upload_reserve_gb=0)
    settings.prepare()
    app = create_app(settings)
    service = app.state.services
    _, token = service.auth.create_api_token("test")
    now = utcnow()
    with service.db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            ("source", "local", "本地", json.dumps({"path": str(tmp_path)}), now, now),
        )
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,"
            "location,fingerprint,duration_ms,created_at,updated_at) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            ("video", "source", "video.mp4", "video.mp4", str(tmp_path / "video.mp4"), "fp", 8000, now, now),
        )
    return app, service, {"Authorization": f"Bearer {token}"}


def image_bytes(size=(120, 240), color="red", format="PNG"):
    output = io.BytesIO()
    Image.new("RGB", size, color).save(output, format)
    return output.getvalue()


def test_cover_input_normalization_limits_and_orientation():
    image = Image.new("RGB", (400, 200), "blue")
    exif = image.getexif()
    exif[274] = 6
    source = io.BytesIO()
    image.save(source, "JPEG", exif=exif)
    normalized = Image.open(io.BytesIO(CoverService.normalize(source.getvalue())))
    assert normalized.size == (200, 400)
    assert normalized.format == "WEBP"
    assert Image.open(io.BytesIO(CoverService.normalize(image_bytes((2400, 1200))))).size == (1920, 960)
    with pytest.raises(ValueError):
        CoverService.normalize(b"invalid")
    with pytest.raises(ValueError):
        CoverService.normalize(b"x" * (10 * 1024 * 1024 + 1))
    with pytest.raises(ValueError):
        CoverService.normalize(image_bytes(format="GIF"))


def test_cover_failed_and_obsolete_jobs_keep_last_selection_and_restore(tmp_path, monkeypatch):
    _, service, _ = setup(tmp_path)
    first = service.covers.submit("video", image_bytes())
    service.covers.generate(first["job_id"], {"video_id": "video", **first})
    old = service.covers.read("video")
    assert old and old.is_file()
    broken = service.covers.submit("video", timestamp_ms=2000)
    monkeypatch.setattr(
        service.media, "acquire_input", lambda *args, **kwargs: (_ for _ in ()).throw(RuntimeError("remote offline"))
    )
    with pytest.raises(RuntimeError):
        service.covers.generate(broken["job_id"], {"video_id": "video", "timestamp_ms": 2000, **broken})
    assert service.covers.read("video") == old and old.is_file()
    stale = service.covers.submit("video", image_bytes(color="green"))
    latest = service.covers.submit("video", image_bytes(color="blue"))
    service.covers.generate(stale["job_id"], {"video_id": "video", **stale})
    assert service.covers.read("video") == old
    service.covers.generate(latest["job_id"], {"video_id": "video", **latest})
    assert service.covers.read("video").name == latest["version"] + ".webp"
    assert not old.exists()
    pending = service.covers.submit("video", image_bytes())
    service.covers.restore("video")
    service.covers.generate(pending["job_id"], {"video_id": "video", **pending})
    assert service.covers.read("video") is None


def test_recognition_patch_persists_intent_without_automatically_queuing(tmp_path):
    app, service, headers = setup(tmp_path)

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert recognition_config(service.db) == {"visual": True, "ocr": True, "faces": True}
            response = await client.patch(
                "/api/v1/models/config",
                headers=headers,
                json={"recognition_enabled": {"visual": False, "ocr": False, "faces": False}},
            )
            assert response.status_code == 200
            assert not any(response.json()["recognition_enabled"].values())
            assert service.models.runnable_component_versions() == {"visual": None, "ocr": None, "faces": None}
            assert service.reconcile_ai() == []
            reopened = create_app(service.settings)
            assert not any(recognition_config(reopened.state.services.db).values())
            assert (
                await client.patch(
                    "/api/v1/models/config", headers=headers, json={"recognition_enabled": {"visual": True}}
                )
            ).status_code == 200
            assert service.jobs.list() == []
            assert service.reconcile_ai(manual=False) == []
            assert (await client.post("/api/v1/index/reconcile", headers=headers)).json()["queued"] == 1

    asyncio.run(scenario())


def test_running_index_uses_start_config_and_disabled_indices_survive(tmp_path, monkeypatch):
    _, service, _ = setup(tmp_path)
    chosen = service.covers.submit("video", image_bytes((360, 640)))
    service.covers.generate(chosen["job_id"], {"video_id": "video", "version": chosen["version"]})
    cover_path = service.covers.read("video")
    cover_bytes = cover_path.read_bytes()
    extraction = tmp_path / "frames"
    extraction.mkdir()
    frame = extraction / "f.jpg"
    frame.write_bytes(image_bytes((320, 180)))
    service.db.set_setting("recognition_enabled", {"visual": True, "ocr": False, "faces": False})

    def probe(_):
        service.db.set_setting("recognition_enabled", {"visual": False, "ocr": False, "faces": False})
        return {
            "raw": {"streams": []},
            "duration_ms": 8000,
            "width": 320,
            "height": 180,
            "codec": "h264",
            "container": "mp4",
        }

    monkeypatch.setattr(service.media, "probe", probe)
    monkeypatch.setattr(service.media, "extract_frames", lambda *_: (extraction, [ExtractedFrame(frame, 0, 0, 8000)]))
    monkeypatch.setattr(
        service.media, "extract_embedded_subtitles", lambda *_: pytest.fail("Disabled subtitles must not run")
    )
    service.indexer.index("test", "video")
    with service.db.transaction() as conn:
        old = conn.execute("SELECT id,vector_blob FROM frames WHERE video_id='video'").fetchone()
        assert old["vector_blob"] is not None
        conn.execute(
            "INSERT INTO text_entries(id,video_id,frame_id,kind,raw_text,tokens,start_ms,end_ms,created_at) "
            "VALUES(?,?,?,?,?,?,?,?,?)",
            ("old-sub", "video", old["id"], "subtitle", "旧字幕", "旧 字 幕", 0, 8000, utcnow()),
        )
        conn.execute(
            "INSERT INTO text_entries(id,video_id,frame_id,kind,raw_text,tokens,created_at) VALUES(?,?,?,?,?,?,?)",
            ("old-ocr", "video", old["id"], "ocr", "旧文字", "旧 文 字", utcnow()),
        )
        conn.execute(
            "INSERT INTO people(id,name,normalized_name,is_named,face_count,created_at,updated_at) "
            "VALUES('old-person','人物','人物',1,1,?,?)",
            (utcnow(), utcnow()),
        )
        conn.execute(
            "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,vector_blob,created_at) "
            "VALUES('old-face',?,'video','old-person','[0,0,10,10]',1,?,?)",
            (old["id"], old["vector_blob"], utcnow()),
        )
    # The second job starts with all recognition disabled, but basic parsing still runs.
    extraction.mkdir(exist_ok=True)
    frame.write_bytes(image_bytes((320, 180), color="blue"))
    service.indexer.index("test2", "video")
    assert service.covers.read("video") == cover_path
    assert cover_path.read_bytes() == cover_bytes
    with service.db.read() as conn:
        assert (
            conn.execute("SELECT vector_blob FROM frames WHERE id=?", (old["id"],)).fetchone()[0] == old["vector_blob"]
        )
        assert conn.execute("SELECT raw_text FROM text_entries WHERE id='old-sub'").fetchone()[0] == "旧字幕"
        assert conn.execute("SELECT raw_text FROM text_entries WHERE id='old-ocr'").fetchone()[0] == "旧文字"
        assert conn.execute("SELECT person_id FROM faces WHERE id='old-face'").fetchone()[0] == "old-person"
        row = conn.execute(
            "SELECT basic_fingerprint,visual_model_version,status FROM videos WHERE id='video'"
        ).fetchone()
        assert (
            row["basic_fingerprint"] == "fp" and row["visual_model_version"] == "hash-v1" and row["status"] == "indexed"
        )


def test_cover_api_auth_version_and_current_frame_preview(tmp_path, monkeypatch):
    app, service, headers = setup(tmp_path)
    monkeypatch.setattr(
        service.covers, "preview", lambda video_id, timestamp_ms: CoverService.normalize(image_bytes(color="blue"))
    )

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert (
                await client.post("/api/v1/videos/video/cover", files={"file": ("cover.png", image_bytes())})
            ).status_code == 401
            result = await client.post(
                "/api/v1/videos/video/cover", headers=headers, files={"file": ("cover.png", image_bytes())}
            )
            assert result.status_code == 202
            pending = result.json()
            assert (await client.get("/api/v1/jobs/" + pending["job_id"], headers=headers)).json()["lane"] == "cover"
            service.covers.generate(pending["job_id"], {"video_id": "video", **pending})
            detail = (await client.get("/api/v1/videos/video", headers=headers)).json()
            assert pending["version"] in detail["thumbnail_url"]
            assert (await client.get(detail["thumbnail_url"], headers=headers)).headers["content-type"] == "image/webp"
            preview = await client.post(
                "/api/v1/videos/video/cover/preview", headers=headers, data={"timestamp_ms": 2000}
            )
            assert preview.status_code == 200 and preview.headers["content-type"] == "image/webp"
            assert (await client.delete("/api/v1/videos/video/cover", headers=headers)).status_code == 204
            assert (await client.get("/api/v1/videos/video", headers=headers)).json()["cover_version"] is None

    asyncio.run(scenario())


def test_full_backup_preserves_custom_cover_and_recognition_flags(tmp_path):
    _, source, _ = setup(tmp_path / "original")
    pending = source.covers.submit("video", image_bytes())
    source.covers.generate(pending["job_id"], {"video_id": "video", **pending})
    source.db.set_setting("recognition_enabled", {"visual": False, "ocr": True, "faces": False})
    source.db.set_setting("recognition_manual_pending", ["ocr"])
    artifact = source.backups.export("full", "backup password for tests")
    settings = Settings(data_dir=tmp_path / "restored", embedding_backend="hash", upload_reserve_gb=0)
    settings.prepare()
    restored = create_app(settings).state.services
    try:
        result = restored.backups.restore(artifact.path, "backup password for tests", True)
        assert result["counts"]["video_covers"] == 1
        assert restored.covers.read("video").is_file()
        assert restored.covers.read("video").parent == restored.settings.data_dir / "covers"
        assert Image.open(restored.covers.read("video")).size == (120, 240)
        assert recognition_config(restored.db) == {"visual": False, "ocr": True, "faces": False}
        assert restored.db.setting("recognition_manual_pending") == ["ocr"]
    finally:
        artifact.cleanup()
