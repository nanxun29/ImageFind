import importlib.util
import json
import random
import sys
from pathlib import Path

from imagefind.config import Settings
from imagefind.database import utcnow
from imagefind.main import create_app
from imagefind.vectors import normalize


def test_online_vector_index_is_restartable_and_preserves_filters_and_recall(tmp_path, monkeypatch):
    app = create_app(Settings(data_dir=tmp_path, embedding_backend="hash"))
    services = app.state.services
    now = utcnow()
    rng = random.Random(42)
    vectors = [normalize([rng.uniform(-1, 1) for _ in range(8)]) for _ in range(1000)]
    with services.db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            ("s", "local", "test", json.dumps({"path": str(tmp_path)}), now, now),
        )
        for video_id, available in [("a", 1), ("b", 0)]:
            conn.execute(
                "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,available,"
                "created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?)",
                (video_id, "s", video_id, video_id, video_id, video_id, available, now, now),
            )
        for index, vector in enumerate(vectors):
            conn.execute(
                "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,"
                "embedding,created_at) VALUES(?,?,?,?,?,?,?::vector,?)",
                (f"f{index}", "a" if index < 900 else "b", index, index, index, "test.webp", str(vector), now),
            )
        conn.execute(
            "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,thumbnail_path,"
            "embedding,created_at) VALUES('other-dim','a',0,0,0,'test.webp','[1,0]'::vector,?)",
            (now,),
        )
    exact = services.vectors.search("frames", vectors[10], 20, exact=True)
    tool = Path(__file__).resolve().parents[1] / "tools/create-vector-index.py"
    spec = importlib.util.spec_from_file_location("vector_migration", tool)
    migration = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(migration)
    monkeypatch.setattr(
        sys, "argv", [str(tool), "--postgres-conf", str(services.db.postgres_conf_path), "--dimensions", "8"]
    )
    migration.main()
    migration.main()
    indexed = services.vectors.search("frames", vectors[10], 20)
    assert len({hit.id for hit in indexed} & {hit.id for hit in exact}) / 20 >= 0.95
    assert indexed[0].id == "f10"
    assert all(hit.payload["video_id"] == "a" for hit in indexed)
    assert services.vectors.search("frames", vectors[10], 20, source_ids=["missing"]) == []
    assert len(services.vectors.search("frames", vectors[10], 950)) == 900
    with services.db.read() as conn:
        assert conn.execute(
            "SELECT indisvalid FROM pg_index WHERE indexrelid='idx_frames_embedding_hnsw_8'::regclass"
        ).fetchone()[0]
        conn.execute("SET enable_seqscan = off")
        try:
            plan = conn.execute(
                "EXPLAIN SELECT id FROM frames WHERE embedding IS NOT NULL AND vector_dims(embedding)=8 "
                "ORDER BY embedding::vector(8) <=> ?::vector(8) LIMIT 20",
                (str(vectors[10]),),
            ).fetchall()
            assert "idx_frames_embedding_hnsw_8" in "\n".join(row[0] for row in plan)
        finally:
            conn.execute("RESET enable_seqscan")
    services.db.close()
