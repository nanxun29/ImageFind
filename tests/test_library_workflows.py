import asyncio
import hashlib

import httpx
import pytest
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app
from imagefind.tag_examples import example_evidence, reference_frames, save_references
from imagefind.upload_layout import upload_directory
from imagefind.vectors import pack_vector


@pytest.fixture
def library(tmp_path, monkeypatch):
    settings = Settings(data_dir=tmp_path / "data", embedding_backend="hash", upload_reserve_gb=0, upload_chunk_mb=1)
    settings.prepare()
    app = create_app(settings)
    services = app.state.services
    media = tmp_path / "media"
    media.mkdir()
    source = services.sources.add_local("Library", str(media))
    services.storage.set_writable(source, True)
    _, token = services.auth.create_api_token("local-test")
    monkeypatch.setattr(services.models, "component_versions", lambda: {"visual": "v1", "ocr": None, "faces": None})
    now = utcnow()
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO collections(id,name,description,created_at,updated_at) "
            "VALUES('collection','Collection','',?,?)",
            (now, now),
        )
        conn.execute(
            "INSERT INTO tag_groups(id,name,selection_mode,sort_order,created_at,"
            "updated_at) VALUES('group','Kind','multi',0,?,?)",
            (now, now),
        )
        conn.execute(
            "INSERT INTO tags(id,group_id,name,ai_enabled,ai_method,created_at,"
            "updated_at) VALUES('example','group','Example',1,'examples',?,?)",
            (now, now),
        )
        for identifier, vector in [
            ("reference", [1.0, 0.0, 0.0]),
            ("match", [0.99, 0.01, 0.0]),
            ("other", [0.0, 1.0, 0.0]),
        ]:
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,"
                "fingerprint,indexed_fingerprint,basic_fingerprint,visual_model_version,"
                "status,created_at,updated_at) "
                "VALUES(?,?,?,?,?,100,'fp','fp','fp','v1','indexed',?,?)",
                (identifier, source, identifier + ".mp4", identifier + ".mp4", "", now, now),
            )
            conn.execute(
                "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
                "thumbnail_path,vector_blob,embedding,created_at) VALUES(?,?,1000,0,2000,'',"
                "?,?::vector,?)",
                (identifier + "-frame", identifier, pack_vector(vector), str(vector), now),
            )
    yield app, services, media, source, {"Authorization": f"Bearer {token}"}
    services.db.close()


def test_directory_is_stable_utc_and_distributed():
    digest = hashlib.sha256(b"movie").hexdigest()
    assert (
        upload_directory("selected/folder", "2026-11-01T00:15:00+08:00", digest)
        == f"selected/folder/2026/10/{digest[:2]}"
    )
    with pytest.raises(ValueError):
        upload_directory("../escape", utcnow(), digest)
    with pytest.raises(ValueError):
        upload_directory("", utcnow(), "bad")


def test_new_upload_uses_saved_directory_and_legacy_upload_keeps_path(library):
    _, services, media, source, _ = library
    uploads = services.uploads
    payload = b"video payload"
    created = uploads.create(source, "selected", "movie.mp4", len(payload))
    uploads.receive_chunk(created["id"], 0, payload)
    uploads.complete(created["id"])
    row = uploads._get(created["id"])
    uploads.transfer(row["job_id"], created["id"])
    finished = uploads._get(created["id"])
    directory = upload_directory("selected", row["created_at"], hashlib.sha256(payload).hexdigest())
    assert finished["target_directory"] == directory
    assert (media / directory / "movie.mp4").read_bytes() == payload
    assert uploads._destination_directory(finished, hashlib.sha256(payload).hexdigest()) == directory
    assert (
        uploads._destination_directory({"relative_path": "original", "storage_layout": "legacy"}, "unused")
        == "original"
    )


def test_examples_match_exclude_training_and_preserve_revision(library):
    _, services, _, _, _ = library
    save_references(services.db, "example", ["reference-frame"])
    with services.db.read() as conn:
        revision = conn.execute("SELECT updated_at FROM tags WHERE id='example'").fetchone()[0]
    score, evidence = example_evidence(services.db, "match", "example", "v1")
    assert score > 0.99 and evidence[0]["frame_id"] == "match-frame"
    assert example_evidence(services.db, "reference", "example", "v1") == (-1.0, [])
    assert example_evidence(services.db, "match", "example", "v2") == (-1.0, [])
    assert reference_frames(services.db, "example", "v1")[0]["valid"] is True
    assert reference_frames(services.db, "example", "v2")[0]["valid"] is False
    save_references(services.db, "example", ["reference-frame"])
    with services.db.read() as conn:
        assert conn.execute("SELECT updated_at FROM tags WHERE id='example'").fetchone()[0] == revision
    with services.db.transaction() as conn:
        conn.execute("DELETE FROM frames WHERE id='reference-frame'")
    assert reference_frames(services.db, "example", "v1")[0]["valid"] is False


