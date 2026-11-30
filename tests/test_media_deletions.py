import asyncio
from concurrent.futures import ThreadPoolExecutor
from threading import Event

import httpx
import pytest
from imagefind.collections import assign_videos, create_group, move_item
from test_collection_operations_api import seeded


def options(targets, **values):
    return {"targets": targets, "delete_videos": False, "delete_source": False, **values}


def submit(service, value):
    plan = service.preview(value)
    result = service.start({**value, "revision": plan["revision"]}, {}, None)
    return result["job_id"]


def test_collection_default_and_shared_protection(tmp_path):
    _, app, a, b, _, _ = seeded(tmp_path)
    service = app.media_deletions
    value = options([{"kind": "collection", "id": a}], delete_videos=True)
    with app.db.transaction() as conn:
        assign_videos(conn, b, ["v"], append=True)
    assert service.preview(value)["protected_count"] == 1
    job = submit(service, value)
    service.run(job, value)
    with app.db.read() as conn:
        assert conn.execute("SELECT available FROM videos WHERE id='v'").fetchone()["available"]
        assert conn.execute("SELECT id FROM collections WHERE id=?", (a,)).fetchone() is None
        assert conn.execute("SELECT video_id FROM collection_items WHERE collection_id=?", (b,)).fetchone()


def test_group_removal_does_not_touch_video_moved_to_sibling(tmp_path):
    _, app, a, _, group, _ = seeded(tmp_path)
    with app.db.transaction() as conn:
        sibling = create_group(conn, a, "同合集的其他分组")
        item = conn.execute("SELECT id FROM collection_items WHERE collection_id=? AND video_id='v'", (a,)).fetchone()
        move_item(conn, a, item["id"], sibling, 0)
    value = options([{"kind": "group", "id": group, "collection_id": a}], delete_videos=True)
    assert app.media_deletions.preview(value)["video_count"] == 0
    job = submit(app.media_deletions, value)
    app.media_deletions.run(job, value)
    with app.db.read() as conn:
        assert conn.execute("SELECT available FROM videos WHERE id='v'").fetchone()["available"]


def test_default_group_promotes_children_and_preserves_video(tmp_path):
    _, app, a, _, group, _ = seeded(tmp_path)
    value = options([{"kind": "group", "id": group, "collection_id": a}])
    service = app.media_deletions
    job = submit(service, value)
    service.run(job, value)
    service.run(job, value)  # Successful journal entries are never repeated.
    with app.db.read() as conn:
        assert conn.execute("SELECT available FROM videos WHERE id='v'").fetchone()["available"]
        assert conn.execute("SELECT parent_id FROM collection_items WHERE video_id='v'").fetchone()["parent_id"] is None


def test_reference_created_after_confirmation_is_protected(tmp_path):
    _, app, a, b, _, _ = seeded(tmp_path)
    value = options([{"kind": "collection", "id": a}], delete_videos=True)
    job = submit(app.media_deletions, value)
    with app.db.transaction() as conn:
        assign_videos(conn, b, ["v"], append=True)
    app.media_deletions.run(job, value)
    assert any(item["status"] == "protected" for item in app.media_deletions.status(job)["items"])


def test_changed_preview_rejected_and_source_failure_keeps_structure(tmp_path, monkeypatch):
    _, app, a, _, _, _ = seeded(tmp_path)
    value = options([{"kind": "collection", "id": a}], delete_videos=True, delete_source=True)
    plan = app.media_deletions.preview(value)
    with app.db.transaction() as conn:
        conn.execute("UPDATE videos SET fingerprint='new' WHERE id='v'")
    with pytest.raises(ValueError, match="变化"):
        app.media_deletions.start({**value, "revision": plan["revision"]}, {}, None)
    job = submit(app.media_deletions, value)
    calls = []

    def fail(*args, **kwargs):
        calls.append(args[0])
        raise PermissionError("只读来源")

    monkeypatch.setattr(app.deletions, "delete", fail)
    with pytest.raises(RuntimeError, match="失败"):
        app.media_deletions.run(job, value)
    assert app.media_deletions.status(job)["failed"] == 1
    with app.db.read() as conn:
        assert conn.execute("SELECT id FROM collections WHERE id=?", (a,)).fetchone()
    monkeypatch.setattr(app.deletions, "delete", lambda *a, **k: calls.append(a[0]))
    app.media_deletions.run(job, value)
    app.media_deletions.run(job, value)
    assert calls == ["v", "v"]


