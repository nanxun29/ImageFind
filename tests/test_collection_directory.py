import asyncio
import json

import httpx
import pytest
from imagefind.collection_covers import CollectionCovers
from imagefind.collection_directory import directory
from imagefind.collection_operations import operate
from imagefind.collections import assign_videos, create_collection, create_group, delete_group, move_item
from imagefind.database import SCHEMA_VERSION, utcnow
from test_cover_workflow import add_frame, picture
from test_upload_collections_markers_webdav import _app


def seed(tmp_path, count=120):
    app, _, source, token = _app(tmp_path)
    service = app.state.services
    now = utcnow()
    with service.db.transaction() as conn:
        for i in range(count + 5):
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,fingerprint,"
                "created_at,updated_at,media_type) VALUES(?,?,?,?,?,1,?,?,?,?)",
                (f"v{i}", source, f"{i}.mp4", f"照片{i}", "", f"fp{i}", now, now, "image" if i % 2 else "video"),
            )
        cid = create_collection(conn, "旅行")
        group = create_group(conn, cid, "2026")
        child = create_group(conn, cid, "海边", group)
        empty = create_group(conn, cid, "空目录", group)
        assign_videos(conn, cid, [f"v{i}" for i in range(count)], parent_id=child)
        assign_videos(conn, cid, [f"v{count}"], parent_id=group)
        assign_videos(conn, cid, [f"v{count + 1}"])
    return app, service, cid, group, child, empty, token


def finish(service, result):
    with service.db.read() as conn:
        payload = json.loads(
            conn.execute("SELECT payload_json FROM jobs WHERE id=?", (result["job_id"],)).fetchone()["payload_json"]
        )
    service.covers.generate(result["job_id"], payload)


def test_directory_has_no_legacy_five_hundred_item_truncation(tmp_path):
    _, service, cid, _, child, _, _ = seed(tmp_path, count=620)
    found = []
    cursor = None
    with service.db.read() as conn:
        while True:
            page = directory(conn, cid, child, sort="name", limit=100, cursor=cursor)
            found.extend(page["items"])
            cursor = page["next_cursor"]
            if cursor is None:
                break
    assert len(found) == len({item["video_id"] for item in found}) == 620


def test_directory_hierarchy_full_pagination_natural_sort_and_stale_cursor(tmp_path):
    _, service, cid, group, child, empty, _ = seed(tmp_path)
    with service.db.read() as conn:
        root = directory(conn, cid)
        assert [i["id"] for i in root["items"] if i["kind"] == "group"] == [group]
        assert root["items"][0]["video_count"] == 121
        assert [b["name"] for b in directory(conn, cid, child)["breadcrumbs"]] == ["2026", "海边"]
        assert directory(conn, cid, empty)["items"] == []
        page = directory(conn, cid, child, sort="name", limit=17)
        assert [i["name"] for i in page["items"][:4]] == ["照片0", "照片1", "照片2", "照片3"]
        found = page["items"][:]
        cursor = page["next_cursor"]
        while cursor:
            page = directory(conn, cid, child, sort="name", cursor=cursor, limit=17)
            found.extend(page["items"])
            cursor = page["next_cursor"]
        assert len(found) == len({i["id"] for i in found}) == 120
        assert directory(conn, cid, child, media_type="image")["total"] == 60
        cursor = directory(conn, cid, child, limit=1)["next_cursor"]
        with pytest.raises(RuntimeError):
            directory(conn, cid, group, cursor=cursor)
    with service.db.transaction() as conn:
        assign_videos(conn, cid, ["v122"], parent_id=child)
    with service.db.read() as conn:
        with pytest.raises(RuntimeError):
            directory(conn, cid, child, cursor=cursor)
        with pytest.raises(ValueError):
            directory(conn, cid, child, cursor="bad cursor")
    with service.db.transaction() as conn:
        with pytest.raises(ValueError):
            move_item(conn, cid, group, child, 0)
        delete_group(conn, cid, group)
        assert (
            conn.execute("SELECT parent_id FROM collection_items WHERE id=?", (child,)).fetchone()["parent_id"] is None
        )


