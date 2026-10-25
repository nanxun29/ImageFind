from __future__ import annotations

import asyncio
import sqlite3
from contextlib import contextmanager
from types import SimpleNamespace

import httpx
import pytest
from fastapi import FastAPI
from imagefind import api
from imagefind.uploads import UploadService


@pytest.mark.parametrize("backend", ["legacy_webdav", "openlist_native"])
def test_bulk_clear_deduplicated_history_without_staging_keeps_media(tmp_path, backend):
    """Exercise the mobile endpoint with empty, missing and retained staging paths."""
    media = tmp_path / "library.mp4"
    media.write_bytes(b"existing library media")
    staging = tmp_path / "retained.part"
    staging.write_bytes(b"retained recovery copy")
    conn = sqlite3.connect(":memory:", check_same_thread=False)
    conn.row_factory = sqlite3.Row
    conn.executescript(
        "CREATE TABLE uploads (id TEXT PRIMARY KEY, status TEXT, temp_path TEXT, "
        "storage_backend TEXT, source_id TEXT, received_json TEXT);"
        "CREATE TABLE ingest_guards (upload_id TEXT);"
        "CREATE TABLE videos (id TEXT PRIMARY KEY, source_key TEXT);"
    )
    rows = [
        ("deduplicated", "completed", ""),
        ("missing", "completed", str(tmp_path / "already-removed.part")),
        ("failed", "failed", str(staging)),
        ("cancelled", "cancelled", ""),
        ("active", "receiving", ""),
    ]
    conn.executemany(
        "INSERT INTO uploads VALUES(?,?,?,?,?,?)",
        [(key, status, path, backend, "source", "[]") for key, status, path in rows],
    )
    conn.execute("INSERT INTO videos VALUES('video',?)", (str(media),))
    conn.executemany("INSERT INTO ingest_guards VALUES(?)", [(row[0],) for row in rows])
    conn.commit()

    @contextmanager
    def transaction():
        with conn:
            yield conn

    native_cleanups = []
    uploads = UploadService(
        SimpleNamespace(read=transaction, transaction=transaction),
        None,
        None,
        None,
        SimpleNamespace(cleanup=lambda *args: native_cleanups.append(args)),
    )
    app = FastAPI()
    app.include_router(api.router)
    app.dependency_overrides[api.services] = lambda: SimpleNamespace(uploads=uploads)
    app.dependency_overrides[api.require_auth] = lambda: {}

    async def scenario():
        transport = httpx.ASGITransport(app=app, raise_app_exceptions=False)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            response = await client.post(
                "/api/v1/uploads/bulk-actions",
                json={
                    "action": "discard",
                    "upload_ids": [row[0] for row in rows] + ["deduplicated"],
                },
            )
            assert response.status_code == 200
            results = response.json()["results"]
            assert [item["id"] for item in results] == [row[0] for row in rows]
            assert [item["ok"] for item in results] == [True, True, True, True, False]
            assert "请先取消" in results[-1]["error"]

    try:
        asyncio.run(scenario())
        assert media.read_bytes() == b"existing library media"
        assert conn.execute("SELECT id FROM videos").fetchone()["id"] == "video"
        assert [row["id"] for row in conn.execute("SELECT id FROM uploads")] == ["active"]
        assert [row["upload_id"] for row in conn.execute("SELECT upload_id FROM ingest_guards")] == ["active"]
        assert not staging.exists()
        assert len(native_cleanups) == (4 if backend == "openlist_native" else 0)
    finally:
        conn.close()
