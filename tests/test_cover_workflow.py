import asyncio
import io

import httpx
import pytest
from imagefind.database import utcnow
from PIL import Image
from test_uploads_and_storage import _app


def setup_video(tmp_path):
    app, media, source, headers = _app(tmp_path)
    (media / "test.mp4").write_bytes(b"video")
    service = app.state.services
    service.scanner.refresh_path("scan", source, "test.mp4")
    with service.db.transaction() as conn:
        video = conn.execute("SELECT id FROM videos").fetchone()["id"]
        conn.execute("UPDATE videos SET duration_ms=10000,width=1920,height=1080 WHERE id=?", (video,))
    return app, service, video, headers


def picture(color="red"):
    output = io.BytesIO()
    Image.new("RGB", (80, 50), color).save(output, "PNG")
    return output.getvalue()


def add_frame(service, video, root, frame, timestamp, confidence=0.95, face=True):
    path = root / f"{frame}.png"
    path.write_bytes(picture())
    now = utcnow()
    with service.db.transaction() as conn:
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
            "thumbnail_path,created_at) VALUES(?,?,?,?,?,?,?)",
            (frame, video, timestamp, timestamp, timestamp + 1, str(path), now),
        )
        if face:
            conn.execute(
                "INSERT INTO people(id,name,normalized_name,created_at,updated_at) "
                "VALUES('person','Person','person',?,?) ON CONFLICT DO NOTHING",
                (now, now),
            )
            conn.execute(
                "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,"
                "created_at) VALUES(?,?,?,?,?,?,?)",
                ("face-" + frame, frame, video, "person", "[100,100,800,900]", confidence, now),
            )
    return path


def test_cover_paused_version_protection_failure_cleanup_and_restore(tmp_path, monkeypatch):
    app, service, video, _ = setup_video(tmp_path)
    add_frame(service, video, tmp_path, "first", 10, face=False)
    add_frame(service, video, tmp_path, "face", 2000)
    service.covers.select_automatic(video)
    with service.db.read() as conn:
        assert (
            conn.execute("SELECT auto_cover_frame_id FROM videos WHERE id=?", (video,)).fetchone()[
                "auto_cover_frame_id"
            ]
            == "face"
        )
    service.resources.configure({"disk_reserve_gb": 0, "memory_reserve_mb": 1})
    service.resources.set_manual_pause(True)
    abandoned = service.covers.submit(video, picture())
    service.jobs.request_cancel(abandoned["job_id"])
    assert not (service.covers.root / (abandoned["version"] + ".upload")).exists()
    cancelled_before_handler = service.covers.submit(video, picture())
    leased = service.jobs._claim(lane="cover")
    service.jobs.request_cancel(cancelled_before_handler["job_id"])
    asyncio.run(service.jobs._execute_claimed(*leased))
    assert not (service.covers.root / (cancelled_before_handler["version"] + ".upload")).exists()
    first = service.covers.submit(video, picture())
    second = service.covers.submit(video, frame_id="face")
    assert service.resources.status()["lanes"]["cover"]["queued"] == 2
    assert service.jobs._claim(lane="scan") is None
    claimed = service.jobs._claim(lane="cover")
    assert claimed and claimed[0] == first["job_id"]
    asyncio.run(service.jobs._execute_claimed(*claimed))
    claimed = service.jobs._claim(lane="cover")
    asyncio.run(service.jobs._execute_claimed(*claimed))
    assert service.covers.read(video).name == second["version"] + ".webp"
    assert not (service.covers.root / (first["version"] + ".upload")).exists()
    failed = service.covers.submit(video, timestamp_ms=2000)
    monkeypatch.setattr(service.media, "acquire_input", lambda *a, **k: (_ for _ in ()).throw(OSError("decode failed")))
    asyncio.run(service.jobs._execute_claimed(*service.jobs._claim(lane="cover")))
    with service.db.read() as conn:
        row = conn.execute("SELECT version,pending_version FROM video_covers WHERE video_id=?", (video,)).fetchone()
        assert row["pending_version"] is None and row["version"] == second["version"]
    assert not (service.covers.root / (failed["version"] + ".upload")).exists()
    service.covers.restore(video)
    assert service.covers.read(video) is None
    with service.db.read() as conn:
        assert (
            conn.execute("SELECT auto_cover_frame_id FROM videos WHERE id=?", (video,)).fetchone()[
                "auto_cover_frame_id"
            ]
            == "face"
        )


