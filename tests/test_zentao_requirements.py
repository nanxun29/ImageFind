from __future__ import annotations

import asyncio
from pathlib import Path
from types import SimpleNamespace

import httpx
import pytest
from imagefind.accelerator import AcceleratorService
from imagefind.config import Settings
from imagefind.direct_transfers import DirectTransfers, RegistrationPending, ciphertext_size
from imagefind.main import create_app


@pytest.mark.parametrize("mode", ["direct", "encrypted"])
def test_observe_refreshes_every_parent_before_object_lookup(mode):
    refreshed = []
    expected = ciphertext_size(12) if mode == "encrypted" else 12

    class Client:
        def refresh_directory(self, path):
            refreshed.append(path)

        def object_info(self, path, **kwargs):
            assert path.rsplit("/", 1)[0] in refreshed
            if path.endswith("movie.mp4"):
                return {"size": expected, "modified": "version"}
            return {"is_dir": True}

        def close(self):
            pass

    service = object.__new__(DirectTransfers)
    service.source = lambda _: {"config": {"root_path": "drive/library", "mode": mode}}
    service.client = lambda _: Client()
    service.app = SimpleNamespace(
        sources=SimpleNamespace(
            connector=lambda _: SimpleNamespace(
                item=lambda _: SimpleNamespace(size_bytes=12, fingerprint="verified", etag="version", modified_at=None),
                close=lambda: None,
            )
        )
    )
    result = service.observe("source", "logical/movie.mp4", "year/hash/movie.mp4", 12)
    assert refreshed == ["drive/library", "drive/library/year", "drive/library/year/hash"]
    assert result["logical_fingerprint"] == "verified"


@pytest.mark.parametrize(
    "info,code", [(None, "object_pending"), ({"size": 0}, "size_mismatch"), ({"size": "invalid"}, "size_mismatch")]
)
def test_observe_keeps_missing_or_incomplete_objects_unregistered(info, code):
    service = object.__new__(DirectTransfers)
    service.source = lambda _: {"config": {"root_path": "root", "mode": "direct"}}
    service.client = lambda _: SimpleNamespace(
        refresh_directory=lambda _: None, object_info=lambda *a, **kw: info, close=lambda: None
    )
    with pytest.raises(RegistrationPending) as error:
        service.observe("source", "movie.mp4", "movie.mp4", 12)
    assert error.value.code == code


@pytest.fixture
def setup(tmp_path):
    settings = Settings(data_dir=tmp_path / "data", embedding_backend="hash", upload_reserve_gb=0)
    settings.prepare()
    app = create_app(settings)
    media = tmp_path / "media"
    media.mkdir()
    service = app.state.services
    source = service.sources.add_local("destination", str(media))
    service.storage.set_writable(source, True)
    return service, source


def test_recovery_preview_and_clear_preserve_history_and_live_references(setup):
    service, source = setup
    first = service.uploads.create(source, "", "first.mp4", 12)
    active = service.uploads.create(source, "", "active.mp4", 12)
    second = service.uploads.create(source, "", "second.mp4", 12)
    first_path = Path(service.uploads._get(first["id"])["temp_path"])
    shared_path = Path(service.uploads._get(active["id"])["temp_path"])
    with service.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed' WHERE id=?", (first["id"],))
        conn.execute(
            "UPDATE uploads SET status='failed',external_local_path=? WHERE id=?", (str(shared_path), second["id"])
        )
    preview = service.uploads.clear_recovery(dry_run=True)
    assert preview["matched"] == 2
    assert preview["will_free_bytes"] == 24
    assert first_path.exists()
    result = service.uploads.clear_recovery(dry_run=False)
    assert result["freed_bytes"] == 24
    assert result["skipped_active"] == 1
    assert not first_path.exists()
    assert shared_path.exists()
    assert service.uploads._get(first["id"])["status"] == "failed"
    assert service.uploads._get(active["id"])["status"] == "receiving"
    assert service.uploads._get(first["id"])["recovery_state"] == "missing"


def test_recovery_reports_partial_failure_and_counts_shared_file_once(setup, monkeypatch):
    service, source = setup
    first = service.uploads.create(source, "", "one.mp4", 8)
    second = service.uploads.create(source, "", "two.mp4", 8)
    one = Path(service.uploads._get(first["id"])["temp_path"])
    two = Path(service.uploads._get(second["id"])["temp_path"])
    with service.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='cancelled',external_local_path=?", (str(one),))
    unlink = Path.unlink

    def fail(path, *args, **kwargs):
        if path == two:
            raise PermissionError("test file is busy")
        return unlink(path, *args, **kwargs)

    monkeypatch.setattr(Path, "unlink", fail)
    result = service.uploads.clear_recovery(dry_run=False)
    assert result["freed_bytes"] == 8
    assert len(result["errors"]) == 1
    assert two.exists()
    assert service.uploads._get(second["id"])["temp_path"] == str(two)


