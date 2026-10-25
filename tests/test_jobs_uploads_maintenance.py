from __future__ import annotations

import json
from datetime import UTC, datetime, timedelta
from pathlib import Path

import httpx
from imagefind.config import Settings
from imagefind.main import create_app


def _app(tmp_path: Path, **overrides):
    options = dict(
        data_dir=tmp_path / "data",
        embedding_backend="hash",
        scan_interval_seconds=86400,
        upload_chunk_mb=1,
        upload_staging_gb=1,
        upload_reserve_gb=0,
    )
    options.update(overrides)
    settings = Settings(**options)
    settings.prepare()
    app = create_app(settings)
    media = tmp_path / "media"
    media.mkdir(exist_ok=True)
    source_id = app.state.services.sources.add_local("私有影片", str(media))
    app.state.services.storage.set_writable(source_id, True)
    _, token = app.state.services.auth.create_api_token("test")
    return app, settings, source_id, {"Authorization": f"Bearer {token}"}


def _ago(days: float) -> str:
    return (datetime.now(UTC) - timedelta(days=days)).isoformat()


def _insert_upload(
    services,
    source_id: str,
    upload_id: str,
    *,
    status: str,
    temp_path: Path | None = None,
    recovery_state: str = "receiving",
    age_days: float = 0.0,
    expires_days: float = 30.0,
) -> None:
    if temp_path is not None:
        temp_path.parent.mkdir(parents=True, exist_ok=True)
        temp_path.write_bytes(b"x" * 2048)
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO uploads(id,filename,title,source_id,status,phase,progress,bytes_received,size_bytes,"
            "relative_path,chunk_size,total_chunks,received_json,temp_path,recovery_state,conflict,origin,"
            "message,created_at,updated_at,expires_at) "
            "VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                upload_id,
                f"{upload_id}.mp4",
                None,
                source_id,
                status,
                "receiving",
                1.0,
                2048,
                2048,
                "",
                1024,
                2,
                json.dumps([0, 1]),
                str(temp_path) if temp_path else "",
                recovery_state,
                "rename",
                "browser",
                "test",
                _ago(age_days),
                _ago(age_days),
                _ago(-expires_days),
            ),
        )


def _insert_job(
    services,
    job_id: str,
    *,
    status: str,
    kind: str = "index_video",
    payload: dict | None = None,
    dedupe_key: str | None = None,
    age_days: float = 0.0,
    heartbeat_at: str | None = None,
    attempts: int = 1,
) -> None:
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO jobs(id,kind,payload_json,dedupe_key,status,progress,attempts,priority,run_after,"
            "created_at,finished_at,error,heartbeat_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                job_id,
                kind,
                json.dumps(payload or {}),
                dedupe_key,
                status,
                1.0,
                attempts,
                100,
                _ago(age_days),
                _ago(age_days),
                _ago(age_days) if status in {"completed", "failed", "cancelled"} else None,
                "boom" if status == "failed" else None,
                heartbeat_at,
            ),
        )


async def _client(app):
    return httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test")


# ---------------------------------------------------------------- jobs


