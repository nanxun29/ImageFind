"""Regression cases for the audit remediation, including adversarial inputs."""

import asyncio
import io
from pathlib import Path

import httpx
import pytest
from imagefind.api import LoginBody, videos
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.diagnostics import Diagnostics
from imagefind.main import create_app
from imagefind.request_limits import AuthenticationBodyLimitMiddleware
from PIL import Image
from pydantic import ValidationError
from starlette.responses import JSONResponse


def test_authentication_body_limit_precedes_parsing_and_is_scoped():
    calls = []

    async def endpoint(scope, receive, send):
        calls.append(scope["path"])
        message = await receive()
        await JSONResponse({"bytes": len(message.get("body", b""))})(scope, receive, send)

    async def scenario():
        transport = httpx.ASGITransport(app=AuthenticationBodyLimitMiddleware(endpoint))
        async with httpx.AsyncClient(transport=transport, base_url="http://local") as client:
            assert (await client.post("/api/v1/auth/login", content=b"x" * 16385)).status_code == 413

            async def chunks():
                yield b"x" * 8192
                yield b"x" * 8193

            assert (await client.post("/api/v1/auth/login", content=chunks())).status_code == 413
            assert calls == []
            response = await client.post("/api/v1/auth/login", content=b"x" * 16384)
            assert response.json()["bytes"] == 16384
            assert (await client.post("/api/v1/uploads", content=b"x" * 20000)).status_code == 200

    asyncio.run(scenario())
    assert LoginBody(password="x" * 256).password == "x" * 256
    with pytest.raises(ValidationError):
        LoginBody(password="x" * 257)


def test_sse_does_not_pollute_request_percentiles():
    diagnostic = Diagnostics()
    for _ in range(19):
        diagnostic.record_request("GET", "/api/v1/videos", 200, 10)
    for _ in range(2):
        diagnostic.record_request("GET", "/api/v1/events", 200, 60000)
    status = diagnostic.status()
    assert status["request_p95_ms"] == 10
    assert status["request_count_window"] == 19
    assert status["sse_count_window"] == 2
    assert not status["slow_requests"]
    for _ in range(250):
        diagnostic.record_request("GET", "/api/v1/events", 200, 60000)
    assert diagnostic.status()["request_p95_ms"] == 10


def test_images_cookies_and_static_cache(tmp_path: Path, monkeypatch):
    frontend = tmp_path / "frontend"
    (frontend / "assets").mkdir(parents=True)
    (frontend / "index.html").write_text("<html><head></head><body>app</body></html>")
    (frontend / "assets" / "index-abcdefgh.js").write_text("console.log(1)")
    app = create_app(Settings(data_dir=tmp_path / "data", frontend_dir=frontend, embedding_backend="hash"))
    service = app.state.services

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="https://local") as client:
            setup = await client.post("/api/v1/setup", json={"password": "secure remediation password"})
            assert setup.status_code == 200
            assert "Secure" in setup.headers["set-cookie"]
            headers = {"X-CSRF-Token": setup.json()["csrf_token"]}
            for format_, mime in [
                ("JPEG", "image/jpeg"),
                ("PNG", "image/png"),
                ("WEBP", "image/webp"),
                ("GIF", "image/gif"),
                ("BMP", "image/bmp"),
                ("TIFF", "image/jpeg"),
            ]:
                payload = io.BytesIO()
                Image.new("RGB", (4, 4)).save(payload, format=format_)
                result = await client.post(
                    "/api/v1/query-images", headers=headers, files={"file": ("image", payload.getvalue(), mime)}
                )
                assert result.status_code == (415 if format_ == "TIFF" else 201), result.text
            before = set(service.settings.uploads_dir.iterdir())
            assert len(before) == 5
            result = await client.post(
                "/api/v1/query-images", headers=headers, files={"file": ("image", b"broken", "image/png")}
            )
            assert result.status_code == 400
            payload = io.BytesIO()
            Image.new("RGB", (4, 4)).save(payload, format="PNG")
            result = await client.post(
                "/api/v1/query-images", headers=headers, files={"file": ("image", payload.getvalue(), "image/jpeg")}
            )
            assert result.status_code == 415
            monkeypatch.setattr(Image, "MAX_IMAGE_PIXELS", 10)
            result = await client.post(
                "/api/v1/query-images", headers=headers, files={"file": ("image", payload.getvalue(), "image/png")}
            )
            assert result.status_code == 413
            assert set(service.settings.uploads_dir.iterdir()) == before
            index = await client.get("/")
            assert index.headers["cache-control"] == "no-store"
            asset = await client.get("/assets/index-abcdefgh.js")
            assert "immutable" in asset.headers["cache-control"]
            cached = await client.get("/assets/index-abcdefgh.js", headers={"If-None-Match": asset.headers["etag"]})
            assert cached.status_code == 304 and cached.content == b""
            partial = await client.get("/assets/index-abcdefgh.js", headers={"Range": "bytes=0-6"})
            assert partial.status_code == 206 and partial.text == "console"
            assert (await client.post("/api/v1/auth/login", json={"password": "x" * 257})).status_code == 422
            logout = await client.post("/api/v1/auth/logout", headers=headers)
            assert "Secure" in logout.headers["set-cookie"]
        async with httpx.AsyncClient(transport=transport, base_url="http://local") as client:
            login = await client.post(
                "/api/v1/auth/login",
                json={"password": "secure remediation password"},
                headers={"X-Forwarded-Proto": "https"},
            )
            assert login.status_code == 200
            assert "Secure" not in login.headers["set-cookie"]

    try:
        asyncio.run(scenario())
    finally:
        service.db.close()


def test_video_pagination_preserves_sort_filter_and_details(tmp_path: Path):
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash"))
    service = app.state.services
    now = utcnow()
    with service.db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            ("s", "local", "test", "{}", now, now),
        )
        for i in range(35):
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
                "VALUES(?,?,?,?,?,?,?,?)",
                (f"v{i:03}", "s", f"{i}.mp4", f"clip {i}", f"{i}.mp4", str(i), now, now),
            )
    try:
        for sort in ("updated", "added", "last_played", "favorited"):
            all_rows = videos(service, {}, sort=sort, limit=100)
            paged = videos(service, {}, sort=sort, limit=20) + videos(service, {}, sort=sort, limit=20, offset=20)
            assert paged == all_rows
            assert len(paged) == 35
            assert videos(service, {}, sort=sort, offset=35) == []
        assert len(videos(service, {}, q="clip 3", source_id="s")) == 6
        assert videos(service, {}, favorite=True) == []
        assert len(videos(service, {}, series="")) == 35
    finally:
        service.db.close()
