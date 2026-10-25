from __future__ import annotations

import hashlib
from pathlib import Path

import pytest
from imagefind.jobs import JobRetry
from imagefind.main import create_app
from test_uploads_and_storage import _app


def _existing(app, media, source_id, payload=b"same-content"):
    target = media / "old" / "original.mp4"
    target.parent.mkdir()
    target.write_bytes(payload)
    services = app.state.services
    services.scanner.refresh_path("test-refresh", source_id, "old/original.mp4")
    with services.db.transaction() as conn:
        conn.execute(
            "UPDATE videos SET content_sha256=?,content_fingerprint=fingerprint WHERE source_id=?",
            (hashlib.sha256(payload).hexdigest(), source_id),
        )
        return conn.execute("SELECT id FROM videos WHERE source_id=?", (source_id,)).fetchone()["id"]


def test_preflight_duplicate_renamed_other_folder_without_staging(tmp_path):
    app, media, source_id, _ = _app(tmp_path)
    video_id = _existing(app, media, source_id)
    services = app.state.services
    digest = hashlib.sha256(b"same-content").hexdigest()
    task = services.uploads.create(
        source_id, "new-folder", "renamed.mp4", 12, content_sha256=digest, client_task_id="first-client"
    )
    assert task["deduplicated"] and task["status"] == "completed"
    assert task["video_id"] == video_id
    assert task["existing_path"] == "old/original.mp4"
    assert not list(services.settings.upload_staging_dir.glob("*.part"))
    assert (
        services.uploads.create(
            source_id, "new-folder", "renamed.mp4", 12, content_sha256=digest, client_task_id="first-client"
        )["id"]
        == task["id"]
    )


def test_stale_object_and_other_source_do_not_skip(tmp_path):
    app, media, source_id, _ = _app(tmp_path)
    _existing(app, media, source_id)
    services = app.state.services
    digest = hashlib.sha256(b"same-content").hexdigest()
    (media / "old/original.mp4").write_bytes(b"changed-data")
    task = services.uploads.create(source_id, "new", "original.mp4", 12, content_sha256=digest)
    assert not task["deduplicated"] and task["status"] == "receiving"
    other = tmp_path / "other"
    other.mkdir()
    second = services.sources.add_local("second", str(other))
    services.storage.set_writable(second, True)
    assert services.uploads.create(second, "", "original.mp4", 12, content_sha256=digest)["status"] == "receiving"


