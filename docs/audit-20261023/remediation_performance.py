"""Synthetic remediation benchmark. Only use a disposable local PostgreSQL."""
import asyncio
import json
import os
import time
from contextlib import contextmanager
from pathlib import Path

import httpx
import psycopg
from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app


async def main():
    dsn = os.environ['IMAGEFIND_TEST_POSTGRES_ADMIN_DSN']
    database = 'imagefind_remediation_perf'
    with psycopg.connect(dsn, autocommit=True) as admin:
        if not admin.execute('SELECT 1 FROM pg_database WHERE datname=%s', (database,)).fetchone():
            admin.execute('CREATE DATABASE imagefind_remediation_perf')
    data = Path('/tmp/imagefind-remediation-perf')
    data.mkdir(exist_ok=True)
    conf = data / 'postgres.conf'
    from psycopg.conninfo import conninfo_to_dict
    settings = conninfo_to_dict(dsn)
    conf.write_text('\n'.join([f"host={settings.get('host', '127.0.0.1')}",
                              f"port={settings.get('port', '55439')}", f'database={database}',
                              f"username={settings.get('user', 'postgres')}",
                              f"password={settings.get('password', '')}", 'sslmode=disable', '']))
    conf.chmod(0o600)
    os.environ['IMAGEFIND_POSTGRES_CONF'] = str(conf)
    app = create_app(Settings(data_dir=data, postgres_conf=conf, embedding_backend='hash'))
    svc = app.state.services
    now = utcnow()
    with svc.db.transaction() as conn:
        conn.execute('INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?) ON CONFLICT DO NOTHING',
                     ('audit', 'local', 'synthetic', '{}', now, now))
        conn.execute("INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) "
                     "SELECT 'audit-'||i,'audit',i||'.mp4','Audit video '||i,i||'.mp4',i::text,?,? "
                     "FROM generate_series(1,100000) i ON CONFLICT DO NOTHING", (now, now))
        conn.execute("INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,created_at) "
                     "SELECT 'frame-'||i,'audit-'||i,0,0,1000,'synthetic.jpg',? "
                     "FROM generate_series(1,100000) i ON CONFLICT DO NOTHING", (now,))
        conn.execute('ANALYZE videos')
        conn.execute('ANALYZE frames')
    if not svc.auth.is_configured():
        svc.auth.setup('synthetic local benchmark password')
    token, _, _ = svc.auth.login('synthetic local benchmark password')
    captured = []
    original = svc.db.read

    @contextmanager
    def trace():
        with original() as conn:
            class Proxy:
                def execute(self, sql, params=()):
                    if sql.startswith('WITH page AS MATERIALIZED'):
                        captured.append((sql, params))
                    return conn.execute(sql, params)
            yield Proxy()

    result = {'database': 'PostgreSQL 17 / pgvector; local tmpfs', 'rows': 100000,
              'method': 'httpx ASGI, 30 requests per group; synthetic/no AI/no lifespan workers', 'benchmarks': []}
    transport = httpx.ASGITransport(app=app, raise_app_exceptions=False)
    async with httpx.AsyncClient(transport=transport, base_url='http://local', trust_env=False,
                                 cookies={'imagefind_session': token}) as client:
        svc.db.read = trace
        await client.get('/api/v1/videos?limit=24&offset=99976')
        svc.db.read = original
        with original() as conn:
            plan = conn.execute('EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON) ' + captured[0][0], captured[0][1]).fetchone()[0]
        result['explain'] = plan
        for path in ['/api/v1/videos?limit=24', '/api/v1/videos?limit=24&offset=99976',
                     '/api/v1/videos/page?limit=24&sort=added']:
            for concurrency in [1, 5, 10]:
                semaphore = asyncio.Semaphore(concurrency)
                async def run():
                    async with semaphore:
                        started = time.perf_counter()
                        response = await client.get(path)
                        return {'ms': (time.perf_counter()-started)*1000, 'status': response.status_code}
                rows = await asyncio.gather(*(run() for _ in range(30)))
                values = sorted(row['ms'] for row in rows)
                result['benchmarks'].append({'path': path, 'concurrency': concurrency,
                    'p50_ms': values[14], 'p95_ms': values[28], 'max_ms': values[-1],
                    'status_counts': {str(status): sum(row['status'] == status for row in rows)
                                      for status in set(row['status'] for row in rows)}})
                print(path, concurrency, round(values[28], 2), flush=True)
    Path(__file__).with_name('remediation-performance.json').write_text(json.dumps(result, indent=2))
    svc.db.close()


if __name__ == '__main__':
    asyncio.run(main())