def test_api_preview_auth_idempotency_and_results(tmp_path):
    api, app, a, _, _, token = seeded(tmp_path)
    value = options([{"kind": "collection", "id": a}])

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=api), base_url="http://test") as client:
            assert (await client.post("/api/v1/media-deletions/preview", json=value)).status_code == 401
            client.headers["Authorization"] = f"Bearer {token}"
            preview = await client.post("/api/v1/media-deletions/preview", json=value)
            assert preview.status_code == 200, preview.text
            body = {**value, "revision": preview.json()["revision"]}
            client.headers["Idempotency-Key"] = "delete-fixture-001"
            first = await client.post("/api/v1/media-deletions", json=body)
            assert first.status_code == 202, first.text
            second = await client.post("/api/v1/media-deletions", json=body)
            assert second.json() == first.json()
            result = await client.get("/api/v1/media-deletions/" + first.json()["job_id"])
            assert result.status_code == 200
            assert len(result.json()["items"]) == 1
            invalid = await client.post("/api/v1/media-deletions/preview", json=options([{"kind": "group", "id": "g"}]))
            assert invalid.status_code == 422

    asyncio.run(scenario())


def test_partial_failure_continues_other_videos_and_retry_skips_success(tmp_path, monkeypatch):
    _, app, _, _, _, _ = seeded(tmp_path)
    with app.db.transaction() as conn:
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,fingerprint,"
            "duration_ms,status,created_at,updated_at) "
            "SELECT 'extra',source_id,'extra.mp4','extra.mp4',location,size_bytes,'extra-fp',"
            "duration_ms,status,created_at,updated_at FROM videos WHERE id='v'"
        )
    value = options([{"kind": "video", "id": "v"}, {"kind": "video", "id": "extra"}])
    job = submit(app.media_deletions, value)
    original = app.deletions.delete
    calls = []

    def delete(identity, **kwargs):
        calls.append(identity)
        if identity == "extra":
            raise OSError("temporary source failure")
        return original(identity, **kwargs)

    monkeypatch.setattr(app.deletions, "delete", delete)
    with pytest.raises(RuntimeError, match="失败"):
        app.media_deletions.run(job, value)
    result = app.media_deletions.status(job)
    assert result["completed"] == 1 and result["failed"] == 1
    monkeypatch.setattr(
        app.deletions, "delete", lambda identity, **kw: (calls.append(identity), original(identity, **kw))[1]
    )
    app.media_deletions.run(job, value)
    assert calls == ["extra", "v", "extra"]
    with app.db.read() as conn:
        assert conn.execute("SELECT id FROM videos WHERE id IN ('v','extra')").fetchall() == []


def test_read_only_source_is_not_silently_removed(tmp_path):
    _, app, a, _, _, _ = seeded(tmp_path)
    with app.db.read() as conn:
        source = conn.execute("SELECT source_id FROM videos WHERE id='v'").fetchone()["source_id"]
    app.storage.set_writable(source, False)
    value = options([{"kind": "collection", "id": a}], delete_videos=True, delete_source=True)
    job = submit(app.media_deletions, value)
    with pytest.raises(RuntimeError, match="失败"):
        app.media_deletions.run(job, value)
    with app.db.read() as conn:
        assert conn.execute("SELECT available FROM videos WHERE id='v'").fetchone()["available"]
        assert conn.execute("SELECT id FROM collections WHERE id=?", (a,)).fetchone()


def test_membership_creation_cannot_race_shared_reference_check(tmp_path, monkeypatch):
    _, app, a, b, _, _ = seeded(tmp_path)
    value = options([{"kind": "collection", "id": a}], delete_videos=True)
    job = submit(app.media_deletions, value)
    entered, release, adding = Event(), Event(), Event()
    original = app.deletions.delete

    def delete(*args, **kwargs):
        entered.set()
        assert release.wait(10)
        return original(*args, **kwargs)

    def assign():
        adding.set()
        with app.db.transaction() as conn:
            assign_videos(conn, b, ["v"], append=True)

    monkeypatch.setattr(app.deletions, "delete", delete)
    with ThreadPoolExecutor(max_workers=2) as pool:
        deleting = pool.submit(app.media_deletions.run, job, value)
        try:
            assert entered.wait(10)
            writing = pool.submit(assign)
            assert adding.wait(10)
            with app.db.transaction() as conn:
                assert not conn.execute(
                    "SELECT pg_try_advisory_xact_lock(hashtext(?)) AS acquired", ("collection-operations",)
                ).fetchone()["acquired"]
        finally:
            release.set()
        deleting.result(timeout=10)
        with pytest.raises(KeyError):
            writing.result(timeout=10)
