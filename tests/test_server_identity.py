from concurrent.futures import ThreadPoolExecutor
from imagefind.server_identity import server_identity


def test_identity_survives_restart_and_parallel_probes(tmp_path):
    with ThreadPoolExecutor(max_workers=8) as pool:
        identities = list(pool.map(lambda _: server_identity(tmp_path), range(16)))
    assert len(set(identities)) == 1
    assert server_identity(tmp_path) == identities[0]
    assert server_identity(tmp_path / "other") != identities[0]


def test_status_exposes_stable_identity_without_changing_existing_fields(tmp_path):
    import asyncio
    import httpx
    from imagefind.config import Settings
    from imagefind.main import create_app
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash", scan_interval_seconds=86400))

    async def probe():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            first = (await client.get("/api/v1/status")).json()
            second = (await client.get("/api/v1/status")).json()
            assert first["server_id"] == second["server_id"] == server_identity(tmp_path)
            assert first["configured"] is False
            assert first["access_mode"] == "direct"
            assert first["version"]
    asyncio.run(probe())