def test_collection_cover_scoping_versioning_copy_and_source_independence(tmp_path):
    _, service, cid, group, child, _, _ = seed(tmp_path)
    add_frame(service, "v0", tmp_path, "inside", 100)
    add_frame(service, "v124", tmp_path, "outside", 100)
    covers = CollectionCovers(service.covers)
    assert [c["frame_id"] for c in covers.candidates(cid, group)["items"]] == ["inside"]
    with pytest.raises(ValueError):
        covers.submit(cid, group, frame_id="outside")
    original = covers.submit(cid, group, frame_id="inside")
    finish(service, original)
    path = covers.read(cid, group)
    with pytest.raises(ValueError):
        covers.submit(cid, group, data=b"broken")
    assert covers.read(cid, group) == path
    obsolete = covers.submit(cid, group, data=picture("blue"))
    latest = covers.submit(cid, group, data=picture("green"))
    finish(service, obsolete)
    finish(service, latest)
    assert covers.read(cid, group).stem == latest["version"]
    with service.db.transaction() as conn:
        target = create_collection(conn, "副本")
        operate(conn, action="copy", source_collection_id=cid, target_collection_id=target, item_ids=[group])
        copied = conn.execute(
            "SELECT id FROM collection_items WHERE collection_id=? AND name='2026'", (target,)
        ).fetchone()["id"]
        conn.execute("DELETE FROM videos WHERE id='v0'")
    assert covers.read(cid, group).is_file()
    assert covers.read(target, copied).read_bytes() == covers.read(cid, group).read_bytes()
    covers.restore(cid, group)
    assert covers.read(cid, group) is None
    assert covers.read(target, copied).is_file()
    abandoned = covers.submit(cid, child, data=picture())
    service.jobs.request_cancel(abandoned["job_id"])
    assert not (covers.root / f"{abandoned['version']}.upload").exists()


def test_cover_transaction_failure_keeps_previous_snapshot_and_cleans_pending(tmp_path, monkeypatch):
    _, service, cid, group, _, _, _ = seed(tmp_path)
    covers = CollectionCovers(service.covers)
    first = covers.submit(cid, group, data=picture())
    finish(service, first)
    previous = covers.read(cid, group)
    replacement = covers.submit(cid, group, data=picture("blue"))

    def fail_update(*args):
        raise RuntimeError("simulated metadata transaction failure")

    monkeypatch.setattr(CollectionCovers, "touch", fail_update)
    with pytest.raises(RuntimeError):
        finish(service, replacement)
    assert covers.read(cid, group) == previous
    assert previous.is_file()
    assert not (covers.root / f"{replacement['version']}.webp").exists()
    with service.db.read() as conn:
        assert (
            conn.execute("SELECT pending_version FROM collection_covers WHERE target_id=?", (group,)).fetchone()[
                "pending_version"
            ]
            is None
        )


def test_directory_and_cover_routes_auth_media_and_legacy_compatibility(tmp_path):
    app, service, cid, group, child, _, token = seed(tmp_path)

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            url = f"/api/v1/collections/{cid}"
            assert (await client.get(url + "/directory")).status_code == 401
            client.headers["Authorization"] = f"Bearer {token}"
            response = await client.get(url + "/directory", params={"parent_id": child, "limit": 2, "sort": "name"})
            assert response.status_code == 200, response.text
            assert [i["video"]["id"] for i in response.json()["items"]] == ["v0", "v1"]
            assert (await client.get(url + "/directory", params={"parent_id": "missing"})).status_code == 404
            assert (await client.get(url + "/directory", params={"sort": "unknown"})).status_code == 422
            assert all(v["media_type"] == "video" for v in (await client.get(url)).json()["videos"])
            response = await client.post(
                url + "/cover", params={"group_id": group}, files={"file": ("cover.png", picture(), "image/png")}
            )
            assert response.status_code == 202, response.text
            finish(service, response.json())
            image = await client.get(url + "/cover", params={"group_id": group})
            assert image.status_code == 200 and image.headers["content-type"] == "image/webp"
            root = (await client.get(url + "/directory")).json()
            assert "/cover?" in root["items"][0]["thumbnail_url"]
            assert (await client.delete(url + "/cover", params={"group_id": group})).status_code == 204
            assert (await client.get(url + "/cover", params={"group_id": group})).status_code == 404

    asyncio.run(scenario())


def test_collection_cover_migration_and_full_backup(tmp_path):
    from test_backups import PASSWORD, make_services, seed_full

    source = make_services(tmp_path / "old")
    seed_full(source, tmp_path / "media")
    with source.db.transaction() as conn:
        cid = create_collection(conn, "Backup")
        group = create_group(conn, cid, "Nested")
        assign_videos(conn, cid, ["video-1"], parent_id=group)
    covers = CollectionCovers(source.covers)
    result = covers.submit(cid, group, data=picture())
    finish(source, result)
    source.db.initialize()
    assert source.db.setting("schema_version") == SCHEMA_VERSION
    backup = source.backups.export("full", PASSWORD)
    target = make_services(tmp_path / "new")
    try:
        target.backups.restore(backup.path, PASSWORD, True)
        restored = CollectionCovers(target.covers).read(cid, group)
        assert restored.is_file()
        with target.db.read() as conn:
            assert (
                conn.execute("SELECT parent_id FROM collection_items WHERE video_id=?", ("video-1",)).fetchone()[
                    "parent_id"
                ]
                == group
            )
    finally:
        backup.path.unlink(missing_ok=True)
