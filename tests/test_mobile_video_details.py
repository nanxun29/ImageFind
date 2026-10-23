import asyncio
import hashlib
from types import SimpleNamespace

import httpx
import pytest
from imagefind.openlist_native import OpenListNativeService
from imagefind.sources import SourceItem, _fingerprint
from test_uploads_and_storage import _app


@pytest.mark.parametrize("mode,physical_size", [("encrypted", 60), ("direct", 12)])
@pytest.mark.parametrize("legacy", [False, True])
def test_completed_native_upload_skips_before_chunks_and_survives_scan(
    tmp_path, monkeypatch, mode, physical_size, legacy
):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    digest = hashlib.sha256(b"same-content").hexdigest()
    obj = {"size": physical_size, "modified": "2026-10-13T00:00:00Z", "sign": "token-one"}
    native = object.__new__(OpenListNativeService)
    native.client = lambda _: SimpleNamespace(object_info=lambda _: obj or None)
    native.cleanup = lambda *args, **kwargs: None
    native.sources = SimpleNamespace(
        get=lambda _: {"config": {"mode": mode}},
        remote_access=lambda *_: ("http://example.invalid/logical.mp4", "", "", True),
        rclone=SimpleNamespace(stop=lambda _: None),
    )
    services.openlist_native = native
    services.storage.openlist_native = native
    services.scanner.openlist_native = native
    first = services.uploads.create(source_id, "", "first.mp4", 12, content_sha256=digest)
    with services.db.transaction() as conn:
        conn.execute(
            "UPDATE uploads SET content_sha256_verified=1,storage_backend='openlist_native',"
            "external_target_path='encrypted/object',external_size_bytes=? WHERE id=?",
            (physical_size, first["id"]),
        )
    services.scanner.refresh_path("refresh", source_id, "first.mp4", first["id"])
    first = services.uploads.get_public(first["id"])
    assert first["status"] == "completed"
    if legacy:
        with services.db.transaction() as conn:
            old = _fingerprint(digest, "token-one", 12)
            conn.execute(
                "UPDATE videos SET fingerprint=?,content_fingerprint=? WHERE id=?", (old, old, first["video_id"])
            )
    native.sources.remote_access = lambda *_: pytest.fail("preflight must not start rclone")
    obj["sign"] = "token-two"  # Access tokens must not become content identities.
    # Native lookup must never start a logical WebDAV read/crypt process.
    monkeypatch.setattr(services.sources, "connector", lambda _: pytest.fail("unexpected WebDAV lookup"))
    repeated = services.uploads.create(source_id, "new-folder", "renamed.mp4", 12, content_sha256=digest)
    assert repeated["status"] == "completed" and repeated["deduplicated"]
    assert repeated["video_id"] == first["video_id"]
    assert repeated["total_chunks"] == 0
    changed = []
    services.scanner._scan_batch(
        source_id,
        "scan",
        [
            SourceItem(
                key="first.mp4",
                display_name="first.mp4",
                location="http://example.invalid/logical.mp4",
                size_bytes=12,
                modified_at="different-webdav-format",
                etag="webdav-etag",
                fingerprint="webdav-fingerprint",
            )
        ],
        changed,
    )
    assert services.uploads.create(source_id, "", "again.mp4", 12, content_sha256=digest)["deduplicated"]
    with services.db.read() as conn:
        video = conn.execute("SELECT * FROM videos WHERE id=?", (first["video_id"],)).fetchone()
        assert video["fingerprint"] == video["content_fingerprint"]
    obj["modified"] = "2026-10-14T00:00:00Z"
    assert not services.uploads.create(source_id, "", "changed.mp4", 12, content_sha256=digest)["deduplicated"]
    obj.clear()
    assert not services.uploads.create(source_id, "", "gone.mp4", 12, content_sha256=digest)["deduplicated"]
    services.db.close()