def test_server_directory_mapping_resume_and_source_preservation(setup, tmp_path, monkeypatch):
    service, source = setup
    root = tmp_path / "originals"
    (root / "Series" / "Season" / "Part").mkdir(parents=True)
    (root / "Series" / "Season" / "Part" / "movie.mp4").write_bytes(b"video original")
    (root / "root.mp4").write_bytes(b"root video")
    (root / "ignore.txt").write_text("skip")
    with service.db.transaction() as conn:
        from imagefind.collections import create_collection

        create_collection(conn, "Series")
    preview = service.server_uploads.preview(str(root))
    assert preview["count"] == 2
    started = service.server_uploads.start(source, str(root))
    service.server_uploads.run(started["job_id"], started["id"])
    state = service.server_uploads.status(started["id"])
    assert all(item["upload_status"] == "queued" for item in state["files"])
    ids = [item["upload_id"] for item in state["files"]]
    service.server_uploads.run(started["job_id"], started["id"])
    assert [item["upload_id"] for item in service.server_uploads.status(started["id"])["files"]] == ids
    assert (root / "root.mp4").read_bytes() == b"root video"
    with service.db.read() as conn:
        assert conn.execute("SELECT count(*) AS n FROM uploads").fetchone()["n"] == 2
        collection = conn.execute("SELECT id FROM collections WHERE name='Series (1)'").fetchone()
        groups = conn.execute(
            "SELECT name FROM collection_items WHERE collection_id=? ORDER BY created_at", (collection["id"],)
        ).fetchall()
        assert [r["name"] for r in groups] == ["Season", "Part"]
        assert (
            conn.execute("SELECT collection_id FROM uploads WHERE filename='root.mp4'").fetchone()["collection_id"]
            is None
        )


def test_server_directory_rejects_changed_source_and_managed_paths(setup, tmp_path):
    service, source = setup
    root = tmp_path / "inputs"
    root.mkdir()
    file = root / "movie.mp4"
    file.write_bytes(b"original")
    batch = service.server_uploads.start(source, str(root))
    file.write_bytes(b"changed size")
    with pytest.raises(ValueError, match="未加入"):
        service.server_uploads.run(batch["job_id"], batch["id"])
    assert "源文件已变化" in service.server_uploads.status(batch["id"])["files"][0]["error"]
    with pytest.raises(ValueError, match="系统管理"):
        service.server_uploads.preview(str(service.settings.data_dir))
    assert not list(service.settings.upload_staging_dir.glob("server-*.copy"))


def test_gpu_device_is_persisted_and_request_does_not_change_to_another_gpu(setup, monkeypatch):
    import sys

    service, source = setup

    class Core:
        available_devices = ["CPU", "GPU.0", "GPU.1"]

        def get_property(self, device, key):
            return device

    monkeypatch.setitem(sys.modules, "openvino", SimpleNamespace(Core=Core))
    service.accelerator.refresh()
    service.inference.select_gpu("GPU.1", service.resources.set_gpu_device)
    assert service.accelerator.device_for("visual") == "GPU.1"
    assert service.accelerator.device_for("ocr") == "GPU.1"
    assert service.accelerator.device_for("faces") == "GPU.1"
    assert service.db.setting("ai_gpu_device") == "GPU.1"
    recreated = AcceleratorService(Settings(data_dir=service.settings.data_dir, ai_gpu_device="GPU.1"))
    assert recreated.device_for("visual") == "GPU.1"
    Core.available_devices = ["CPU", "GPU.0"]
    recreated.refresh()
    assert recreated.device_for("visual") == "CPU"
    assert recreated.status()["components"]["visual"]["requested_device"] == "GPU.1"
    assert "GPU.1" in recreated.status()["unavailable_reason"]


def test_server_upload_and_recovery_endpoints_require_auth(setup):
    service, source = setup
    from fastapi import FastAPI
    from imagefind.api import router

    app = FastAPI()
    app.state.services = service
    app.include_router(router)

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            for route in (
                "/uploads/server-directory/preview",
                "/uploads/server-directory",
                "/uploads/recovery/cleanup",
            ):
                response = await client.post("/api/v1" + route, json={"path": "/tmp", "source_id": source})
                assert response.status_code == 401

    asyncio.run(scenario())


