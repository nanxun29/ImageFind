import asyncio

import httpx
from test_uploads_and_storage import _app


def test_progress_idempotence_and_conflict_protect_newer_server_watch(tmp_path):
    app, media, source, headers = _app(tmp_path)
    service = app.state.services
    (media / "watch.mp4").write_bytes(b"media")
    service.scanner.refresh_path("scan", source, "watch.mp4")
    with service.db.transaction() as conn:
        video = conn.execute("SELECT id FROM videos").fetchone()["id"]
        conn.execute("UPDATE videos SET duration_ms=120000 WHERE id=?", (video,))

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            path = f"/api/v1/videos/{video}/state"
            first = {
                "progress_ms": 12000,
                "completed": False,
                "progress_event_id": "event-1",
                "base_last_played_at": None,
            }
            response = await client.patch(path, headers=headers, json=first)
            assert response.status_code == 200
            state = response.json()
            assert state["progress_ms"] == 12000 and state["last_played_at"]
            assert (await client.patch(path, headers=headers, json=first)).json() == state
            newer = await client.patch(path, headers=headers, json={"progress_ms": 60000})
            assert newer.status_code == 200
            stale = await client.patch(
                path,
                headers=headers,
                json={
                    **first,
                    "progress_event_id": "event-2",
                    "base_last_played_at": state["last_played_at"],
                    "progress_ms": 20000,
                },
            )
            assert stale.status_code == 409
            # An acknowledgement lost before another device played remains idempotent.
            assert (await client.patch(path, headers=headers, json=first)).json() == state
            detail = (await client.get(f"/api/v1/videos/{video}", headers=headers)).json()
            assert detail["progress_ms"] == 60000
            assert (await client.patch(path, headers=headers, json={**first, "favorited": True})).status_code == 422
            # Legacy favorite changes remain independent of the progress sync API.
            assert (await client.patch(path, headers=headers, json={"favorited": True})).status_code == 200

    asyncio.run(scenario())