def test_collection_filter_and_atomic_conflict(library):
    app, services, _, _, headers = library

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            first = await client.post(
                "/api/v1/collections/collection/videos",
                json={"video_ids": ["match"], "append": True, "unassigned_only": True},
            )
            assert first.status_code == 200, first.text
            rows = (await client.get("/api/v1/videos?unassigned_only=true&q=match")).json()
            assert rows == []
            conflict = await client.post(
                "/api/v1/collections/collection/videos",
                json={"video_ids": ["match", "other"], "append": True, "unassigned_only": True},
            )
            assert conflict.status_code == 409, conflict.text
            assert conflict.json()["detail"]["video_ids"] == ["match"]
            with services.db.read() as conn:
                assert conn.execute("SELECT 1 FROM collection_videos WHERE video_id='other'").fetchone() is None

    asyncio.run(scenario())


def test_example_api_preview_has_evidence_and_no_assignment(library):
    app, services, _, _, headers = library

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            response = await client.put("/api/v1/tags/example/examples", json={"frame_ids": ["reference-frame"]})
            assert response.status_code == 200, response.text
            response = await client.post(
                "/api/v1/tags/example/examples/preview", json={"video_ids": ["match", "reference"]}
            )
            assert response.status_code == 200, response.text
            rows = response.json()["results"]
            assert rows[0]["matched"] is True and rows[0]["evidence"][0]["reference_thumbnail_url"]
            assert rows[1]["matched"] is False
            with services.db.read() as conn:
                assert conn.execute("SELECT count(*) FROM video_tags").fetchone()[0] == 0
                assert conn.execute("SELECT count(*) FROM tag_suggestions").fetchone()[0] == 0
            bad = await client.put("/api/v1/tags/example/examples", json={"frame_ids": ["missing"]})
            assert bad.status_code == 400
            assert len((await client.get("/api/v1/tags/example/examples")).json()) == 1

    asyncio.run(scenario())


def test_unchanged_examples_preserve_decisions_and_invalid_examples_cannot_apply(library):
    app, services, _, _, headers = library
    save_references(services.db, "example", ["reference-frame"])
    video = services.tag_suggestions._video("match")
    tag = services.tag_suggestions._enabled_tags()[0]
    score, evidence = example_evidence(services.db, "match", "example", "v1")
    services.tag_suggestions._store(video, tag, score, evidence, False)
    with services.db.transaction() as conn:
        conn.execute("UPDATE tag_suggestions SET status='rejected'")

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            same = await client.patch(
                "/api/v1/tags/example", json={"ai_method": "examples", "ai_enabled": True, "example_threshold": 0.75}
            )
            assert same.status_code == 200
            save_references(services.db, "example", ["reference-frame"])
            current = services.tag_suggestions._enabled_tags()[0]
            services.tag_suggestions._store(video, current, score, evidence, False)
            with services.db.read() as conn:
                row = conn.execute("SELECT id,status FROM tag_suggestions").fetchone()
                assert row["status"] == "rejected"
            with services.db.transaction() as conn:
                conn.execute("UPDATE tag_suggestions SET status='pending'")
                conn.execute("DELETE FROM frames WHERE id='reference-frame'")
            accepted = await client.post(
                "/api/v1/tag-suggestions/decide", json={"suggestion_ids": [row["id"]], "action": "accept"}
            )
            assert accepted.status_code == 409, accepted.text
            rejected = await client.post(
                "/api/v1/tag-suggestions/decide", json={"suggestion_ids": [row["id"]], "action": "reject"}
            )
            assert rejected.status_code == 200
            with services.db.read() as conn:
                assert conn.execute("SELECT count(*) FROM video_tags").fetchone()[0] == 0

    asyncio.run(scenario())