def test_create_and_complete_idempotent_and_conflicting_identifier(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    uploads = app.state.services.uploads
    first = uploads.create(source_id, "", "x.mp4", 4, client_task_id="response-lost")
    assert uploads.create(source_id, "", "x.mp4", 4, client_task_id="response-lost")["id"] == first["id"]
    with pytest.raises(ValueError, match="不同文件"):
        uploads.create(source_id, "", "y.mp4", 4, client_task_id="response-lost")
    uploads.receive_chunk(first["id"], 0, b"data")
    completed = uploads.complete(first["id"])
    assert uploads.complete(first["id"])["job_id"] == completed["job_id"]


def test_same_content_claim_waits_until_first_catalogued(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    first = services.uploads.create(source_id, "", "a.mp4", 4)
    second = services.uploads.create(source_id, "", "b.mp4", 4)
    for task in (first, second):
        services.uploads.receive_chunk(task["id"], 0, b"data")
    job_a = services.uploads.complete(first["id"])["job_id"]
    job_b = services.uploads.complete(second["id"])["job_id"]
    services.uploads.transfer(job_a, first["id"])
    with pytest.raises(JobRetry, match="相同内容"):
        services.uploads.transfer(job_b, second["id"])
    services.scanner.refresh_path("refresh", source_id, services.uploads._get(first["id"])["target_key"], first["id"])
    services.uploads.transfer(job_b, second["id"])
    assert services.uploads.get_public(second["id"])["deduplicated"]
    with services.db.read() as conn:
        assert conn.execute("SELECT count(*) FROM videos WHERE source_id=?", (source_id,)).fetchone()[0] == 1


def test_selected_categories_migrate_resume_cleanup(tmp_path, monkeypatch):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    services.settings.resource_disk_reserve_gb = 0
    old_preview = services.settings.preview_dir
    original = services.settings.thumbnails_dir / "test.webp"
    original.write_bytes(b"thumbnail")
    failed = services.uploads.create(source_id, "", "failed.mp4", 4)
    services.uploads.receive_chunk(failed["id"], 0, b"data")
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed' WHERE id=?", (failed["id"],))
    active = services.uploads.create(source_id, "", "active.mp4", 4)
    manager = services.storage_locations
    target = tmp_path / "new-data"
    manager.start(str(target), ["thumbnails", "upload_recovery"])
    manager.thread.join(20)
    record = manager.status()["migration"]
    assert record["status"] == "completed", record
    assert services.settings.preview_dir == old_preview
    assert original.exists()
    assert (target / "thumbnails/test.webp").read_bytes() == b"thumbnail"
    assert Path(services.uploads._get(failed["id"])["temp_path"]).is_relative_to(target)
    assert Path(services.uploads._get(active["id"])["temp_path"]).is_relative_to(services.settings.upload_staging_dir)
    restarted = create_app(services.settings).state.services
    assert restarted.settings.thumbnails_dir == target / "thumbnails"
    manager.cleanup()
    assert not original.exists()


def test_copy_failure_retains_old_paths_and_retry(tmp_path, monkeypatch):
    app, _, _, _ = _app(tmp_path)
    services = app.state.services
    services.settings.resource_disk_reserve_gb = 0
    old = services.settings.thumbnails_dir
    (old / "a.webp").write_bytes(b"a")
    (old / "b.webp").write_bytes(b"b")
    from imagefind import storage_locations as module

    original_copy = module.shutil.copy2

    def interrupted(source, destination):
        if Path(source).name == "b.webp":
            raise OSError("simulated power interruption")
        return original_copy(source, destination)

    monkeypatch.setattr(module.shutil, "copy2", interrupted)
    manager = services.storage_locations
    manager.start(str(tmp_path / "target"), ["thumbnails"])
    manager.thread.join(20)
    assert manager.status()["migration"]["status"] == "failed"
    assert services.settings.thumbnails_dir == old
    monkeypatch.setattr(module.shutil, "copy2", original_copy)
    manager.start(str(tmp_path / "target"), ["thumbnails"], retry=True)
    manager.thread.join(20)
    assert manager.status()["migration"]["status"] == "completed"


def test_migration_rejects_media_overlap_and_nonempty_destination(tmp_path):
    app, media, _, _ = _app(tmp_path)
    manager = app.state.services.storage_locations
    with pytest.raises(ValueError, match="重叠"):
        manager.start(str(media), ["models"])
    target = tmp_path / "target/thumbnails"
    target.mkdir(parents=True)
    (target / "unknown.webp").write_bytes(b"keep")
    with pytest.raises(ValueError, match="非空"):
        manager.start(str(target.parent), ["thumbnails"])
    assert (target / "unknown.webp").read_bytes() == b"keep"


def test_old_hash_backfill_and_pause(tmp_path):
    app, media, source_id, _ = _app(tmp_path)
    services = app.state.services
    _existing(app, media, source_id)
    with services.db.transaction() as conn:
        conn.execute("UPDATE videos SET content_sha256=NULL,content_fingerprint=NULL")
    job_id = services.jobs.enqueue("hash_media", {})
    services.content_hashes.action("pause")
    with pytest.raises(JobRetry, match="暂停"):
        services.content_hashes._run(job_id)
    services.content_hashes.action("resume")
    services.content_hashes._run(job_id)
    assert services.content_hashes.status()["verified"] == 1


def test_dedup_keeps_title_and_appends_collection_membership(tmp_path):
    from imagefind.collections import assign_videos, create_collection

    app, media, source_id, _ = _app(tmp_path)
    services = app.state.services
    video_id = _existing(app, media, source_id)
    with services.db.transaction() as conn:
        old = create_collection(conn, "Existing")
        new = create_collection(conn, "New")
        assign_videos(conn, old, [video_id])
        conn.execute(
            "INSERT INTO video_metadata(video_id,title,updated_at) VALUES(?, 'Original title', 'now') ON "
            "CONFLICT(video_id) DO UPDATE SET title='Original title'",
            (video_id,),
        )
    for key in ("one", "two"):
        services.uploads.create(
            source_id,
            "new",
            "renamed.mp4",
            12,
            title="Replacement",
            collection_id=new,
            content_sha256=hashlib.sha256(b"same-content").hexdigest(),
            client_task_id=key,
        )
    with services.db.read() as conn:
        assert {
            r["collection_id"]
            for r in conn.execute("SELECT collection_id FROM collection_videos WHERE video_id=?", (video_id,))
        } == {old, new}
        assert (
            conn.execute("SELECT title FROM video_metadata WHERE video_id=?", (video_id,)).fetchone()["title"]
            == "Original title"
        )
        assert conn.execute("SELECT count(*) FROM collection_items WHERE video_id=?", (video_id,)).fetchone()[0] == 2
    with services.db.transaction() as conn:
        assign_videos(conn, old, [video_id])
        assert conn.execute("SELECT count(*) FROM collection_items WHERE video_id=?", (video_id,)).fetchone()[0] == 1


def test_space_failure_and_restart_recover_without_switch(tmp_path, monkeypatch):
    from collections import namedtuple

    from imagefind import storage_locations as module

    app, _, _, _ = _app(tmp_path)
    services = app.state.services
    old = services.settings.thumbnails_dir
    (old / "image.webp").write_bytes(b"thumbnail")
    disk = namedtuple("Disk", "total used free")
    monkeypatch.setattr(module.shutil, "disk_usage", lambda path: disk(100, 100, 0))
    manager = services.storage_locations
    manager.start(str(tmp_path / "target"), ["thumbnails"])
    manager.thread.join(20)
    assert manager.status()["migration"]["status"] == "failed"
    assert services.settings.thumbnails_dir == old
    journal = services.db.setting("storage_migration")
    journal["status"] = "copying"
    services.db.set_setting("storage_migration", journal)
    restarted = create_app(services.settings).state.services
    assert restarted.storage_locations.status()["migration"]["status"] == "failed"
    assert restarted.settings.thumbnails_dir == old


def test_recovery_usage_counts_external_copy_once(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    task = services.uploads.create(source_id, "", "bad.mp4", 4)
    services.uploads.receive_chunk(task["id"], 0, b"data")
    native_root = tmp_path / "native-staging"
    native_root.mkdir()
    copy = native_root / "copy.mp4"
    copy.write_bytes(b"data")
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed',external_local_path=? WHERE id=?", (str(copy), task["id"]))
    usage = services.storage_usage.usage(refresh=True)
    assert usage["categories"]["upload_recovery"]["bytes"] == 8
    assert sum(category["bytes"] for category in usage["categories"].values()) == usage["app_bytes"]


def test_shared_upload_file_unselected_owner_stays_at_old_location(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    services.settings.resource_disk_reserve_gb = 0
    failed = services.uploads.create(source_id, "", "failed.mp4", 4)
    active = services.uploads.create(source_id, "", "active.mp4", 4)
    services.uploads.receive_chunk(failed["id"], 0, b"data")
    old = services.uploads._get(failed["id"])["temp_path"]
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed' WHERE id=?", (failed["id"],))
        conn.execute("UPDATE uploads SET temp_path=? WHERE id=?", (old, active["id"]))
    manager = services.storage_locations
    manager.start(str(tmp_path / "relocated"), ["upload_recovery"])
    manager.thread.join(20)
    assert manager.status()["migration"]["status"] == "completed"
    assert services.uploads._get(active["id"])["temp_path"] == old
    assert services.uploads._get(failed["id"])["temp_path"] != old
    with pytest.raises(ValueError, match="仍被任务引用"):
        manager.cleanup()
    assert Path(old).is_file()
    assert not services.storage_gate.closed


def test_shared_physical_file_copied_once_when_both_categories_selected(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    services.settings.resource_disk_reserve_gb = 0
    failed = services.uploads.create(source_id, "", "failed.mp4", 4)
    active = services.uploads.create(source_id, "", "active.mp4", 4)
    services.uploads.receive_chunk(failed["id"], 0, b"data")
    old = services.uploads._get(failed["id"])["temp_path"]
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET status='failed' WHERE id=?", (failed["id"],))
        conn.execute("UPDATE uploads SET temp_path=? WHERE id=?", (old, active["id"]))
    manager = services.storage_locations
    manager.start(str(tmp_path / "relocated"), ["upload_recovery", "upload_staging"])
    manager.thread.join(20)
    assert manager.status()["migration"]["status"] == "completed"
    journal = services.db.setting("storage_migration")
    assert len([item for item in journal["files"] if item["source"] == old]) == 1
    assert services.uploads._get(active["id"])["temp_path"] == services.uploads._get(failed["id"])["temp_path"]


def test_migration_permissions_and_untrusted_upload_hash(tmp_path, monkeypatch):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    original = Path.write_bytes

    def denied(path, content):
        if path.name.startswith(".imagefind-probe"):
            raise PermissionError("target is read-only")
        return original(path, content)

    monkeypatch.setattr(Path, "write_bytes", denied)
    with pytest.raises(PermissionError):
        services.storage_locations.start(str(tmp_path / "target"), ["thumbnails"])
    assert not services.storage_gate.closed
    task = services.uploads.create(source_id, "", "wrong.mp4", 4, content_sha256="a" * 64)
    services.uploads.receive_chunk(task["id"], 0, b"data")
    job = services.uploads.complete(task["id"])["job_id"]
    with pytest.raises(ValueError):
        services.uploads.transfer(job, task["id"])
    assert services.uploads._get(task["id"])["status"] == "failed"
    assert not services.uploads._get(task["id"])["content_sha256_verified"]


def test_new_terminal_recovery_uses_configured_root_and_shared_alias(tmp_path):
    app, _, source_id, _ = _app(tmp_path)
    services = app.state.services
    services.settings.storage_paths["upload_recovery"] = str(tmp_path / "new-recovery")
    task = services.uploads.create(source_id, "", "cancelled.mp4", 4)
    services.uploads.receive_chunk(task["id"], 0, b"data")
    old = services.uploads._get(task["id"])["temp_path"]
    with services.db.transaction() as conn:
        conn.execute("UPDATE uploads SET external_local_path=? WHERE id=?", (old, task["id"]))
    services.uploads.cancel(task["id"])
    final = services.uploads._get(task["id"])
    assert final["temp_path"] == final["external_local_path"]
    assert Path(final["temp_path"]).is_relative_to(services.settings.upload_recovery_dir)
    assert Path(final["temp_path"]).read_bytes() == b"data"
    assert not Path(old).exists()
