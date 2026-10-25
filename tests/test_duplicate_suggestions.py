import random

from imagefind.duplicates import bands, compare_timelines, usable_hash


def frames(times, seed=1):
    rng = random.Random(seed)
    return [{"id": str(i), "time": time, "hash": rng.getrandbits(64)} for i, time in enumerate(times)]


def shifted(items, offset):
    return [
        {**item, "id": "copy-" + item["id"], "time": item["time"] + offset, "hash": item["hash"] ^ 3} for item in items
    ]


def test_transcoded_whole_video_and_corresponding_timeline():
    left = frames(range(0, 101000, 10000))
    result = compare_timelines(left, shifted(left, 1000), 110000, 111000)
    assert result["kind"] == "full"
    assert result["matched_frames"] == 11
    assert result["right_start_ms"] == 1000
    assert result["left_end_ms"] == 100000


def test_clip_inside_longer_video_is_overlap_not_whole_duplicate():
    clip = frames(range(0, 61000, 10000))
    result = compare_timelines(clip, shifted(clip, 120000), 65000, 600000)
    assert result["kind"] == "overlap"
    assert result["right_start_ms"] == 120000
    assert result["coverage_right"] < 0.2


def test_shared_intro_or_person_semantics_do_not_match_a_video():
    first, second = frames(range(0, 101000, 10000)), frames(range(0, 101000, 10000), 99)
    second[0]["hash"] = first[0]["hash"]
    assert compare_timelines(first, second, 110000, 110000) is None
    for frame in first + second:
        frame["vector"] = [1.0, 0.0, 0.0]
    assert compare_timelines(first, second, 110000, 110000, same_model=True) is None


def test_static_frames_reverse_order_and_short_evidence_are_rejected():
    timeline = frames(range(0, 61000, 10000))
    static = [{**f, "hash": 0x123456789ABCDEF0} for f in timeline]
    assert compare_timelines(static, static, 65000, 65000) is None
    backwards = [{**f, "time": 60000 - f["time"]} for f in timeline]
    assert compare_timelines(timeline, backwards, 65000, 65000) is None
    assert compare_timelines(timeline[:2], timeline[:2], 65000, 65000) is None


def test_informative_hashes_and_candidate_bands():
    assert usable_hash("0" * 16) is None
    assert usable_hash("f" * 16) is None
    assert usable_hash("bad") is None
    assert usable_hash(None) is None
    assert usable_hash("0123456789abcdef") is not None
    assert set(bands(0x123456789ABCDEF0)) & set(bands(0x123456789ABCDEF0 ^ 3))


def test_different_model_vectors_do_not_supply_visual_evidence():
    timeline = frames(range(0, 61000, 10000))
    other = [{**f, "hash": f["hash"] ^ 0x3FF, "vector": [1.0, 0.0]} for f in timeline]
    for f in timeline:
        f["vector"] = [1.0, 0.0]
    assert compare_timelines(timeline, other, 65000, 65000, same_model=False) is None
    assert compare_timelines(timeline, other, 65000, 65000, same_model=True) is not None


def test_manual_job_api_pagination_stale_ignore_and_no_deletion(tmp_path):
    import asyncio

    import httpx
    from imagefind.database import SCHEMA_VERSION, utcnow
    from test_uploads_and_storage import _app

    app, media, source, headers = _app(tmp_path)
    service = app.state.services
    service.resources.configure({"disk_reserve_gb": 0, "memory_reserve_mb": 1})
    ids = []
    for name in ["a.mp4", "b.mp4", "clip.mp4"]:
        (media / name).write_bytes(name.encode())
        service.scanner.refresh_path("scan", source, name)
    with service.db.transaction() as conn:
        videos = conn.execute("SELECT * FROM videos ORDER BY source_key").fetchall()
        for index, video in enumerate(videos):
            ids.append(video["id"])
            conn.execute(
                "UPDATE videos SET duration_ms=?,basic_fingerprint=fingerprint WHERE id=?",
                (110000 if index < 2 else 300000, video["id"]),
            )
            for frame in frames(range(0, 101000, 10000)):
                conn.execute(
                    "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
                    "thumbnail_path,perceptual_hash,created_at) VALUES(?,?,?,?,?,?,?,?)",
                    (
                        video["id"] + frame["id"],
                        video["id"],
                        frame["time"] + (120000 if index == 2 else 0),
                        frame["time"],
                        frame["time"] + 10000,
                        str(tmp_path / "unused.webp"),
                        f"{frame['hash']:016x}",
                        utcnow(),
                    ),
                )
        assert conn.execute("SELECT count(*) AS n FROM jobs WHERE kind='suggest_duplicates'").fetchone()["n"] == 0
        assert int(service.db.setting("schema_version")) == SCHEMA_VERSION

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert (await client.post("/api/v1/duplicate-suggestions/analyze")).status_code == 401
            first = await client.post("/api/v1/duplicate-suggestions/analyze", headers=headers)
            assert first.status_code == 202
            job = first.json()["job_id"]
            assert (await client.post("/api/v1/duplicate-suggestions/analyze", headers=headers)).json()["job_id"] == job
            claim = service.jobs._claim(lane="scan")
            assert claim[0] == job
            await service.jobs._execute_claimed(*claim)
            response = await client.get("/api/v1/duplicate-suggestions?limit=1", headers=headers)
            assert response.status_code == 200
            page = response.json()
            assert page["run"]["status"] == "completed", page["run"]
            assert len(page["items"]) == 1 and page["next_cursor"]
            all_items = (await client.get("/api/v1/duplicate-suggestions", headers=headers)).json()["items"]
            assert {"full", "overlap"} <= {item["kind"] for item in all_items}
            item = all_items[0]
            dismissed = await client.post(f"/api/v1/duplicate-suggestions/{item['id']}/dismiss", headers=headers)
            assert dismissed.status_code == 200
            assert dismissed.json() == {"status": "ignored"}
            ignored = (await client.get("/api/v1/duplicate-suggestions?status=ignored", headers=headers)).json()
            assert ignored["items"][0]["id"] == item["id"]
            other = next(v for v in all_items if v["id"] != item["id"])
            with service.db.transaction() as conn:
                conn.execute("UPDATE videos SET fingerprint='changed' WHERE id=?", (other["left"]["id"],))
            stale = (await client.get("/api/v1/duplicate-suggestions", headers=headers)).json()["items"]
            assert next(i for i in stale if i["id"] == other["id"])["stale"]
            refused = await client.delete(
                f"/api/v1/videos/{other['left']['id']}",
                headers=headers,
                params={"expected_fingerprint": other["left"]["fingerprint"]},
            )
            assert refused.status_code == 409
            assert len(list(media.glob("*.mp4"))) == 3
            with service.db.read() as conn:
                assert conn.execute("SELECT count(*) AS n FROM videos WHERE available=1").fetchone()["n"] == 3

    asyncio.run(scenario())