def test_reference_limits_are_atomic_and_schema_upgrade_preserves_old_uploads(library):
    _, services, _, source, _ = library
    save_references(services.db, "example", ["reference-frame"])
    with services.db.transaction() as conn:
        for i in range(4):
            conn.execute(
                "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
                "thumbnail_path,embedding,created_at) VALUES(?,'reference',?,0,1,'','[1,0,"
                "0]'::vector,?)",
                (f"extra-{i}", i + 2000, utcnow()),
            )
    with pytest.raises(ValueError, match="最多"):
        save_references(services.db, "example", [f"extra-{i}" for i in range(4)])
    assert len(reference_frames(services.db, "example", "v1")) == 1
    created = services.uploads.create(source, "", "legacy.mp4", 1)
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET storage_layout='legacy' WHERE id=?", (created["id"],))
    services.db.initialize()
    assert services.uploads._get(created["id"])["storage_layout"] == "legacy"
    assert len(reference_frames(services.db, "example", "v1")) == 1


def _people_fixture(services):
    now = utcnow()
    with services.db.transaction() as conn:
        for pid in ("keeper", "duplicate", "other-person"):
            conn.execute(
                "INSERT INTO people(id,name,normalized_name,created_at,updated_at) VALUES(?,?,?,?,?)",
                (pid, pid, pid, now, now),
            )
        for pid, vid, vec in [
            ("keeper", "reference", [1.0, 0.0, 0.0]),
            ("duplicate", "match", [0.0, 1.0, 0.0]),
            ("other-person", "other", [0.0, 0.0, 1.0]),
        ]:
            conn.execute("UPDATE videos SET faces_model_version='face-v1' WHERE id=?", (vid,))
            conn.execute(
                "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,"
                "vector_blob,embedding,created_at) VALUES(?,?,?,?,?,.9,?,?::vector,?)",
                (pid + "-face", vid + "-frame", vid, pid, "[1,2,3,4]", pack_vector(vec), str(vec), now),
            )
        conn.execute(
            "INSERT INTO actors(id,name,person_id,created_at,updated_at) VALUES('actor','Actor','duplicate',?,?)",
            (now, now),
        )


def test_person_merge_preserves_links_and_reindex_memory(library):
    from imagefind.person_corrections import assign_identity, merge_identities

    _, services, _, _, _ = library
    _people_fixture(services)
    with services.db.transaction() as conn:
        assert merge_identities(conn, "keeper", ["duplicate"]) == 2
        assert conn.execute("SELECT person_id FROM actors WHERE id='actor'").fetchone()[0] == "keeper"
        assert conn.execute("SELECT count(*) FROM person_reference_samples WHERE person_id='keeper'").fetchone()[0] == 2
        assert conn.execute("SELECT 1 FROM people WHERE id='duplicate'").fetchone() is None
        # Index replacement removes all live faces; manual identity remains usable.
        conn.execute("DELETE FROM faces WHERE person_id='keeper'")
        assert assign_identity(conn, [0.0, 1.0, 0.0], "face-v1", 0.8) == "keeper"
        assert assign_identity(conn, [0.0, 1.0, 0.0], "face-v2", 0.8) != "keeper"
        assert assign_identity(conn, [0.0, 1.0], "face-v1", 0.8) != "keeper"
        conn.execute("UPDATE videos SET fingerprint='changed' WHERE id='match'")
        assert assign_identity(conn, [0.0, 1.0, 0.0], "face-v1", 0.8) != "keeper"


def test_person_merge_conflict_rolls_back(library):
    from imagefind.person_corrections import merge_identities

    _, services, _, _, _ = library
    _people_fixture(services)
    with pytest.raises(LookupError):
        with services.db.transaction() as conn:
            merge_identities(conn, "keeper", ["duplicate", "missing"])
    with services.db.read() as conn:
        assert conn.execute("SELECT person_id FROM faces WHERE id='duplicate-face'").fetchone()[0] == "duplicate"
        assert conn.execute("SELECT count(*) FROM person_reference_samples").fetchone()[0] == 0


