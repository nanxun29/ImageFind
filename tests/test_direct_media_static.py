import asyncio
from types import SimpleNamespace

import httpx

from imagefind.config import Settings
from imagefind.main import create_app


def test_direct_media_expiry_never_serves_spa_and_worker_supports_gateway(tmp_path, monkeypatch):
    from imagefind import container

    # This exercises the actual static route and middleware, with no database IO.
    services = SimpleNamespace(
        storage_gate=SimpleNamespace(enter=lambda **kwargs: True, leave=lambda: None),
        diagnostics=SimpleNamespace(record_request=lambda *args, **kwargs: None),
    )
    monkeypatch.setattr(container, 'Services', lambda settings: services)
    frontend = tmp_path / 'frontend'
    frontend.mkdir()
    (frontend / 'index.html').write_text('<html><head></head><body>app</body></html>')
    (frontend / 'direct-media-worker.js').write_text('// worker')
    socket_path = tmp_path / 'gateway.sock'
    app = create_app(Settings(data_dir=tmp_path / 'data', frontend_dir=frontend, gateway_socket=socket_path))

    async def gateway(scope, receive, send):
        mounted = dict(scope)
        mounted['server'] = (str(socket_path), None)
        await app(mounted, receive, send)

    async def scenario():
        for application, base in [(app, '/'), (gateway, '/app/imagefind/')]:
            async with httpx.AsyncClient(transport=httpx.ASGITransport(app=application), base_url='http://test') as client:
                expired = await client.get(base + '__direct_media/expired/video.mp4')
                assert expired.status_code == 410
                assert expired.headers['cache-control'] == 'no-store'
                assert '<html' not in expired.text
                script = await client.get(base + 'direct-media-worker.js')
                assert script.status_code == 200
                assert 'javascript' in script.headers['content-type']
                assert script.headers['cache-control'] == 'no-cache'
    asyncio.run(scenario())