def test_native_legacy_fingerprint_only_accepted_while_same_object_is_verified(tmp_path):
    native = object.__new__(OpenListNativeService)
    obj = {"size": 48, "sign": "original", "modified": "yesterday"}
    native.client = lambda _: SimpleNamespace(object_info=lambda _: obj)
    native.sources = SimpleNamespace(
        get=lambda _: {"config": {}},
        remote_access=lambda *_: ("http://example.invalid/video", "", "", True),
    )
    video = dict(
        etag="original",
        modified_at="yesterday",
        physical_path="physical",
        physical_size_bytes=48,
        size_bytes=12,
        content_sha256="a" * 64,
        source_key="logical.mp4",
        content_fingerprint=_fingerprint("a" * 64, "original", 12),
    )
    assert native.verified_content_item("source", video)
    obj["sign"] = "changed"
    assert native.verified_content_item("source", video)
    obj["modified"] = "today"
    assert native.verified_content_item("source", video) is None
    obj.pop("modified")
    assert native.verified_content_item("source", video) is None


def test_partial_metadata_and_append_collection_preserve_other_fields(tmp_path):
    app, media, source_id, headers = _app(tmp_path)
    (media / "video.mp4").write_bytes(b"video")
    services = app.state.services
    services.scanner.refresh_path("refresh", source_id, "video.mp4")
    with services.db.read() as conn:
        video_id = conn.execute("SELECT id FROM videos").fetchone()["id"]

    async def scenario():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=app), base_url="http://test", headers=headers
        ) as client:
            url = f"/api/v1/videos/{video_id}"
            response = await client.patch(
                url + "/metadata",
                json={
                    "title": "original",
                    "series": "first series",
                    "studio": "studio",
                    "description": "keep me",
                    "actors": ["Person"],
                    "tags": ["Tag"],
                },
            )
            assert response.status_code == 200, response.text
            original = (await client.get(url)).json()
            group = (await client.post("/api/v1/collections", json={"name": "second series"})).json()
            parent = (await client.post(f"/api/v1/collections/{group['id']}/groups", json={"name": "subgroup"})).json()
            response = await client.post(
                f"/api/v1/collections/{group['id']}/videos",
                json={
                    "video_ids": [video_id],
                    "parent_id": parent["id"],
                    "append": True,
                },
            )
            assert response.status_code == 200, response.text
            assert (
                await client.post(
                    f"/api/v1/collections/{group['id']}/videos",
                    json={
                        "video_ids": [video_id],
                        "parent_id": None,
                        "append": True,
                    },
                )
            ).status_code == 200
            regrouped = (await client.get(url)).json()
            assert len(regrouped["collections"]) == 2
            assert next(c for c in regrouped["collections"] if c["id"] == group["id"])["parent_id"] is None
            assert (
                await client.post(
                    f"/api/v1/collections/{group['id']}/videos",
                    json={
                        "video_ids": [video_id],
                        "parent_id": parent["id"],
                        "append": True,
                    },
                )
            ).status_code == 200
            assert (await client.patch(url + "/metadata", json={"title": "new title"})).status_code == 200
            current = (await client.get(url)).json()
            assert current["title"] == "new title"
            assert current["studio"] == "studio" and current["description"] == "keep me"
            assert current["actors"] == ["Person"] and current["tag_items"] == original["tag_items"]
            assert len(current["collections"]) == 2
            assert next(c for c in current["collections"] if c["id"] == group["id"])["parent_id"] == parent["id"]
            assert (await client.patch(url + "/metadata", json={"title": None})).status_code == 200
            assert (await client.get(url)).json()["title"] == "video.mp4"
            assert (await client.patch(url + "/metadata", json={"series": "changed series"})).status_code == 200
            changed = (await client.get(url)).json()
            assert changed["tags"] == ["Tag"] and changed["actors"] == ["Person"]
            assert (
                await client.post(
                    f"/api/v1/collections/{group['id']}/videos",
                    json={
                        "video_ids": [video_id],
                        "append": True,
                    },
                )
            ).status_code == 200
            assert (await client.patch(url + "/metadata", json={"tag_ids": []})).status_code == 200
            current = (await client.get(url)).json()
            assert current["tags"] == [] and current["actors"] == ["Person"] and len(current["collections"]) == 2
            assert (await client.patch(url + "/metadata", json={"tag_ids": ["missing"]})).status_code == 400
            assert (await client.patch(url + "/metadata", json={"series": None})).status_code == 200
            current = (await client.get(url)).json()
            assert current["collections"] == [] and current["description"] == "keep me"

    asyncio.run(scenario())
    services.db.close()
