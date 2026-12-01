import asyncio
import json
from pathlib import Path

import httpx
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app
from imagefind.vectors import pack_vector


def _seed_video(app, tmp_path: Path) -> str:
    now = utcnow()
    video_id = "tag-video"
    with app.state.services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            ("tag-source", "local", "标签测试库", json.dumps({"path": str(tmp_path)}), now, now),
        )
        conn.execute(
            "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,duration_ms,width,status,"
            "available,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
            (
                video_id,
                "tag-source",
                "ABC-123.mp4",
                "ABC-123.mp4",
                str(tmp_path / "ABC-123.mp4"),
                "tag-fingerprint",
                100_000,
                3840,
                "indexed",
                1,
                now,
                now,
            ),
        )
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,"
            "vector_blob,created_at) VALUES(?,?,?,?,?,?,?,?)",
            ("tag-frame", video_id, 20_000, 18_000, 24_000, str(tmp_path / "frame.webp"), pack_vector([1, 0]), now),
        )
    return video_id


def test_media_state_preserves_favorites_and_rejects_image_progress(tmp_path: Path):
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash", scan_interval_seconds=86400))
    video_id = _seed_video(app, tmp_path)
    service = app.state.services
    _, token = service.auth.create_api_token("state-regression")
    headers = {"Authorization": f"Bearer {token}"}

    service.jobs.enqueue("index_video", {"video_id": video_id})

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            endpoint = f"/api/v1/videos/{video_id}/state"
            favorite = await client.patch(endpoint, headers=headers, json={"favorited": True})
            assert favorite.status_code == 200
            assert favorite.json()["favorited"] is True
            progress = await client.patch(endpoint, headers=headers, json={"progress_ms": 25_000})
            assert progress.status_code == 200
            assert progress.json()["progress_ms"] == 25_000
            assert progress.json()["favorited"] is True
            activity = await client.get("/api/v1/activity", headers=headers)
            assert activity.status_code == 200
            assert any(row.get("video_title") == "ABC-123.mp4" for row in activity.json()["items"])
            with service.db.transaction() as conn:
                conn.execute("UPDATE videos SET media_type='image' WHERE id=?", (video_id,))
            image_favorite = await client.patch(endpoint, headers=headers, json={"favorited": False})
            assert image_favorite.status_code == 200
            assert image_favorite.json()["favorited"] is False
            for payload in ({"progress_ms": 1000}, {"completed": True}):
                rejected = await client.patch(endpoint, headers=headers, json=payload)
                assert rejected.status_code == 422
            with service.db.read() as conn:
                state = conn.execute("SELECT progress_ms,completed,favorited FROM video_state WHERE video_id=?", (video_id,)).fetchone()
            assert state["progress_ms"] == 25_000
            assert not state["completed"] and not state["favorited"]
            home = await client.get("/api/v1/home", headers=headers)
            assert home.status_code == 200
            assert home.json()["video_count"] == 0
            assert home.json()["recent"]["total"] == 0
            assert home.json()["recent"]["items"] == []
            feed = await client.get("/api/v1/home/feed", headers=headers)
            assert feed.status_code == 200 and feed.json()["items"] == []

    asyncio.run(scenario())


def test_tag_groups_suggestions_state_and_preferences(tmp_path: Path):
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash", scan_interval_seconds=86400))
    service = app.state.services
    video_id = _seed_video(app, tmp_path)
    service.vectors.upsert("frames", "tag-frame", [1, 0], {"video_id": video_id})
    _, token = service.auth.create_api_token("test")
    headers = {"Authorization": f"Bearer {token}"}

    async def scenario():
        transport = httpx.ASGITransport(app=app)
        async with httpx.AsyncClient(transport=transport, base_url="http://test") as client:
            group = await client.post(
                "/api/v1/tag-groups",
                headers=headers,
                json={"name": "类型", "selection_mode": "single"},
            )
            assert group.status_code == 201
            group_id = group.json()["id"]

            tag_ids = []
            for name in ("剧情", "访谈"):
                response = await client.post(
                    "/api/v1/tags",
                    headers=headers,
                    json={"group_id": group_id, "name": name},
                )
                assert response.status_code == 201
                tag_ids.append(response.json()["id"])

            conflict = await client.patch(
                f"/api/v1/videos/{video_id}/metadata",
                headers=headers,
                json={"tag_ids": tag_ids},
            )
            assert conflict.status_code == 400
            saved = await client.patch(
                f"/api/v1/videos/{video_id}/metadata",
                headers=headers,
                json={"tag_ids": [tag_ids[0]]},
            )
            assert saved.status_code == 200

            visual_group = await client.post(
                "/api/v1/tag-groups",
                headers=headers,
                json={"name": "场景", "selection_mode": "multi"},
            )
            visual_tag = await client.post(
                "/api/v1/tags",
                headers=headers,
                json={
                    "group_id": visual_group.json()["id"],
                    "name": "室内",
                    "ai_enabled": True,
                    "ai_method": "visual",
                    "ai_description": "室内房间",
                    "ai_threshold": 0.5,
                },
            )
            service.embeddings.encode_text = lambda _text: [1, 0]
            service.tag_suggestions.analyze("test-job", [video_id], force=True)
            suggestions = await client.get(
                f"/api/v1/videos/{video_id}/tag-suggestions",
                headers=headers,
            )
            assert suggestions.status_code == 200
            assert suggestions.json()[0]["tag_id"] == visual_tag.json()["id"]
            assert suggestions.json()[0]["evidence"][0]["timestamp_ms"] == 20_000

            decision = await client.post(
                "/api/v1/tag-suggestions/decide",
                headers=headers,
                json={"suggestion_ids": [suggestions.json()[0]["id"]], "action": "accept"},
            )
            assert decision.status_code == 200

            state = await client.patch(
                f"/api/v1/videos/{video_id}/state",
                headers=headers,
                json={"liked": True, "favorited": True, "progress_ms": 42_000},
            )
            assert state.status_code == 200
            assert state.json()["progress_ms"] == 42_000
            videos = await client.get("/api/v1/videos?favorite=true&min_width=3800", headers=headers)
            assert len(videos.json()) == 1
            assert videos.json()[0]["tag_items"]
            assert videos.json()[0]["liked"] == 1

            defaults = await client.get("/api/v1/preferences", headers=headers)
            assert defaults.status_code == 200
            assert defaults.json()["home_video_columns"] == 2
            assert defaults.json()["theme"] == "system"
            preferences = await client.patch(
                "/api/v1/preferences",
                headers=headers,
                json={
                    "autoplay": False,
                    "theme": "dark",
                    "home_video_columns": 1,
                    "upload_paths": {"tag-source": "待整理/2026"},
                },
            )
            assert preferences.status_code == 200
            assert preferences.json()["autoplay"] is False
            assert preferences.json()["theme"] == "dark"
            assert preferences.json()["home_video_columns"] == 1
            assert preferences.json()["upload_paths"]["tag-source"] == "待整理/2026"
            invalid_columns = await client.patch(
                "/api/v1/preferences",
                headers=headers,
                json={"home_video_columns": 3},
            )
            assert invalid_columns.status_code == 422
            invalid_theme = await client.patch(
                "/api/v1/preferences",
                headers=headers,
                json={"theme": "midnight"},
            )
            assert invalid_theme.status_code == 422

    asyncio.run(scenario())