def test_person_routes_split_clear_and_source_deletion(library):
    app, services, _, _, headers = library
    _people_fixture(services)

    async def request():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            merged = await client.post("/api/v1/people/keeper/merge", json={"source_ids": ["duplicate"]})
            assert merged.status_code == 200 and merged.json()["id"] == "keeper"
            data = (await client.get("/api/v1/people/keeper")).json()
            assert data["face_count"] == 2 and data["reference_count"] == 2 and "centroid_blob" not in data
            page = (await client.get("/api/v1/people/page", params={"q": "keeper", "limit": 1})).json()
            assert [p["id"] for p in page["items"]] == ["keeper"]
            faces = (await client.get("/api/v1/people/keeper/faces", params={"limit": 1, "offset": 1})).json()
            assert len(faces) == 1
            split = await client.post(
                "/api/v1/people/keeper/split", json={"face_ids": ["duplicate-face"], "name": "Corrected"}
            )
            assert split.status_code == 200
            new = split.json()["id"]
            with services.db.read() as conn:
                assert (
                    conn.execute("SELECT person_id FROM person_reference_samples WHERE video_id='match'").fetchone()[0]
                    == new
                )
            assert (await client.delete(f"/api/v1/people/{new}/reference-samples")).status_code == 200
            assert (await client.get(f"/api/v1/people/{new}")).json()["face_count"] == 1
            assert (await client.get("/api/v1/people/duplicate")).status_code == 404

    asyncio.run(request())
    with services.db.transaction() as conn:
        conn.execute("DELETE FROM videos WHERE id='reference'")
        assert conn.execute("SELECT count(*) FROM person_reference_samples WHERE person_id='keeper'").fetchone()[0] == 0


def test_person_merge_waits_for_a_face_assignment_transaction(library):
    from concurrent.futures import ThreadPoolExecutor
    from threading import Event

    from imagefind.person_corrections import assign_identity, merge_identities

    _, services, _, _, _ = library
    _people_fixture(services)
    assigned, release, merging = Event(), Event(), Event()

    def insert_face():
        with services.db.transaction() as conn:
            person = assign_identity(conn, [0.0, 1.0, 0.0], "face-v1", 0.8)
            assert person == "duplicate"
            assigned.set()
            assert release.wait(10)
            conn.execute(
                "INSERT INTO faces(id,frame_id,video_id,person_id,bbox_json,confidence,"
                "created_at) VALUES('concurrent','match-frame','match',?,'[]',.9,?)",
                (person, utcnow()),
            )

    def merge():
        merging.set()
        with services.db.transaction() as conn:
            return merge_identities(conn, "keeper", ["duplicate"])

    with ThreadPoolExecutor(max_workers=2) as pool:
        insertion = pool.submit(insert_face)
        assert assigned.wait(10)
        merged = pool.submit(merge)
        assert merging.wait(10)
        try:
            assert not merged.done()
        finally:
            release.set()
        insertion.result(timeout=10)
        assert merged.result(timeout=10) == 3
    with services.db.read() as conn:
        assert conn.execute("SELECT person_id FROM faces WHERE id='concurrent'").fetchone()[0] == "keeper"


def test_full_face_reindex_keeps_a_manually_merged_identity(library, monkeypatch, tmp_path):
    from types import SimpleNamespace

    from imagefind.media import ExtractedFrame
    from imagefind.person_corrections import merge_identities
    from PIL import Image

    app, services, _, _, headers = library
    _people_fixture(services)
    with services.db.transaction() as conn:
        merge_identities(conn, "keeper", ["duplicate"])
    monkeypatch.setattr(
        "imagefind.indexer.recognition_config", lambda db: {"visual": False, "ocr": False, "faces": True}
    )
    monkeypatch.setattr(
        services.models, "runnable_component_versions", lambda: {"visual": None, "ocr": None, "faces": "face-v1"}
    )
    monkeypatch.setattr(
        services.media,
        "acquire_input",
        lambda *args, **kwargs: SimpleNamespace(input=tmp_path / "movie.mp4", close=lambda: None),
    )
    monkeypatch.setattr(
        services.media,
        "probe",
        lambda _: {"duration_ms": 2000, "width": 32, "height": 18, "codec": "h264", "container": "mp4"},
    )

    def frames(*args):
        root = tmp_path / "extracted"
        root.mkdir(exist_ok=True)
        image = root / "frame.jpg"
        Image.new("RGB", (32, 18), "blue").save(image)
        return root, [ExtractedFrame(image, 1000, 0, 2000)]

    monkeypatch.setattr(services.media, "extract_frames", frames)
    services.indexer.faces = SimpleNamespace(
        accelerator=SimpleNamespace(gpu_profile=lambda: {"batch_size": 1}, device_for=lambda _: "CPU"),
        detect_and_embed_batch=lambda batch: [
            [{"vector": [0.0, 1.0, 0.0], "bbox": [1, 2, 3, 4], "confidence": 0.9}] for _ in batch
        ],
        reset=lambda: None,
    )
    services.indexer.covers = None
    for _ in range(2):
        services.indexer.index("test-reindex", "match")
        with services.db.read() as conn:
            faces = conn.execute("SELECT person_id FROM faces WHERE video_id='match'").fetchall()
            assert [r["person_id"] for r in faces] == ["keeper"]
            assert (
                conn.execute("SELECT count(*) FROM person_reference_samples WHERE person_id='keeper'").fetchone()[0]
                == 2
            )
            assert conn.execute("SELECT face_count FROM people WHERE id='keeper'").fetchone()[0] == 2

    # A fresh detector row has different JSON whitespace; split still moves the original sample.
    with services.db.read() as conn:
        face_id = conn.execute("SELECT id FROM faces WHERE video_id='match'").fetchone()[0]

    async def split_after_reindex():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            response = await client.post(
                "/api/v1/people/keeper/split", json={"face_ids": [face_id], "name": "Split after reindex"}
            )
            assert response.status_code == 200
            return response.json()["id"]

    split_id = asyncio.run(split_after_reindex())
    with services.db.read() as conn:
        samples = conn.execute("SELECT person_id FROM person_reference_samples WHERE video_id='match'").fetchall()
        assert [row["person_id"] for row in samples] == [split_id]


