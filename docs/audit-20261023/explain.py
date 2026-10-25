"""Capture production catalog SQL against the synthetic audit database."""
import json
import os
from pathlib import Path
from types import SimpleNamespace
from imagefind.api import videos
from imagefind.database import Database, Connection

os.environ['IMAGEFIND_POSTGRES_CONF']='/tmp/imagefind-audit-perf/postgres-client.conf'
db=Database(Path('/tmp/imagefind-audit-perf/postgresql'))
original=Connection.execute
captured=[]
def capture(self,sql,params=()):
    if sql.startswith('SELECT v.id,v.source_id'):
        captured.append((sql,params))
        return SimpleNamespace(fetchall=lambda:[])
    return original(self,sql,params)
Connection.execute=capture
try:
    svc=SimpleNamespace(db=db,models=SimpleNamespace(component_versions=lambda:{}))
    videos(svc,{},limit=24,offset=99976)
finally:
    Connection.execute=original
sql,params=captured[0]
with db.read() as c:
    plan=c.execute('EXPLAIN (ANALYZE,BUFFERS,FORMAT JSON) '+sql,params).fetchone()[0]
Path(__file__).with_name('catalog-explain.json').write_text(json.dumps(plan,indent=2))
db.close()
