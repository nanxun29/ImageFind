from __future__ import annotations

import asyncio
import hashlib
from datetime import UTC, datetime, timedelta
from types import SimpleNamespace

import httpx
import pytest
from imagefind.config import Settings
from imagefind.direct_transfers import DirectTransferConflict, ciphertext_size
from imagefind.main import create_app


@pytest.fixture
def direct(tmp_path, monkeypatch):
    settings = Settings(data_dir=tmp_path / "data", embedding_backend="hash")
    app = create_app(settings)
    media = tmp_path / "media"
    media.mkdir()
    source_id = app.state.services.sources.add_local("test library", str(media))
    services = app.state.services
    service = services.direct_transfers
    source = {
        "id": source_id,
        "name": "encrypted library",
        "enabled": True,
        "config": {"mode": "encrypted", "driver": "alist", "root_path": "drive/library"},
        "secrets": {"crypt_password": "test-password", "crypt_salt": "test-salt"},
    }
    monkeypatch.setattr(service, "source", lambda _: source)
    monkeypatch.setattr(service, "encode", lambda _, key: "encoded/" + key)
    monkeypatch.setattr(services.storage, "matching_content_key", lambda *a, **kw: None)
    monkeypatch.setattr(
        services.storage,
        "resolve_target_key",
        lambda sid, folder, name, conflict: "/".join(part for part in (folder, name) if part),
    )
    observed = {"size": ciphertext_size(12), "modified": "version-one", "logical_fingerprint": "fingerprint-one"}
    monkeypatch.setattr(service, "observe", lambda *args: dict(observed))
    challenge = service.challenge("admin", source_id, "root-id", "139-account")
    with services.db.transaction() as conn:
        conn.execute("UPDATE direct_transfer_bindings SET verified=1 WHERE id=?", (challenge["binding_id"],))
    body = {
        "source_id": source_id,
        "binding_id": challenge["binding_id"],
        "client_id": "device-test-client-001",
        "filename": "movie.mp4",
        "directory": "movies",
        "plaintext_size": 12,
        "plaintext_sha256": hashlib.sha256(b"hello world!").hexdigest(),
    }
    _, token = services.auth.create_api_token("test")
    yield SimpleNamespace(
        app=app,
        services=services,
        service=service,
        body=body,
        observed=observed,
        source=source,
        headers={"Authorization": f"Bearer {token}"},
    )


def test_ciphertext_boundaries():
    assert ciphertext_size(1) == 49
    assert ciphertext_size(65536) == 65584
    assert ciphertext_size(65537) == 65601


def test_claim_idempotency_content_wait_and_owner_isolation(direct):
    d = direct
    first = d.service.prepare("admin", d.body)
    assert first["status"] == "reserved"
    assert d.service.prepare("admin", d.body)["id"] == first["id"]
    other = dict(d.body, client_id="device-test-client-002")
    assert d.service.prepare("admin", other)["status"] == "waiting_duplicate"
    with pytest.raises(KeyError):
        d.service.status(first["id"], "different-owner")
    with pytest.raises(DirectTransferConflict):
        d.service.prepare("admin", dict(d.body, plaintext_size=13))


def test_registration_is_idempotent_and_device_hash_never_promoted(direct):
    d = direct
    plan = d.service.prepare("admin", d.body)
    receipt = {"cloud_file_id": "file-123", "ciphertext_sha256": "a" * 64}
    first = d.service.complete(plan["id"], "admin", receipt)
    again = d.service.complete(plan["id"], "admin", receipt)
    assert first["status"] == "registered"
    assert first["job_id"] == again["job_id"]
    with d.services.db.read() as conn:
        assert conn.execute("SELECT count(*) AS n FROM jobs WHERE kind='refresh_path'").fetchone()["n"] == 1
        assert (
            conn.execute(
                "SELECT count(*) AS n FROM videos WHERE content_sha256=?", (d.body["plaintext_sha256"],)
            ).fetchone()["n"]
            == 0
        )
    duplicate = d.service.prepare("admin", dict(d.body, client_id="device-test-client-002", directory="elsewhere"))
    registration = duplicate.pop("registration_id")
    assert duplicate == {
        "status": "deduplicated",
        "target_key": plan["target_key"],
        "hash_origin": "authenticated_device",
    }
    assert d.service.status(registration, "admin")["organization_status"] == "pending"
    d.observed["modified"] = "replaced"
    assert d.service.prepare("admin", dict(d.body, client_id="device-test-client-003"))["status"] == "reserved"


