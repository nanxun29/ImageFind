from __future__ import annotations

import asyncio
import hashlib
from io import BytesIO

import httpx
import pytest
from fastapi import FastAPI, HTTPException, Request, Response
from imagefind.api import require_auth, require_media_auth, router
from imagefind.automation import DERIVED_IMAGE_ROUTES, MEDIA_DOWNLOAD_SCOPE, ROUTES_BY_SCOPE
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app
from PIL import Image


def test_scoped_original_download(monkeypatch, tmp_path):
    from contextlib import nullcontext
    from types import SimpleNamespace

    from imagefind import api

    app = FastAPI()
    app.include_router(router)
    row = {
        "available": True, "kind": "webdav", "config_json": '{"driver":"alist","mode":"direct"}',
        "display_name": "sample.mp4", "source_id": "source", "source_key": "sample.mp4",
    }
    tokens = {
        "bot": {"id": "bot", "scopes": [MEDIA_DOWNLOAD_SCOPE]},
        "search": {"id": "search", "scopes": ["search:run"]},
    }
    app.state.services = SimpleNamespace(
        auth=SimpleNamespace(
            authenticate_api_token=lambda token, scope: tokens.get(token),
            verify_api_token=lambda token, scope: False,
            session=lambda token: None,
        ),
        db=SimpleNamespace(read=lambda: nullcontext(
            SimpleNamespace(execute=lambda *_: SimpleNamespace(fetchone=lambda: row)),
        )),
        storage=SimpleNamespace(direct_url=lambda *_: pytest.fail("Bot must not request a direct URL")),
    )

    async def remote(request, app, video_id, *, download_name):
        assert video_id == "video" and download_name == "sample.mp4"
        if request.headers.get("Range") == "bytes=broken":
            raise httpx.ConnectError("https://cloud.invalid/?signature=secret")
        return Response(b"content", media_type="video/mp4")

    monkeypatch.setattr(api, "_remote_response", remote)

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            path = "/api/v1/videos/video/download"
            headers = {"Authorization": "Bearer bot"}
            result = await client.get(path, headers=headers)
            assert result.status_code == 200 and result.content == b"content"
            assert result.headers["cache-control"] == "private, no-store"
            assert "location" not in result.headers
            failure = await client.get(path, headers={**headers, "Range": "bytes=broken"})
            assert failure.status_code == 502 and "signature" not in failure.text
            assert (await client.get(path, headers={"Authorization": "Bearer search"})).status_code == 403
            for route in ("stream", "direct-access"):
                assert (await client.get(f"/api/v1/videos/video/{route}", headers=headers)).status_code in {401, 403}
            local = tmp_path / "sample.mp4"
            local.write_bytes(b"original")
            row.update(kind="local", location=str(local))
            head = await client.head(path, headers=headers)
            assert head.status_code == 200 and not head.content
            assert head.headers["content-length"] == "8"
            part = await client.get(path, headers={**headers, "Range": "bytes=0-2"})
            assert part.status_code == 206 and part.content == b"ori"
            tokens.pop("bot")
            assert (await client.get(path, headers=headers)).status_code == 401

    asyncio.run(scenario())


