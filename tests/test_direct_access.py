import asyncio
import json
from contextlib import nullcontext
from types import SimpleNamespace

import httpx
import pytest
from fastapi import FastAPI
from imagefind.api import router
from imagefind.direct_access import DirectAccessService, DirectAccessUnavailable
from imagefind.remote import AlistClient, RcloneManager


class _Connection:
    def __init__(self, row):
        self.row = row

    def execute(self, _query, _parameters):
        return SimpleNamespace(fetchone=lambda: self.row)


def test_rclone_content_key_matches_reference_vector():
    key = RcloneManager.crypt_data_key("password", "salt")
    assert key.hex() == "745731af4484f323968969eda289aeee005b5903ac561e64a5aca121797bf773"


def test_encrypted_native_direct_access_uses_physical_object_and_hides_password():
    video = {
        "id": "video",
        "source_id": "source",
        "source_key": "logical/movie.mp4",
        "display_name": "movie.mp4",
        "size_bytes": 65537,
        "content_sha256": "a" * 64,
        "available": 1,
        "storage_backend": "openlist_native",
        "physical_path": "vault/opaque.bin",
        "physical_size_bytes": 65601,
    }
    source = {
        "id": "source",
        "kind": "webdav",
        "config": {"driver": "alist", "mode": "encrypted"},
        "secrets": {
            "password": "openlist-password",
            "crypt_password": "password",
            "crypt_salt": "salt",
        },
    }
    client = SimpleNamespace(
        raw_access=lambda path: {
            "url": "https://provider.example/signed",
            "headers": {},
            "size": 65601,
        }
    )
    sources = SimpleNamespace(
        get=lambda _source_id: source,
        rclone=SimpleNamespace(crypt_data_key=RcloneManager.crypt_data_key),
    )
    native = SimpleNamespace(client=lambda _source_id, _source: client)
    service = DirectAccessService(
        SimpleNamespace(read=lambda: nullcontext(_Connection(video))),
        sources,
        native,
    )

    result = service.resolve("video", "playback")

    assert result["encoding"] == "rclone-crypt-v1"
    assert result["url"] == "https://provider.example/signed"
    assert result["plaintext_size"] == 65537
    assert result["crypt"]["plaintext_chunk_bytes"] == 65536
    serialized = json.dumps(result)
    assert "openlist-password" not in serialized
    assert "password" not in serialized


@pytest.mark.parametrize("reported_size", [None, 52, 53])
def test_legacy_encrypted_direct_access_encodes_path_under_effective_root(monkeypatch, reported_size):
    video = {
        "id": "video",
        "source_id": "source",
        "source_key": "logical/movie.mp4",
        "display_name": "movie.mp4",
        "size_bytes": 4,
        "available": 1,
        "storage_backend": "legacy_webdav",
        "physical_size_bytes": 4,
    }
    source = {
        "id": "source",
        "kind": "webdav",
        "config": {
            "driver": "alist",
            "mode": "encrypted",
            "root_path": "legacy-root",
            "openlist_target_path": "encrypted-root",
        },
        "secrets": {"crypt_password": "password", "crypt_salt": "salt"},
    }
    seen: dict[str, str] = {}

    class Client:
        def raw_access(self, path):
            seen["path"] = path
            return {"url": "https://provider.example/signed", "headers": {}, "size": reported_size}

        def close(self):
            seen["closed"] = "yes"

    def client(_source, *, root_path):
        seen["root"] = root_path
        return Client()

    monkeypatch.setattr(DirectAccessService, "_client", staticmethod(client))
    service = DirectAccessService(
        SimpleNamespace(read=lambda: nullcontext(_Connection(video))),
        SimpleNamespace(
            get=lambda _source_id: source,
            rclone=SimpleNamespace(
                encode_crypt_path=lambda _source, _path: "encoded/object",
                crypt_data_key=RcloneManager.crypt_data_key,
            ),
        ),
        SimpleNamespace(),
    )

    if reported_size == 53:
        with pytest.raises(DirectAccessUnavailable, match="密文大小"):
            service.resolve("video", "download")
        return
    result = service.resolve("video", "download")
    assert result["ciphertext_size"] == 52
    assert result["encoding"] == "rclone-crypt-v1"
    assert seen == {"root": "encrypted-root", "path": "encoded/object", "closed": "yes"}