def test_cancel_and_expired_claim_recovery(direct):
    d = direct
    first = d.service.prepare("admin", d.body)
    with d.services.db.transaction() as conn:
        conn.execute(
            "UPDATE direct_transfer_records SET lease_until=? WHERE id=?",
            ((datetime.now(UTC) - timedelta(hours=2)).isoformat(), first["id"]),
        )
    second = d.service.prepare("admin", dict(d.body, client_id="device-test-client-002"))
    assert second["status"] == "reserved"
    with pytest.raises(DirectTransferConflict):
        d.service.heartbeat(first["id"], "admin")
    d.service.cancel(second["id"], "admin")
    with pytest.raises(DirectTransferConflict):
        d.service.complete(second["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})
    assert d.service.heartbeat(first["id"], "admin")["status"] == "reserved"


def test_destination_reservation_renames_different_content(direct):
    d = direct
    first = d.service.prepare("admin", d.body)
    second = d.service.prepare(
        "admin",
        dict(d.body, client_id="device-test-client-002", plaintext_sha256=d.body["plaintext_sha256"][:2] + "a" * 62),
    )
    assert first["target_key"].endswith("/" + d.body["plaintext_sha256"][:2] + "/movie.mp4")
    assert second["target_key"] == first["target_key"].replace("movie.mp4", "movie (1).mp4")


def test_key_rotation_requires_rebinding(direct):
    d = direct
    plan = d.service.prepare("admin", d.body)
    d.source["secrets"]["crypt_salt"] = "new-salt"
    with pytest.raises(DirectTransferConflict):
        d.service.complete(plan["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "b" * 64})
    with pytest.raises(DirectTransferConflict):
        d.service.prepare("admin", dict(d.body, client_id="device-test-client-002"))


def test_completion_repairs_enqueue_crash(direct, monkeypatch):
    d = direct
    plan = d.service.prepare("admin", d.body)
    enqueue = d.services.jobs.enqueue
    monkeypatch.setattr(d.services.jobs, "enqueue", lambda *a, **kw: (_ for _ in ()).throw(RuntimeError("interrupted")))
    with pytest.raises(RuntimeError):
        d.service.complete(plan["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})
    assert d.service.row(plan["id"], "admin")["status"] == "registered"
    monkeypatch.setattr(d.services.jobs, "enqueue", enqueue)
    assert d.service.complete(plan["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})["job_id"]


def test_ciphertext_checksum_mismatch_does_not_register(direct):
    direct.observed["hash_info"] = {"sha256": "b" * 64}
    plan = direct.service.prepare("admin", direct.body)
    with pytest.raises(ValueError, match="校验"):
        direct.service.complete(plan["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})
    assert direct.service.row(plan["id"], "admin")["status"] == "reserved"


def test_api_authentication_sensitive_config_and_validation(direct):
    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=direct.app), base_url="http://test") as client:
            prefix = "/api/v1/direct-transfers"
            assert (await client.get(f"{prefix}/libraries/{direct.body['source_id']}/crypto")).status_code == 401
            config = await client.get(f"{prefix}/libraries/{direct.body['source_id']}/crypto", headers=direct.headers)
            assert config.status_code == 200
            assert config.headers["cache-control"] == "no-store"
            assert config.json()["crypt"]["data_key_b64"]
            assert "crypt_password" not in config.text
            invalid = await client.post(
                f"{prefix}/prepare", headers=direct.headers, json=dict(direct.body, plaintext_size=0)
            )
            assert invalid.status_code == 422
            created = await client.post(f"{prefix}/prepare", headers=direct.headers, json=direct.body)
            assert created.status_code == 200
            invalid = await client.post(
                f"{prefix}/prepare", headers=direct.headers, json=dict(direct.body, filename="../bad.mp4")
            )
            assert invalid.status_code == 400

    asyncio.run(scenario())


@pytest.mark.parametrize("output", ["ciphertext-path\n", '{"movie.mp4":"ciphertext-path"}'])
def test_stock_rclone_and_wrapped_json_path_outputs(tmp_path, monkeypatch, output):
    from imagefind.remote import RcloneManager

    manager = object.__new__(RcloneManager)
    manager.settings = SimpleNamespace(rclone_dir=tmp_path / "rclone")
    monkeypatch.setattr(manager, "_binary", lambda: "rclone")
    monkeypatch.setattr(manager, "_obscure", lambda value: "obscured")
    monkeypatch.setattr("imagefind.remote.subprocess.run", lambda *a, **kw: SimpleNamespace(stdout=output))
    source = {
        "config": {"driver": "alist", "mode": "encrypted"},
        "secrets": {"crypt_password": "test", "crypt_salt": "salt"},
    }
    assert manager.encode_crypt_path(source, "movie.mp4") == "ciphertext-path"


def test_key_material_matches_content_and_name_vectors():
    from imagefind.remote import RcloneManager

    material = RcloneManager.crypt_key_material("test-password", "test-salt")
    assert len(material) == 80
    assert material[:32] == RcloneManager.crypt_data_key("test-password", "test-salt")
    assert material[32:64].hex() == "725d43008726d2a7e20fd6677002bd21dd12f9dd3e957468093eb3b6db390af9"
    assert material[64:80].hex() == "e4b116db38ab3cb2ada205f6dfc707fc"


@pytest.mark.parametrize(
    "case,code,retryable",
    [
        ("pending", "proof_pending", True),
        ("size", "proof_size_mismatch", False),
        ("content", "proof_content_mismatch", False),
        ("oversize", "proof_content_mismatch", False),
        ("expired", "binding_expired", False),
        ("unavailable", "remote_unavailable", True),
        ("valid", None, False),
    ],
)
def test_binding_verification_refreshes_parent_and_reports_status(direct, monkeypatch, case, code, retryable):
    d = direct
    challenge = d.service.challenge("admin", d.body["source_id"], "root-id", "139-account")
    calls = []
    proof = challenge["probe_content"].encode()

    class Client:
        def refresh_directory(self, path):
            calls.append(("refresh", path))
            if case == "unavailable":
                raise RuntimeError("upstream unavailable")

        def object_info(self, path, *, refresh):
            calls.append(("get", path, refresh))
            assert calls[0] == ("refresh", "drive/library")
            return None if case == "pending" else {"size": 63 if case == "size" else 64}

        def raw_access(self, path):
            return {"url": "https://proof.test/file", "headers": {}}

        def close(self):
            calls.append(("close",))

    monkeypatch.setattr(d.service, "client", lambda _: Client())
    content = b"x" * 65 if case == "oversize" else b"x" * 64 if case == "content" else proof
    transport = httpx.MockTransport(lambda _: httpx.Response(200, content=content))
    with httpx.Client(transport=transport) as client:
        monkeypatch.setattr("imagefind.direct_transfers.httpx.stream", client.stream)
        if case == "expired":
            with d.services.db.transaction() as conn:
                conn.execute(
                    "UPDATE direct_transfer_bindings SET created_at=? WHERE id=?",
                    ((datetime.now(UTC) - timedelta(hours=2)).isoformat(), challenge["binding_id"]),
                )

        async def request():
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=d.app), base_url="http://test") as api:
                return await api.post(
                    f"/api/v1/direct-transfers/bindings/{challenge['binding_id']}/verify", headers=d.headers
                )

        response = asyncio.run(request())
        if code is None:
            assert response.status_code == 200
            assert response.json()["verified"] is True
            # Verified bindings remain idempotent after proof cleanup.
            assert d.service.verify_binding(challenge["binding_id"], "admin")["verified"] is True
        else:
            assert response.status_code == (503 if case == "unavailable" else 409)
            assert response.json()["code"] == code
            assert response.json()["retryable"] is retryable
            assert isinstance(response.json()["detail"], str)
            assert not d.service.binding(challenge["binding_id"], "admin")["verified"]
    if case != "expired":
        assert calls[-1] == ("close",)


def test_retry_after_month_change_preserves_reserved_targets(direct, monkeypatch):
    from imagefind import direct_transfers as module

    monkeypatch.setattr(module, "utcnow", lambda: "2026-10-31T23:59:00+00:00")
    first = direct.service.prepare("admin", direct.body)
    assert "/2026/10/" in first["target_key"]
    monkeypatch.setattr(module, "utcnow", lambda: "2026-11-01T00:01:00+00:00")
    second = direct.service.prepare("admin", direct.body)
    assert second["id"] == first["id"]
    assert second["target_key"] == first["target_key"]
    assert second["physical_key"] == first["physical_key"]


def test_collection_directory_import_and_direct_destination(direct):
    from imagefind.collections import assign_videos
    from imagefind.database import utcnow
    from imagefind.transfer_catalog import directory, resolve_directories

    d = direct
    request = {
        "source_id": d.body["source_id"],
        "paths": ["旅行/海边", "旅行/海边/日落"],
        "collection_id": None,
        "parent_id": None,
    }
    first = resolve_directories(d.service, request)["directories"]
    assert resolve_directories(d.service, request)["directories"] == first
    cid = first["旅行/海边"]["collection_id"]
    pid = first["旅行/海边"]["parent_id"]
    assert first["旅行/海边/日落"]["parent_id"] != pid
    with d.services.db.transaction() as conn:
        now = utcnow()
        for vid in ["root-video", "group-video"]:
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,"
                "fingerprint,status,created_at,updated_at) VALUES(?,?,?,?,?,12,'fp',"
                "'pending',?,?)",
                (vid, d.body["source_id"], vid + ".mp4", vid + ".mp4", "", now, now),
            )
        assign_videos(conn, cid, ["group-video"], parent_id=pid, append=True)
    root = directory(d.service, d.body["source_id"])["items"]
    assert {item["kind"] for item in root} == {"collection", "video"}
    assert [item["video_id"] for item in root if item["kind"] == "video"] == ["root-video"]
    nested = directory(d.service, d.body["source_id"], cid, pid)["items"]
    assert any(item.get("video_id") == "group-video" for item in nested)
    assert any(item["kind"] == "group" for item in nested)
    search = directory(d.service, d.body["source_id"], q="group")["items"]
    assert search[0]["location"] == "旅行"
    plan = d.service.prepare("admin", dict(d.body, directory="", collection_id=cid, collection_parent_id=pid))
    assert "旅行" not in plan["target_key"]
    import json

    with d.services.db.read() as conn:
        saved = conn.execute("SELECT payload_json FROM direct_transfer_records WHERE id=?", (plan["id"],)).fetchone()
    assert json.loads(saved["payload_json"])["destination"] == {"collection_id": cid, "parent_id": pid}


def test_duplicate_still_adds_to_chosen_collection(direct, monkeypatch):
    from imagefind.collections import assign_videos, create_collection
    from imagefind.database import utcnow
    from imagefind.transfer_catalog import directory

    d = direct
    with d.services.db.transaction() as conn:
        now = utcnow()
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,"
            "fingerprint,status,created_at,updated_at) VALUES('dup',?,'existing.mp4',"
            "'existing.mp4','',12,'fp','pending',?,?)",
            (d.body["source_id"], now, now),
        )
        old = create_collection(conn, "旧合集")
        new = create_collection(conn, "新合集")
        assign_videos(conn, old, ["dup"], append=True)
    monkeypatch.setattr(
        d.service, "duplicate", lambda *args: {"target_key": "existing.mp4", "hash_origin": "server_verified"}
    )
    assert d.service.prepare("admin", dict(d.body, collection_id=new))["status"] == "deduplicated"
    with d.services.db.read() as conn:
        assert conn.execute("SELECT count(*) AS n FROM collection_videos WHERE video_id='dup'").fetchone()["n"] == 2
    assert not [item for item in directory(d.service, d.body["source_id"])["items"] if item["kind"] == "video"]


def test_task_destination_recovery_preserves_physical_file(direct):
    from imagefind.collections import create_collection, create_group
    from imagefind.database import utcnow

    d = direct
    with d.services.db.transaction() as conn:
        cid = create_collection(conn, "旅行")
        group = create_group(conn, cid, "海边")
    plan = d.service.prepare("admin", dict(d.body, collection_id=cid, collection_parent_id=group))
    with d.services.db.transaction() as conn:
        now = utcnow()
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,"
            "fingerprint,status,created_at,updated_at) VALUES('new',?,?,'video.mp4','',"
            "12,'fp','pending',?,?)",
            (d.body["source_id"], plan["target_key"], now, now),
        )
        conn.execute("DELETE FROM collection_items WHERE id=?", (group,))
    receipt = d.service.complete(plan["id"], "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})
    assert receipt["organization_status"] == "needs_destination"
    repaired = d.service.set_destination(plan["id"], "admin", {"collection_id": cid, "parent_id": None})
    assert repaired["organization_status"] == "completed"
    assert repaired["physical_key"] == plan["physical_key"]
    assert repaired["target_key"] == plan["target_key"]


def test_registration_status_does_not_restore_old_collection(direct):
    from imagefind.collections import assign_videos, create_collection, create_group
    from imagefind.database import utcnow
    from imagefind.transfer_catalog import apply_registration_destination

    d = direct
    with d.services.db.transaction() as conn:
        collection = create_collection(conn, "旅行")
        group = create_group(conn, collection, "原分组")
        next_group = create_group(conn, collection, "新分组")
    reservation = d.service.prepare("admin", dict(d.body, collection_id=collection, collection_parent_id=group))
    registration = reservation["id"]
    receipt = d.service.complete(registration, "admin", {"cloud_file_id": "file", "ciphertext_sha256": "a" * 64})
    assert receipt["organization_status"] == "pending"
    d.service.set_destination(registration, "admin", {"collection_id": collection, "parent_id": next_group})
    with d.services.db.transaction() as conn:
        now = utcnow()
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,size_bytes,fingerprint,status,"
            "created_at,updated_at) VALUES('new',?,?,'video.mp4','',12,'fp','pending',?,?)",
            (d.body["source_id"], reservation["target_key"], now, now),
        )
        apply_registration_destination(conn, registration, "new")
        assert conn.execute(
            "SELECT parent_id FROM collection_items WHERE video_id='new'"
        ).fetchone()["parent_id"] == next_group
        assign_videos(conn, collection, ["new"], parent_id=group, append=True, move_existing=True)
    assert d.service.status(registration, "admin")["organization_status"] == "completed"
    d.service.ensure_scan(registration, "admin", legacy=True)
    with d.services.db.read() as conn:
        assert conn.execute(
            "SELECT parent_id FROM collection_items WHERE video_id='new'"
        ).fetchone()["parent_id"] == group


def test_download_proxy_api_applies_to_links_and_torrents(direct, monkeypatch):
    d = direct
    d.services.storage.set_writable(d.body["source_id"], True)
    monkeypatch.setattr(d.services.downloads, "runtime", lambda: {"available": True, "running": False})
    monkeypatch.setattr(d.services.downloads, "_check_capacity", lambda: None)

    async def run():
        async with httpx.AsyncClient(
            transport=httpx.ASGITransport(app=d.app), base_url="http://test", headers=d.headers
        ) as client:
            response = await client.patch(
                "/api/v1/downloads/proxy",
                json={"enabled": True, "url": "http://proxy.test:8080", "password": "global-secret"},
            )
            assert response.status_code == 200
            assert response.json()["has_password"]
            assert "global-secret" not in response.text
            task = await client.post(
                "/api/v1/downloads", json={"url": "https://example.test/video.mp4", "source_id": d.body["source_id"]}
            )
            assert task.status_code == 202, task.text
            tid = task.json()["id"]
            assert d.services.downloads.proxy.options(tid)["all-proxy-passwd"] == "global-secret"
            response = await client.patch(f"/api/v1/downloads/{tid}/proxy", json={"mode": "direct"})
            assert response.status_code == 200
            assert d.services.downloads.proxy.options(tid)["all-proxy"] == ""
            torrent = await client.post(
                "/api/v1/downloads/torrent",
                data={
                    "source_id": d.body["source_id"],
                    "proxy": '{"mode":"custom","url":"http://task.test:3128","password":"task-secret"}',
                },
                files={"file": ("test.torrent", b"d4:infod4:name4:testee", "application/x-bittorrent")},
            )
            assert torrent.status_code == 202
            assert "task-secret" not in torrent.text
            assert d.services.downloads.proxy.options(torrent.json()["id"])["all-proxy"] == "http://task.test:3128"

    asyncio.run(run())