def test_cover_candidates_time_pagination_permissions_and_video_ownership(tmp_path):
    app, service, video, headers = setup_video(tmp_path)
    add_frame(service, video, tmp_path, "one", 100)
    add_frame(service, video, tmp_path, "duplicate", 100)
    add_frame(service, video, tmp_path, "two", 200)
    add_frame(service, video, tmp_path, "no-face", 300, face=False)
    assert service.covers.candidates(video, limit=1)["next_after_ms"] == 100
    assert [r["timestamp_ms"] for r in service.covers.candidates(video, after_ms=100)["items"]] == [200]
    with pytest.raises(ValueError):
        service.covers.submit(video, frame_id="no-face")

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert (await client.get(f"/api/v1/videos/{video}/cover/candidates")).status_code == 401
            response = await client.get(f"/api/v1/videos/{video}/cover/candidates", headers=headers)
            assert response.status_code == 200 and len(response.json()["items"]) == 2
            assert (
                await client.post("/api/v1/videos/missing/cover", headers=headers, data={"frame_id": "one"})
            ).status_code == 404
            poster = (await client.get(f"/api/v1/videos/{video}", headers=headers)).json()
            assert poster["thumbnail_url"]

    asyncio.run(scenario())


def test_existing_video_policy_keeps_legacy_poster_and_manual_takes_priority(tmp_path):
    app, service, video, headers = setup_video(tmp_path)
    add_frame(service, video, tmp_path, "first", 0, face=False)
    add_frame(service, video, tmp_path, "person-frame", 2000)
    with service.db.transaction() as conn:
        conn.execute("UPDATE videos SET auto_cover_policy='legacy' WHERE id=?", (video,))
    service.db.initialize()
    service.covers.select_automatic(video)
    with service.db.read() as conn:
        row = conn.execute("SELECT auto_cover_policy,auto_cover_frame_id FROM videos WHERE id=?", (video,)).fetchone()
        assert row["auto_cover_policy"] == "legacy" and row["auto_cover_frame_id"] is None
    manual = service.covers.submit(video, picture())
    service.covers.generate(manual["job_id"], {"version": manual["version"], "video_id": video})
    service.covers.select_automatic(video)
    assert service.covers.read(video).name == manual["version"] + ".webp"


def test_schema_upgrade_classifies_existing_and_new_videos(tmp_path):
    app, service, video, _ = setup_video(tmp_path)
    with service.db.transaction() as conn:
        conn.execute("ALTER TABLE videos DROP COLUMN auto_cover_policy")
        conn.execute("ALTER TABLE videos DROP COLUMN auto_cover_frame_id")
    service.db.initialize()
    with service.db.transaction() as conn:
        assert (
            conn.execute("SELECT auto_cover_policy FROM videos WHERE id=?", (video,)).fetchone()["auto_cover_policy"]
            == "legacy"
        )
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,"
            "fingerprint,created_at,updated_at) SELECT 'new-video',source_id,'new.mp4',"
            "'new.mp4','new.mp4','new',created_at,updated_at FROM videos WHERE id=?",
            (video,),
        )
        assert (
            conn.execute("SELECT auto_cover_policy FROM videos WHERE id='new-video'").fetchone()["auto_cover_policy"]
            == "people_v1"
        )


@pytest.mark.parametrize(
    "error,status",
    [
        (TimeoutError("timed out"), 504),
        (__import__("imagefind.inference", fromlist=["InferenceBusy"]).InferenceBusy("busy"), 503),
    ],
)
def test_search_reports_timeout_without_retry(tmp_path, monkeypatch, error, status):
    app, service, _, headers = setup_video(tmp_path)
    calls = []

    def search(**kwargs):
        calls.append(1)
        raise error

    monkeypatch.setattr(service.search, "search", search)

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            response = await client.post("/api/v1/search", headers=headers, json={"text": "search"})
            assert response.status_code == status

    asyncio.run(scenario())
    assert len(calls) == 1


def test_recent_playback_sort_places_unplayed_videos_last(tmp_path):
    from imagefind.api import videos

    app, service, video, _ = setup_video(tmp_path)
    with service.db.transaction() as conn:
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,"
            "fingerprint,created_at,updated_at) SELECT 'never-played',source_id,"
            "'new.mp4','new.mp4','new.mp4','new',created_at,updated_at FROM videos WHERE "
            "id=?",
            (video,),
        )
        conn.execute(
            "INSERT INTO video_state(video_id,last_played_at,updated_at) VALUES(?,?,?)", (video, utcnow(), utcnow())
        )
    assert videos(service, {}, sort="last_played")[0]["id"] == video
