import asyncio

import httpx
from imagefind.api import CollectionOperationBody, collection_operation
from imagefind.collections import assign_videos, create_collection, create_group
from imagefind.database import SCHEMA_VERSION, utcnow
from test_upload_collections_markers_webdav import _app


def seeded(tmp_path):
    app, _, source, token = _app(tmp_path)
    services = app.state.services
    with services.db.transaction() as conn:
        now = utcnow()
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,fingerprint,"
            "duration_ms,status,created_at,updated_at) VALUES('v',?,'v.mp4','v.mp4','',1,'fp',1000,'ready',?,?)",
            (source, now, now),
        )
        a = create_collection(conn, "A")
        b = create_collection(conn, "B")
        group = create_group(conn, a, "旅程")
        assign_videos(conn, a, ["v"], parent_id=group)
    return app, services, a, b, group, token


def test_collection_operation_api_retries_are_idempotent(tmp_path):
    app, services, a, b, group, token = seeded(tmp_path)
    body = {
        "action": "copy",
        "source_collection_id": a,
        "target_collection_id": b,
        "item_ids": [group],
        "request_id": "synthetic-request-1",
    }

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers={"Authorization": f"Bearer {token}"}
        ) as client:
            first = await client.post("/api/v1/collections/operations", json=body)
            assert first.status_code == 200, first.text
            again = await client.post("/api/v1/collections/operations", json=body)
            assert again.json() == first.json()
            conflict = await client.post("/api/v1/collections/operations", json={**body, "action": "move"})
            assert conflict.status_code == 409

    asyncio.run(scenario())
    with services.db.read() as conn:
        assert (
            conn.execute(
                "SELECT count(*) AS n FROM collection_items WHERE collection_id=? AND kind='group'", (b,)
            ).fetchone()["n"]
            == 1
        )
        assert conn.execute("SELECT count(*) AS n FROM collection_videos WHERE video_id='v'").fetchone()["n"] == 2


def test_schema_33_upgrade_preserves_membership_and_accepts_copy(tmp_path):
    _, services, a, b, group, _ = seeded(tmp_path)
    with services.db.transaction() as conn:
        conn.execute("ALTER TABLE collection_videos ADD CONSTRAINT collection_videos_video_id_key UNIQUE(video_id)")
        conn.execute("ALTER TABLE collection_items ADD CONSTRAINT collection_items_video_id_key UNIQUE(video_id)")
        conn.execute("DROP TABLE collection_operation_receipts")
    services.db.set_setting("schema_version", 33)
    services.db.initialize()
    assert services.db.setting("schema_version") == SCHEMA_VERSION == 34
    result = collection_operation(
        CollectionOperationBody(action="copy", source_collection_id=a, target_collection_id=b, item_ids=[group]),
        services,
        {},
    )
    assert result["completed"]
    with services.db.read() as conn:
        assert conn.execute("SELECT count(*) AS n FROM collection_videos WHERE video_id='v'").fetchone()["n"] == 2


def test_multi_collection_references_survive_full_backup(tmp_path):
    from test_backups import PASSWORD, make_services, seed_full

    source = make_services(tmp_path / "old")
    seed_full(source, tmp_path / "media")
    with source.db.transaction() as conn:
        a = create_collection(conn, "First")
        b = create_collection(conn, "Second")
        assign_videos(conn, a, ["video-1"], append=True)
        assign_videos(conn, b, ["video-1"], append=True)
    artifact = source.backups.export("full", PASSWORD)
    target = make_services(tmp_path / "new")
    try:
        target.backups.restore(artifact.path, PASSWORD, True)
        with target.db.read() as conn:
            assert (
                conn.execute("SELECT count(*) AS n FROM collection_videos WHERE video_id='video-1'").fetchone()["n"]
                == 2
            )
            assert (
                conn.execute("SELECT count(*) AS n FROM collection_items WHERE video_id='video-1'").fetchone()["n"] == 2
            )
            assert conn.execute("SELECT count(*) AS n FROM videos WHERE id='video-1'").fetchone()["n"] == 1
    finally:
        artifact.cleanup()