def test_scoped_automation_and_persistent_search(tmp_path):
    app = create_app(Settings(
        data_dir=tmp_path / "data", embedding_backend="hash",
        upload_chunk_mb=1, upload_staging_gb=1, upload_reserve_gb=0,
    ))
    service = app.state.services
    service.jobs.governor = None
    media = tmp_path / "media"
    media.mkdir()
    source_id = service.sources.add_local("媒体库", str(media))
    service.storage.set_writable(source_id, True)
    scopes = [
        "search:run", "catalog:read", "catalog:write", "collections:write",
        "tags:write", "uploads:read", "uploads:write", "jobs:read",
        "jobs:write", "trash:read", "trash:write",
    ]
    token_id, token = service.auth.create_api_token("automation", scopes)
    _, other = service.auth.create_api_token("other", ["search:run"])
    _, catalog_only = service.auth.create_api_token("catalog only", ["catalog:read"])
    download_id, download_token = service.auth.create_api_token("bot download", [MEDIA_DOWNLOAD_SCOPE])
    headers = {"Authorization": f"Bearer {token}"}

    schema = app.openapi()
    registered = {(method, route.path): route for route in router.routes for method in route.methods}
    for scope, entries in ROUTES_BY_SCOPE.items():
        _, granted = service.auth.create_api_token(scope, [scope])
        for entry in entries:
            method, path = entry.split(" ", 1)
            route = registered[method, f"/api{path}"]
            assert schema["paths"][route.path][method.lower()]["x-automation-scope"] == scope
            request = Request({"type": "http", "method": method, "app": app, "route": route})
            authorize = (
                require_media_auth
                if (method == "GET" and path in DERIVED_IMAGE_ROUTES) or scope == MEDIA_DOWNLOAD_SCOPE
                else require_auth
            )
            assert any(dep.call is authorize for dep in route.dependant.dependencies)
            assert authorize(request, authorization=f"Bearer {granted}")["kind"] == "api"
            wrong = catalog_only if scope == "search:run" else other
            with pytest.raises(HTTPException) as denied:
                authorize(request, authorization=f"Bearer {wrong}")
            assert denied.value.status_code in {401, 403}

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            async def request(method, route, status=200, **options):
                options.setdefault("headers", headers)
                response = await client.request(method, f"/api/v1{route}", **options)
                assert response.status_code == status, (method, route, response.text)
                return response.json() if response.content else None

            sources = await request("GET", "/sources")
            assert sources[0]["id"] == source_id and "config" not in sources[0]
            await request("GET", "/tokens", 403)
            await request("POST", "/models/install", 403, json={"component": "all"})
            for route in ("download", "stream", "direct-access"):
                response = await client.get(f"/api/v1/videos/unknown/{route}", headers=headers)
                assert response.status_code in {401, 403}
            private_job = service.jobs.enqueue("backup_export", {})
            await request("GET", f"/jobs/{private_job}", 404)
            assert all(item["id"] != private_job for item in await request("GET", "/jobs"))
            bulk = await request("POST", "/jobs/bulk-actions", json={"action": "cancel", "job_ids": [private_job]})
            assert not bulk["results"][0]["ok"]

            payload = b"video" * 220_000
            upload = await request("POST", "/uploads", 201, json={
                "source_id": source_id, "filename": "ridge.mp4", "size_bytes": len(payload),
                "sha256": hashlib.sha256(payload).hexdigest(), "client_task_id": "ridge-fixture",
            })
            upload_id = upload["id"]
            for index, chunk in enumerate((payload[:1048576], payload[1048576:])):
                await request("PUT", f"/uploads/{upload_id}/chunks/{index}", content=chunk, headers={
                    **headers, "X-Chunk-Sha256": hashlib.sha256(chunk).hexdigest(),
                })
                resumed = await request("GET", f"/uploads/{upload_id}")
                assert index in resumed["received_chunks"]
            await request("POST", f"/uploads/{upload_id}/complete")
            queued = service.uploads._get(upload_id)
            service.uploads.transfer(queued["job_id"], upload_id)
            key = service.uploads._get(upload_id)["target_key"]
            service.scanner.refresh_path("refresh", source_id, key, upload_id)
            with service.db.transaction() as conn:
                video_id = conn.execute(
                    "SELECT id FROM videos WHERE source_id=? AND source_key=?", (source_id, key),
                ).fetchone()["id"]
                conn.execute("UPDATE videos SET duration_ms=60000 WHERE id=?", (video_id,))
                conn.execute(
                    "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
                    "thumbnail_path,created_at) VALUES(?,?,0,0,1000,?,?)",
                    ("ridge-frame", video_id, "", utcnow()),
                )
            download_url = f"/api/v1/videos/{video_id}/download"
            download_headers = {"Authorization": f"Bearer {download_token}"}
            head = await client.head(download_url, headers=download_headers)
            assert head.status_code == 200 and not head.content
            assert int(head.headers["content-length"]) == len(payload)
            part = await client.get(download_url, headers={**download_headers, "Range": "bytes=0-15"})
            assert part.status_code == 206 and part.content == payload[:16]
            assert part.headers["cache-control"] == "private, no-store"
            full = await client.get(download_url, headers=download_headers)
            assert full.status_code == 200 and full.content == payload
            assert (await client.get(download_url, headers=headers)).status_code == 403
            for route in ("stream", "direct-access"):
                denied = await client.get(f"/api/v1/videos/{video_id}/{route}", headers=download_headers)
                assert denied.status_code in {401, 403}
            service.auth.revoke_api_token(download_id)
            assert (await client.head(download_url, headers=download_headers)).status_code == 401
            await request("PATCH", f"/videos/{video_id}/metadata", json={"title": "ridge"})
            await request("PATCH", f"/videos/{video_id}/metadata", 403, json={"actors": ["unauthorized"]})
            collection = await request("POST", "/collections", 201, json={"name": "旅行"}, headers={
                **headers, "Idempotency-Key": "new-collection-fixture",
            })
            await request("POST", f"/collections/{collection['id']}/videos", json={"video_ids": [video_id]})
            await request("POST", f"/videos/{video_id}/markers", 201, json={"position_ms": 5000})
            group = await request("POST", "/tag-groups", 201, json={"name": "用途"})
            tag = await request("POST", "/tags", 201, json={"name": "山地", "group_id": group["id"]})
            await request("POST", "/videos/tags/bulk", json={"video_ids": [video_id], "tag_ids": [tag["id"]]})

            query = {"text": "ridge", "recognition_types": ["metadata"]}
            keyed = {**headers, "Idempotency-Key": "search-ridge-fixture"}
            task = await request("POST", "/search-tasks", 202, json=query, headers=keyed)
            assert await request("POST", "/search-tasks", 202, json=query, headers=keyed) == task
            await request("POST", "/search-tasks", 409, json={"text": "different"}, headers=keyed)
            task_id = task["id"]
            await request("GET", f"/search-tasks/{task_id}", 404, headers={"Authorization": f"Bearer {other}"})
            assert await request("GET", "/search-tasks", headers={"Authorization": f"Bearer {other}"}) == []
            await request("GET", f"/search-tasks/{task_id}/results", 409)
            extra = [await request("POST", "/search-tasks", 202, json=query) for _ in range(4)]
            await request("POST", "/search-tasks", 429, json=query)
            for queued_task in extra:
                await request("POST", f"/search-tasks/{queued_task['id']}/cancel")

            claimed = service.jobs._claim(lane="search")
            assert claimed[0] == task_id
            assert service.jobs._claim(lane="search") is None
            await service.jobs._execute_claimed(*claimed)
            assert (await request("GET", f"/search-tasks/{task_id}"))["status"] == "completed"
            service.search._sessions.clear()
            page = await request("GET", f"/search-tasks/{task_id}/results")
            assert page["items"][0]["video_id"] == video_id
            assert (await request("POST", f"/search-tasks/{task_id}/cancel"))["status"] == "completed"
            await request("GET", f"/jobs/{task_id}", 404)

            pending = await request("POST", "/search-tasks", 202, json=query)
            cancelled = await request("POST", f"/search-tasks/{pending['id']}/cancel")
            assert cancelled["status"] == "cancelled"
            assert service.jobs._claim(lane="search") is None
            running = await request("POST", "/search-tasks", 202, json=query)
            claimed = service.jobs._claim(lane="search")
            assert claimed[0] == running["id"]
            await request("POST", f"/search-tasks/{running['id']}/cancel")
            await service.jobs._execute_claimed(*claimed)
            assert (await request("GET", f"/search-tasks/{running['id']}"))["status"] == "cancelled"

            image = BytesIO()
            Image.new("RGB", (40, 40), "green").save(image, format="PNG")
            picture = await request("POST", "/query-images", 201, files={
                "file": ("query.png", image.getvalue(), "image/png"),
            })
            image_query = {"image_id": picture["id"]}
            await request(
                "POST", "/search-tasks", 400, json=image_query,
                headers={"Authorization": f"Bearer {other}"},
            )
            image_task = await request("POST", "/search-tasks", 202, json=image_query)
            assert service.jobs._claim(lane="search")[0] == image_task["id"]
            with service.db.transaction() as conn:
                conn.execute("UPDATE query_images SET expires_at=? WHERE id=?", ("2000-01-01", picture["id"]))
                conn.execute("UPDATE jobs SET heartbeat_at=? WHERE id=?", ("2000-01-01", image_task["id"]))
            service._cleanup_expired_state()
            assert service.jobs.recover_stale() == 1
            await service.jobs._execute_claimed(*service.jobs._claim(lane="search"))
            assert (await request("GET", f"/search-tasks/{image_task['id']}"))["status"] == "completed"
            service._cleanup_expired_state()
            with service.db.read() as conn:
                assert conn.execute("SELECT id FROM query_images WHERE id=?", (picture["id"],)).fetchone() is None

            trashed = await request("POST", "/files/trash", json={"source_id": source_id, "keys": [key]})
            trash_id = trashed["ids"][0]
            await request("DELETE", f"/trash/{trash_id}", 403)
            await request("POST", f"/trash/{trash_id}/restore")
            assert (media / key).is_file()
            service.auth.revoke_api_token(token_id)
            await request("GET", "/search-tasks", 401)

    try:
        asyncio.run(scenario())
    finally:
        service.db.close()
