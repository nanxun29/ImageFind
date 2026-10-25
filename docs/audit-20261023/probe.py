"""Isolated audit: synthetic catalog only. Requires local audit PostgreSQL."""
import asyncio
import ast
import json
import math
import os
import platform
import resource
import time
from pathlib import Path

import httpx
import psycopg

ROOT = Path(__file__).resolve().parents[2]
OUT = Path(__file__).parent


def inventory():
    rows = []
    for path in (ROOT / 'backend/imagefind').glob('*.py'):
        tree = ast.parse(path.read_text())
        for node in ast.walk(tree):
            if not isinstance(node, (ast.FunctionDef, ast.AsyncFunctionDef)):
                continue
            for d in node.decorator_list:
                if isinstance(d, ast.Call) and isinstance(d.func, ast.Attribute) and d.func.attr in {'get','post','put','patch','delete','head','options','api_route'}:
                    if d.args and isinstance(d.args[0], ast.Constant):
                        source = ast.get_source_segment(path.read_text(), node) or ''
                        rows.append(dict(file=str(path.relative_to(ROOT)),line=node.lineno,method=d.func.attr,path=d.args[0].value,handler=node.name,auth='require_auth' in source or 'require_media_auth' in source))
    (OUT / 'routes.json').write_text(json.dumps(rows, ensure_ascii=False, indent=2))


async def main():
    inventory()
    from imagefind.config import Settings
    from imagefind.main import create_app
    from imagefind.database import utcnow
    dsn = os.environ['IMAGEFIND_AUDIT_DSN']
    database = 'imagefind_audit_perf'
    with psycopg.connect(dsn, autocommit=True) as c:
        if not c.execute('SELECT 1 FROM pg_database WHERE datname=%s', (database,)).fetchone():
            c.execute('CREATE DATABASE imagefind_audit_perf')
    data = Path('/tmp/imagefind-audit-perf')
    data.mkdir(exist_ok=True)
    conf = data / 'postgres-client.conf'
    conf.write_text('host=127.0.0.1\nport=55439\ndatabase=imagefind_audit_perf\nusername=postgres\npassword=audit-isolated-only\nsslmode=disable\n')
    conf.chmod(0o600)
    os.environ['IMAGEFIND_POSTGRES_CONF'] = str(conf)
    app = create_app(Settings(data_dir=data, postgres_conf=conf, embedding_backend='hash'))
    svc = app.state.services
    if not svc.auth.is_configured():
        svc.auth.setup('local audit password only')
    token, csrf, _ = svc.auth.login('local audit password only')
    results = {'environment': {'python':platform.python_version(),'cpu_count':os.cpu_count(),'database':'PostgreSQL 16 pgvector','transport':'httpx ASGI; actual DB; no network; no lifespan workers','dataset':'synthetic videos; one frame per video; no vectors or media files'},'checks':[], 'benchmarks':[]}
    transport = httpx.ASGITransport(app=app, raise_app_exceptions=False)
    async with httpx.AsyncClient(transport=transport,base_url='http://audit') as client:
        for path in ['/api/v1/sources','/api/v1/videos','/api/v1/profile','/api/v1/tokens','/api/v1/system/diagnostics']:
            r = await client.get(path)
            results['checks'].append({'name':'unauthenticated '+path,'status':r.status_code,'expected':401})
        client.cookies.set('imagefind_session',token)
        for path in ['/api/v1/tokens','/api/v1/collections']:
            r=await client.post(path,json={'name':'audit-no-csrf'})
            results['checks'].append({'name':'CSRF '+path,'status':r.status_code,'expected':403})
        r=await client.get('/api/v1/home/feed?cursor=not-a-valid-cursor')
        results['checks'].append({'name':'malformed cursor','status':r.status_code,'expected':422})
        for size in [int(x) for x in os.environ.get('AUDIT_SIZES','10000,100000').split(',')]:
            now=utcnow()
            with svc.db.transaction() as c:
                c.execute('INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?) ON CONFLICT DO NOTHING',('audit','local','Synthetic audit',json.dumps({'path':str(data)}),now,now))
            for lower in range(1,size+1,5000):
                with svc.db.transaction() as c:
                    c.execute("INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,created_at,updated_at) SELECT 'audit-'||i,'audit',i||'.mp4','Audit video '||i,i||'.mp4',i::text,?,? FROM generate_series(?::integer,?::integer) i ON CONFLICT DO NOTHING",(now,now,lower,min(lower+4999,size)))
                    c.execute("INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,created_at) SELECT 'frame-'||i,'audit-'||i,0,0,1000,'synthetic.jpg',? FROM generate_series(?::integer,?::integer) i ON CONFLICT DO NOTHING",(now,lower,min(lower+4999,size)))
                print('seeded',min(lower+4999,size),flush=True)
            with svc.db.transaction() as c:
                c.execute('ANALYZE videos')
                c.execute('ANALYZE frames')
            for path in ['/api/v1/videos?limit=24',f'/api/v1/videos?limit=24&offset={size-24}','/api/v1/home/feed?channel=recommended&limit=24','/api/v1/home/feed?channel=latest&limit=24','/api/v1/videos?limit=24&q=Audit']:
                start=time.perf_counter()
                cold=await client.get(path)
                first=(time.perf_counter()-start)*1000
                for concurrency in [1,5,10]:
                    semaphore=asyncio.Semaphore(concurrency)
                    async def request():
                        async with semaphore:
                            start=time.perf_counter()
                            r=await client.get(path)
                            return (time.perf_counter()-start)*1000,r.status_code,len(r.content)
                    cpu=time.process_time()
                    start=time.perf_counter()
                    observations=await asyncio.gather(*(request() for _ in range(30)))
                    elapsed=time.perf_counter()-start
                    times=sorted(x[0] for x in observations)
                    row={'size':size,'path':path,'concurrency':concurrency,'requests':30,'first_request_ms':round(first,2),'p50_ms':round(times[14],2),'p95_ms':round(times[28],2),'p99_ms':round(times[29],2),'rps':round(30/elapsed,2),'cpu_seconds':round(time.process_time()-cpu,3),'peak_rss_kib':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss,'errors':sum(x[1]!=200 for x in observations),'response_bytes':observations[-1][2]}
                    results['benchmarks'].append(row)
                    (OUT/os.environ.get('AUDIT_RESULT','probe-results.json')).write_text(json.dumps(results,ensure_ascii=False,indent=2))
                    print(size,path,concurrency,row['p95_ms'],flush=True)
    svc.db.close()


if __name__=='__main__':
    asyncio.run(main())