def test_favorites_order_tracks_membership_not_playback(library, monkeypatch):
    app, services, _, _, headers = library
    from imagefind import api as api_module

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:

            async def update(identifier, at, **data):
                monkeypatch.setattr(api_module, "utcnow", lambda: at)
                response = await client.patch(f"/api/v1/videos/{identifier}/state", json=data)
                assert response.status_code == 200, response.text
                return response.json()

            first = await update("reference", "2026-01-01T00:00:00+00:00", favorited=True)
            assert first["favorited_at"] == "2026-01-01T00:00:00+00:00"
            await update("match", "2026-02-01T00:00:00+00:00", favorited=True)
            repeat = await update("reference", "2026-03-01T00:00:00+00:00", favorited=True, liked=True, progress_ms=10)
            assert repeat["favorited_at"] == first["favorited_at"]
            rows = (await client.get("/api/v1/videos?favorite=true&sort=favorited")).json()
            assert [v["id"] for v in rows] == ["match", "reference"]
            assert rows[1]["favorited_at"] == first["favorited_at"]
            cleared = await update("reference", "2026-04-01T00:00:00+00:00", favorited=False)
            assert cleared["favorited_at"] is None
            await update("reference", "2026-05-01T00:00:00+00:00", favorited=True)
            await update("other", "2026-05-01T00:00:00+00:00", favorited=True)
            rows = (await client.get("/api/v1/videos?favorite=true&sort=favorited")).json()
            assert [v["id"] for v in rows] == ["other", "reference", "match"]
            response = await client.patch(
                "/api/v1/videos/state/bulk", json={"video_ids": ["reference"], "action": "unfavorite"}
            )
            assert response.status_code == 200
            with services.db.read() as conn:
                assert (
                    conn.execute("SELECT favorited_at FROM video_state WHERE video_id='reference'").fetchone()[0]
                    is None
                )

    asyncio.run(scenario())


def test_favorite_upgrade_uses_approximation_once(library):
    _, services, _, _, _ = library
    with services.db.transaction() as conn:
        conn.execute("DROP INDEX video_state_favorited_time")
        conn.execute("ALTER TABLE video_state DROP COLUMN favorited_at")
        conn.execute("INSERT INTO video_state(video_id,favorited,updated_at) VALUES('reference',1,'2026-01-01')")
        conn.execute("INSERT INTO video_state(video_id,favorited,updated_at) VALUES('other',0,'2026-01-02')")
    services.db.initialize()
    with services.db.transaction() as conn:
        assert (
            conn.execute("SELECT favorited_at FROM video_state WHERE video_id='reference'").fetchone()[0]
            == "2026-01-01"
        )
        assert conn.execute("SELECT favorited_at FROM video_state WHERE video_id='other'").fetchone()[0] is None
        conn.execute("UPDATE video_state SET updated_at='2026-06-01' WHERE video_id='reference'")
    services.db.initialize()
    with services.db.read() as conn:
        assert (
            conn.execute("SELECT favorited_at FROM video_state WHERE video_id='reference'").fetchone()[0]
            == "2026-01-01"
        )