def test_cleanup_rechecks_active_jobs_and_preserves_catalog_retry(setup):
    service, source = setup
    active = service.uploads.create(source, "", "active.mp4", 12)
    service.uploads.receive_chunk(active["id"], 0, b"twelve bytes")
    service.uploads.complete(active["id"])
    catalog = service.uploads.create(source, "", "catalog.mp4", 8)
    with service.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed' WHERE id=?", (active["id"],))
        conn.execute(
            "UPDATE uploads SET status='failed',failure_stage='catalog',target_key='remote.mp4' WHERE id=?",
            (catalog["id"],),
        )
    result = service.uploads.clear_recovery(dry_run=False)
    assert result["skipped_active"] == 1
    assert Path(service.uploads._get(active["id"])["temp_path"]).exists()
    assert service.uploads._get(catalog["id"])["recovery_state"] == "catalog"


def test_server_batch_repairs_creation_crash_and_reuses_collection(setup, tmp_path, monkeypatch):
    service, source = setup
    root = tmp_path / "crash-inputs"
    (root / "Series").mkdir(parents=True)
    (root / "Series" / "clip.mp4").write_bytes(b"test-original")
    batch = service.server_uploads.start(source, str(root))
    original = service.uploads.complete
    monkeypatch.setattr(service.uploads, "complete", lambda _: (_ for _ in ()).throw(RuntimeError("crash")))
    with pytest.raises(ValueError):
        service.server_uploads.run(batch["job_id"], batch["id"])
    monkeypatch.setattr(service.uploads, "complete", original)
    service.server_uploads.run(batch["job_id"], batch["id"])
    with service.db.read() as conn:
        assert conn.execute("SELECT count(*) AS n FROM uploads").fetchone()["n"] == 1
        assert conn.execute("SELECT count(*) AS n FROM collections").fetchone()["n"] == 1
    assert service.server_uploads.status(batch["id"])["files"][0]["upload_status"] == "queued"


def test_copy_rejects_source_modified_during_copy(setup, tmp_path, monkeypatch):
    service, source = setup
    root = tmp_path / "changing"
    root.mkdir()
    video = root / "clip.mp4"
    video.write_bytes(b"original bytes")
    batch = service.server_uploads.start(source, str(root))
    items = service.server_uploads.status(batch["id"])["files"]
    changed = False

    def checkpoint(_):
        nonlocal changed
        if not changed:
            video.write_bytes(b"another video with different size")
            changed = True

    monkeypatch.setattr(service.jobs, "checkpoint", checkpoint)
    with pytest.raises(ValueError, match="复制期间"):
        service.server_uploads.copy(root, items[0], service.settings.upload_staging_dir / "test.copy", "job")


def test_specific_gpu_never_accepts_a_different_execution_device(tmp_path):
    accelerator = AcceleratorService(Settings(data_dir=tmp_path, ai_gpu_device="GPU.1"))
    with pytest.raises(RuntimeError, match="与所选显卡"):
        accelerator.mark_ready("visual", "GPU.1", ["GPU.0"])


def test_directory_api_roundtrip_and_gpu_selection_validation(setup, tmp_path, monkeypatch):
    service, source = setup
    from fastapi import FastAPI
    from imagefind import api

    app = FastAPI()
    app.include_router(api.router)
    app.dependency_overrides[api.services] = lambda: service
    app.dependency_overrides[api.require_auth] = lambda: {}
    inputs = tmp_path / "api-input"
    inputs.mkdir()
    (inputs / "clip.mp4").write_bytes(b"original")

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            browse = await client.get("/api/v1/uploads/server-directory/browse", params={"path": str(inputs)})
            assert browse.status_code == 200
            preview = await client.post("/api/v1/uploads/server-directory/preview", json={"path": str(inputs)})
            assert preview.json()["count"] == 1
            start = await client.post(
                "/api/v1/uploads/server-directory", json={"path": str(inputs), "source_id": source}
            )
            assert start.status_code == 202
            state = await client.get("/api/v1/uploads/server-directory/" + start.json()["id"])
            assert len(state.json()["files"]) == 1
            batches = await client.get("/api/v1/uploads/server-directory/batches")
            assert batches.json()[0]["id"] == start.json()["id"]
            response = await client.patch("/api/v1/system/resources", json={"ai_gpu_device": "GPU.99"})
            assert response.status_code == 400
            assert service.db.setting("ai_gpu_device", "auto") == "auto"

    asyncio.run(scenario())