def test_plain_openlist_direct_access_uses_logical_path(monkeypatch):
    video = {
        "id": "video",
        "source_id": "source",
        "source_key": "folder/movie.mp4",
        "display_name": "movie.mp4",
        "size_bytes": 4,
        "available": 1,
    }
    source = {
        "kind": "webdav",
        "config": {"driver": "alist", "mode": "direct", "root_path": "library"},
    }
    seen: dict[str, str] = {}

    class Client:
        def raw_access(self, path):
            seen["path"] = path
            return {"url": "https://provider.example/signed", "headers": {}, "size": 4}

        def close(self):
            pass

    def client(_source, *, root_path):
        seen["root"] = root_path
        return Client()

    monkeypatch.setattr(DirectAccessService, "_client", staticmethod(client))
    service = DirectAccessService(
        SimpleNamespace(read=lambda: nullcontext(_Connection(video))),
        SimpleNamespace(get=lambda _source_id: source),
        SimpleNamespace(),
    )

    result = service.resolve("video", "playback")

    assert result["encoding"] == "identity"
    assert result["ciphertext_size"] == 4
    assert seen == {"root": "library", "path": "folder/movie.mp4"}


@pytest.mark.parametrize(
    ("kind", "config"),
    [
        ("local", {}),
        ("webdav", {"driver": "webdav", "mode": "direct"}),
    ],
)
def test_direct_access_rejects_non_openlist_sources(kind, config):
    video = {
        "id": "video",
        "source_id": "source",
        "source_key": "movie.mp4",
        "display_name": "movie.mp4",
        "size_bytes": 4,
        "available": 1,
    }
    service = DirectAccessService(
        SimpleNamespace(read=lambda: nullcontext(_Connection(video))),
        SimpleNamespace(get=lambda _source_id: {"kind": kind, "config": config}),
        SimpleNamespace(),
    )

    with pytest.raises(DirectAccessUnavailable):
        service.resolve("video", "playback")


def test_alist_raw_access_strips_long_lived_credentials():
    requests: list[httpx.Request] = []

    def handler(request: httpx.Request) -> httpx.Response:
        requests.append(request)
        if request.url.path.endswith("/api/auth/login"):
            return httpx.Response(200, json={"code": 200, "data": {"token": "openlist-token"}})
        return httpx.Response(
            200,
            json={
                "code": 200,
                "data": {
                    "raw_url": "https://provider.example/signed",
                    "size": 123,
                    "header": {
                        "Authorization": "Bearer openlist-token",
                        "Cookie": "imagefind_session=must-not-leak",
                        "Referer": "https://provider.example/",
                        "X-Provider-Token": "temporary-provider-token",
                    },
                },
            },
        )

    client = AlistClient("http://openlist", "admin", "password", root_path="library")
    client.client.close()
    client.client = httpx.Client(transport=httpx.MockTransport(handler))
    try:
        access = client.raw_access("folder/movie.mp4")
    finally:
        client.close()

    assert access == {
        "url": "https://provider.example/signed",
        "headers": {
            "Referer": "https://provider.example/",
            "X-Provider-Token": "temporary-provider-token",
        },
        "size": 123,
    }
    assert json.loads(requests[-1].content)["path"] == "/library/folder/movie.mp4"