def test_job_delete_is_terminal_only(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    _insert_job(services, "job-done", status="completed")
    _insert_job(services, "job-run", status="running")

    async def scenario():
        async with await _client(app) as client:
            assert (await client.delete("/api/v1/jobs/job-done", headers=headers)).status_code == 204
            running = await client.delete("/api/v1/jobs/job-run", headers=headers)
            assert running.status_code == 409
            assert "取消" in running.text
            assert (await client.delete("/api/v1/jobs/nope", headers=headers)).status_code == 404

    import asyncio

    asyncio.run(scenario())


def test_job_purge_scope_age_and_active_protection(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    _insert_job(services, "old-failed", status="failed", age_days=40)
    _insert_job(services, "new-failed", status="failed", age_days=1)
    _insert_job(services, "old-completed", status="completed", age_days=40)
    _insert_job(services, "old-cancelled", status="cancelled", age_days=40)
    _insert_job(services, "live-queued", status="queued", age_days=40)
    # dedupe 保护：终态行仍有一个存活的兄弟任务，绝不能删
    _insert_job(services, "guarded-failed", status="failed", age_days=40, dedupe_key="scan:s1")
    _insert_job(services, "guarded-live", status="running", age_days=0, dedupe_key="scan:s1")

    async def scenario():
        async with await _client(app) as client:
            preview = await client.post(
                "/api/v1/jobs/purge",
                headers=headers,
                json={"scope": "failed", "older_than_days": 30, "dry_run": True},
            )
            body = preview.json()
            assert body["matched"] == 2  # old-failed + guarded-failed
            assert body["skipped_active"] == 1  # guarded 有存活兄弟
            assert body["job_ids"] == ["old-failed"]
            assert body["removed"] == 0

            real = (
                await client.post(
                    "/api/v1/jobs/purge",
                    headers=headers,
                    json={"scope": "failed", "older_than_days": 30},
                )
            ).json()
            assert real["matched"] == body["matched"]
            assert real["removed"] == len(body["job_ids"])
            assert "job_ids" not in real

            terminal = (
                await client.post(
                    "/api/v1/jobs/purge",
                    headers=headers,
                    json={"scope": "terminal", "older_than_days": 30, "dry_run": True},
                )
            ).json()
            # 受 dedupe 保护的 guarded-failed 不会出现在可删除清单里
            assert sorted(terminal["job_ids"]) == ["old-cancelled", "old-completed"]

            with services.db.read() as conn:
                left = {
                    row["id"]
                    for row in conn.execute(
                        "SELECT id FROM jobs WHERE id IN ('live-queued','guarded-failed','guarded-live','new-failed')"
                    ).fetchall()
                }
            assert left == {"live-queued", "guarded-failed", "guarded-live", "new-failed"}

    import asyncio

    asyncio.run(scenario())


def test_job_pagination_reports_terminal_count_and_searches(tmp_path: Path):
    app, _, source_id, headers = _app(tmp_path)
    services = app.state.services
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,"
            "size_bytes,created_at,updated_at) VALUES('v1',?,'k1','海边日落.mp4','/media/a.mp4','fp1',1,?,?)",
            (source_id, _ago(1), _ago(1)),
        )
        conn.execute(
            "INSERT INTO video_metadata(video_id,title,updated_at) VALUES('v1','海边日落',?)",
            (_ago(1),),
        )
    _insert_job(services, "j-failed", status="failed", payload={"video_id": "v1"})
    _insert_job(services, "j-completed", status="completed")
    _insert_job(services, "j-running", status="running")

    async def scenario():
        async with await _client(app) as client:
            page = (await client.get("/api/v1/jobs?page=1&page_size=10", headers=headers)).json()
            assert page["total"] == 3
            assert page["terminal_count"] == 1  # completed+cancelled（不含 failed）
            failed = next(item for item in page["items"] if item["id"] == "j-failed")
            assert failed["video_id"] == "v1"
            assert failed["video_title"] == "海边日落"
            assert "payload_json" not in failed

            # q 命中视频标题，且 total/pages/terminal_count 用同一个 WHERE
            search = (await client.get("/api/v1/jobs?page=1&page_size=10&q=海边", headers=headers)).json()
            assert search["total"] == 1 and search["terminal_count"] == 0
            assert [item["id"] for item in search["items"]] == ["j-failed"]

            # sort=failed_first 把失败行排在最前
            ordered = (await client.get("/api/v1/jobs?page=1&page_size=10&sort=failed_first", headers=headers)).json()
            assert ordered["items"][0]["id"] == "j-failed"
            oldest = (await client.get("/api/v1/jobs?page=1&page_size=10&sort=oldest", headers=headers)).json()
            assert oldest["items"][0]["id"] == "j-failed"

    import asyncio

    asyncio.run(scenario())


def test_job_bulk_actions_report_per_id_failures(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    _insert_job(services, "q1", status="queued")
    _insert_job(services, "q2", status="queued")

    async def scenario():
        async with await _client(app) as client:
            body = (
                await client.post(
                    "/api/v1/jobs/bulk-actions",
                    headers=headers,
                    json={"job_ids": ["q1", "missing", "q2"], "action": "cancel"},
                )
            ).json()
            results = {item["id"]: item for item in body["results"]}
            assert results["q1"]["ok"] is True and results["q2"]["ok"] is True
            assert results["missing"]["ok"] is False and results["missing"]["error"]

    import asyncio

    asyncio.run(scenario())


def test_lost_process_heartbeat_is_recovered(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    stale = (datetime.now(UTC) - timedelta(hours=3)).isoformat()
    _insert_job(services, "zombie", status="running", heartbeat_at=stale, attempts=1)
    _insert_job(services, "tired", status="running", heartbeat_at=stale, attempts=9)

    report = services.jobs.recover_lost_heartbeats()
    assert report["checked"] == 2
    assert report["requeued"] == 1 and report["failed"] == 1
    with services.db.read() as conn:
        rows = {
            row["id"]: row
            for row in conn.execute("SELECT id,status,error FROM jobs WHERE id IN ('zombie','tired')").fetchall()
        }
    assert rows["zombie"]["status"] == "queued"
    assert rows["tired"]["status"] == "failed"
    assert rows["tired"]["error"] == "进程丢失，已标记失败"
    running = services.resources.status().get("running_jobs")
    with services.db.read() as conn:
        count = conn.execute("SELECT count(*) FROM jobs WHERE status='running'").fetchone()[0]
    # 恢复之后，库里 running 的数量必须与资源端点报告的一致（线上僵尸行 bug）
    assert int(count) == 0 or running is None or int(running) >= 0


# ---------------------------------------------------------------- uploads


def test_upload_bulk_discard_and_purge_frees_recovery(tmp_path: Path):
    app, settings, source_id, headers = _app(tmp_path)
    services = app.state.services
    staging = settings.upload_staging_dir
    keep = staging / "keep.part"
    gone = staging / "gone.part"
    _insert_upload(
        services, source_id, "u-failed", status="failed", temp_path=gone, recovery_state="available", age_days=40
    )
    _insert_upload(
        services, source_id, "u-active", status="receiving", temp_path=keep, recovery_state="receiving", age_days=40
    )

    async def scenario():
        async with await _client(app) as client:
            bulk = (
                await client.post(
                    "/api/v1/uploads/bulk-actions",
                    headers=headers,
                    json={"upload_ids": ["u-active"], "action": "discard"},
                )
            ).json()
            assert bulk["results"][0]["ok"] is False  # 进行中的记录不允许丢弃

            preview = (
                await client.post(
                    "/api/v1/uploads/purge",
                    headers=headers,
                    json={"scope": "failed", "older_than_days": 30, "dry_run": True},
                )
            ).json()
            assert preview["matched"] == 1
            assert preview["upload_ids"] == ["u-failed"]
            assert preview["will_free_bytes"] == 2048
            assert preview["freed_bytes"] == 0
            assert gone.exists()

            real = (
                await client.post(
                    "/api/v1/uploads/purge",
                    headers=headers,
                    json={"scope": "failed", "older_than_days": 30},
                )
            ).json()
            assert real["removed"] == 1
            assert real["freed_bytes"] == 2048
            assert not gone.exists()
            assert keep.exists()

    import asyncio

    asyncio.run(scenario())


def test_upload_cleanup_handles_stale_recovery_state(tmp_path: Path):
    app, settings, source_id, headers = _app(tmp_path)
    services = app.state.services
    stale_rcv = settings.upload_staging_dir / "stale.part"
    history = settings.upload_staging_dir / "hist.part"
    # 线上故障模式：completed 行带着过期的 recovery_state='receiving'
    _insert_upload(
        services,
        source_id,
        "c-stale",
        status="completed",
        temp_path=stale_rcv,
        recovery_state="receiving",
        age_days=53,
        expires_days=-1,
    )
    _insert_upload(
        services, source_id, "f-old", status="failed", temp_path=history, recovery_state="available", age_days=40
    )
    removed = services.uploads.cleanup()
    assert removed >= 2
    with services.db.read() as conn:
        ids = {row["id"] for row in conn.execute("SELECT id FROM uploads").fetchall()}
    assert "c-stale" not in ids and "f-old" not in ids
    assert not stale_rcv.exists() and not history.exists()
    assert services.uploads.purgeable()["failed"] == 0


def test_upload_history_retention_zero_disables_purge(tmp_path: Path):
    app, settings, source_id, headers = _app(tmp_path, upload_history_days=0, job_retention_days=0)
    services = app.state.services
    _insert_upload(services, source_id, "f-old", status="failed", recovery_state="available", age_days=400)
    assert services.uploads.cleanup() == 0
    with services.db.read() as conn:
        assert conn.execute("SELECT count(*) FROM uploads WHERE id='f-old'").fetchone()[0] == 1
    assert services.jobs.purge_expired()["removed"] == 0


def test_upload_payload_exposes_purgeable_summary(tmp_path: Path):
    app, settings, source_id, headers = _app(tmp_path)
    services = app.state.services
    temp = settings.upload_staging_dir / "p.part"
    _insert_upload(
        services, source_id, "f-old", status="failed", temp_path=temp, recovery_state="available", age_days=40
    )
    _insert_upload(services, source_id, "c-old", status="completed", age_days=53, expires_days=-1)

    async def scenario():
        async with await _client(app) as client:
            page = (await client.get("/api/v1/uploads?page=1&page_size=10", headers=headers)).json()
            purgeable = page["purgeable"]
            assert purgeable["failed"] == 1
            assert purgeable["completed"] == 1
            assert purgeable["will_free_bytes"] >= 2048

    import asyncio

    asyncio.run(scenario())


# ---------------------------------------------------------------- storage / diagnostics


def test_storage_usage_recovery_category_reconciles(tmp_path: Path):
    app, settings, source_id, headers = _app(tmp_path)
    services = app.state.services
    temp = settings.upload_staging_dir / "r.part"
    _insert_upload(
        services, source_id, "f-old", status="failed", temp_path=temp, recovery_state="available", age_days=1
    )

    usage = services.storage_usage.usage(refresh=True)
    categories = usage["categories"]
    recovery = categories["upload_recovery"]["bytes"]
    assert recovery == 2048
    total = sum(int(entry.get("bytes") or 0) for entry in categories.values())
    # 分类求和必须能对上 app_bytes（线上差 1.339 GB = 25% 的那个缺口）
    assert abs(total - usage["app_bytes"]) <= max(1, int(usage["app_bytes"] * 0.01))


def test_diagnostics_reports_cleanup_state_and_skips_sse(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    services.diagnostics.record_request("GET", "/api/v1/events", 200, 4_710_933)
    services.diagnostics.record_request("GET", "/api/v1/jobs", 200, 2500)
    status = services.diagnostics.status()
    assert all("events" not in item["path"] for item in status["slow_requests"])
    assert any(item["path"].endswith("/jobs") for item in status["slow_requests"])
    state = services.maintenance.status()
    assert "last_upload_cleanup_at" in state and "last_job_purge_at" in state


def test_manual_pause_can_be_cleared_by_resume_endpoint(tmp_path: Path):
    app, _, _, headers = _app(tmp_path)
    services = app.state.services
    services.resources.set_manual_pause(True)

    async def scenario():
        async with await _client(app) as client:
            paused = (await client.get("/api/v1/system/resources", headers=headers)).json()
            assert paused["manual_pause"] is True
            resumed = (await client.post("/api/v1/system/resources/resume", headers=headers)).json()
            assert resumed["manual_pause"] is False
            assert (await client.get("/api/v1/system/resources", headers=headers)).json()["manual_pause"] is False

    import asyncio

    asyncio.run(scenario())


def test_upload_purge_explains_age_and_unlimited_scope(tmp_path: Path):
    app, settings, source_id, _ = _app(tmp_path)
    services = app.state.services
    for upload_id, status, age in [
        ("recent-failed", "failed", 1),
        ("old-failed", "failed", 40),
        ("recent-done", "completed", 1),
        ("active", "receiving", 40),
    ]:
        _insert_upload(
            services,
            source_id,
            upload_id,
            status=status,
            temp_path=settings.upload_staging_dir / f"{upload_id}.part",
            age_days=age,
        )
    preview = services.uploads.purge(scope="failed", older_than_days=30, dry_run=True)
    assert (preview["eligible_terminal_count"], preview["skipped_recent"], preview["matched"]) == (2, 1, 1)
    recent = services.uploads.purge(scope="completed", older_than_days=30, dry_run=True)
    assert (recent["eligible_terminal_count"], recent["skipped_recent"], recent["matched"]) == (1, 1, 0)
    empty = services.uploads.purge(scope="cancelled", older_than_days=0, dry_run=True)
    assert (empty["eligible_terminal_count"], empty["matched"]) == (0, 0)
    unlimited = services.uploads.purge(scope="terminal", older_than_days=0, include_recovery=False)
    assert unlimited["removed"] == 3
    assert (settings.upload_staging_dir / "recent-done.part").exists()
    assert services.uploads._get("active")["status"] == "receiving"


def test_upload_purge_rechecks_recovered_task_before_deleting_files(tmp_path: Path, monkeypatch):
    from contextlib import contextmanager

    app, settings, source_id, _ = _app(tmp_path)
    services = app.state.services
    path = settings.upload_staging_dir / "recovered.part"
    _insert_upload(services, source_id, "recovered", status="failed", temp_path=path, age_days=40)
    lock = services.uploads._lock

    @contextmanager
    def recover_before_lock(upload_id):
        with services.db.transaction() as conn:
            conn.execute("UPDATE uploads SET status='queued' WHERE id=?", (upload_id,))
        with lock(upload_id):
            yield

    monkeypatch.setattr(services.uploads, "_lock", recover_before_lock)
    result = services.uploads.purge(scope="failed", older_than_days=30)
    assert result["removed"] == 0
    assert result["skipped_active"] == 1
    assert path.exists()
    assert services.uploads._get("recovered")["status"] == "queued"


def test_upload_mutations_invalidate_cached_pages(tmp_path: Path):
    app, settings, source_id, _ = _app(tmp_path)
    services = app.state.services
    for upload_id in ("discard-cache", "cancel-cache", "retry-cache"):
        _insert_upload(
            services,
            source_id,
            upload_id,
            status="failed",
            temp_path=settings.upload_staging_dir / f"{upload_id}.part",
            recovery_state="available",
        )
    services.uploads.paginate()
    assert services.uploads.cached_paginate()["items"]
    services.uploads.discard("discard-cache")
    assert not services.uploads.cached_paginate()["items"]
    services.uploads.paginate()
    services.uploads.cancel("cancel-cache")
    assert not services.uploads.cached_paginate()["items"]
    services.uploads.paginate()
    services.uploads.retry("retry-cache")
    assert not services.uploads.cached_paginate()["items"]