def test_direct_access_api_is_authenticated_and_not_cacheable():
    token = "direct-test-token"
    direct_access = SimpleNamespace(
        resolve=lambda video_id, purpose: {
            "transport": "direct",
            "purpose": purpose,
            "encoding": "identity",
            "url": "https://provider.example/signed",
            "headers": {},
            "file_name": "movie.mp4",
            "content_type": "video/mp4",
            "plaintext_size": 4,
            "ciphertext_size": 4,
            "sha256": None,
            "refreshable": True,
            "crypt": None,
        }
    )
    auth = SimpleNamespace(
        authenticate_api_token=lambda value, _scope: {"id": "test", "scopes": ["admin"]} if value == token else None,
        session=lambda _value: None,
    )
    app = FastAPI()
    app.state.services = SimpleNamespace(auth=auth, direct_access=direct_access)
    app.include_router(router)

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            unauthorized = await client.get(
                "/api/v1/videos/video/direct-access?purpose=playback",
            )
            assert unauthorized.status_code == 401
            get_response = await client.get(
                "/api/v1/videos/video/direct-access?purpose=download",
                headers={"Authorization": f"Bearer {token}"},
            )
            post_response = await client.post(
                "/api/v1/videos/video/direct-access",
                headers={"Authorization": f"Bearer {token}"},
                json={"purpose": "download"},
            )
            assert get_response.status_code == post_response.status_code == 200
            assert get_response.headers["cache-control"] == "no-store"
            assert post_response.headers["cache-control"] == "no-store"
            assert get_response.json() == post_response.json()
            assert get_response.json()["purpose"] == "download"

    asyncio.run(scenario())


def test_video_detail_matches_list_record_and_requires_authentication():
    token = "video-detail-token"
    row = {
        "id": "video",
        "source_id": "source",
        "display_name": "movie.mp4",
        "source_key": "movie.mp4",
        "size_bytes": 4,
        "modified_at": None,
        "duration_ms": 120_000,
        "width": 1920,
        "height": 1080,
        "codec": "h264",
        "container": "mp4",
        "status": "ready",
        "available": 1,
        "error": None,
        "created_at": "2026-01-01T00:00:00Z",
        "updated_at": "2026-01-01T00:00:00Z",
        "fingerprint": "fingerprint",
        "basic_fingerprint": "fingerprint",
        "visual_model_version": None,
        "ocr_model_version": None,
        "faces_model_version": None,
        "source_name": "OpenList",
        "source_kind": "webdav",
        "config_json": json.dumps({"driver": "alist", "mode": "direct"}),
        "title": None,
        "catalog_code": None,
        "studio": None,
        "series": None,
        "collection_id": None,
        "collection_name": None,
        "collection_position": None,
        "release_date": None,
        "description": None,
        "frame_id": None,
        "cover_version": 0,
        "actor_names": None,
        "tag_names": None,
        "liked": 0,
        "favorited": 0,
        "progress_ms": 0,
        "completed": 0,
        "last_played_at": None,
    }

    class Result:
        def __init__(self, rows):
            self.rows = rows

        def fetchall(self):
            return self.rows

        def fetchone(self):
            return self.rows[0] if self.rows else None

    class Connection:
        def execute(self, query, args=()):
            if query.startswith("WITH page AS MATERIALIZED"):
                row["page_sort_0"] = row["updated_at"]
            if query.startswith(
                (
                    "SELECT vt.video_id",
                    "SELECT * FROM video_metadata",
                    "SELECT c.id,c.name,ci.parent_id FROM collection_videos",
                )
            ):
                return Result([])
            requested_id = args[0] if args and isinstance(args[0], str) else None
            return Result([row] if requested_id in {None, "video"} else [])

    auth = SimpleNamespace(
        authenticate_api_token=lambda value, _scope: {"id": "test", "scopes": ["admin"]} if value == token else None,
        session=lambda _value: None,
    )
    services = SimpleNamespace(
        auth=auth,
        db=SimpleNamespace(read=lambda: nullcontext(Connection())),
        models=SimpleNamespace(component_versions=lambda: {"visual": None, "ocr": None, "faces": None}),
    )
    app = FastAPI()
    app.state.services = services
    app.include_router(router)

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        headers = {"Authorization": f"Bearer {token}"}
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            listed = await client.get("/api/v1/videos", headers=headers)
            detail = await client.get("/api/v1/videos/video", headers=headers)
            missing = await client.get("/api/v1/videos/not-found", headers=headers)
            unauthorized = await client.get("/api/v1/videos/video")

        assert detail.status_code == 200
        listed_record = listed.json()[0]
        assert {key: detail.json()[key] for key in listed_record} == listed_record
        assert detail.json()["metadata"] == {}
        assert detail.json()["collections"] == []
        assert detail.json()["metadata_patch_mode"] == "partial"
        assert detail.json()["duration_ms"] == 120_000
        assert missing.status_code == 404
        assert unauthorized.status_code == 401

    asyncio.run(scenario())
