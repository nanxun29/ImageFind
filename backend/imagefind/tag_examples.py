"""Reference frames for reviewable, image-based tag suggestions."""

from collections import Counter

from .database import utcnow


def reference_frames(db, tag_id: str, current_version: str | None = None) -> list[dict]:
    with db.read() as conn:
        rows = conn.execute(
            "SELECT r.*,v.display_name,f.id AS existing_frame,"
            "(v.available=1 AND v.fingerprint=r.video_fingerprint AND v.indexed_fingerprint=v.fingerprint "
            "AND v.visual_model_version=r.model_version AND f.embedding IS NOT NULL) AS valid "
            "FROM tag_reference_frames r JOIN videos v ON v.id=r.video_id "
            "LEFT JOIN frames f ON f.id=r.frame_id AND f.video_id=r.video_id "
            "WHERE r.tag_id=? ORDER BY r.video_id,r.timestamp_ms",
            (tag_id,),
        ).fetchall()
    return [
        {
            **dict(r),
            "valid": bool(r["valid"]) and (current_version is None or r["model_version"] == current_version),
            "thumbnail_url": f"/api/v1/frames/{r['frame_id']}/thumbnail" if r["existing_frame"] else None,
        }
        for r in rows
    ]


def save_references(db, tag_id: str, frame_ids: list[str]) -> None:
    ids = list(dict.fromkeys(frame_ids))
    with db.transaction() as conn:
        if not conn.execute("SELECT id FROM tags WHERE id=? FOR UPDATE", (tag_id,)).fetchone():
            raise LookupError("分类不存在")
        current = conn.execute("SELECT frame_id FROM tag_reference_frames WHERE tag_id=?", (tag_id,)).fetchall()
        if {r["frame_id"] for r in current} == set(ids):
            return
        rows = []
        if ids:
            placeholders = ",".join("?" for _ in ids)
            rows = conn.execute(
                f"SELECT f.id,f.video_id,f.timestamp_ms,v.fingerprint,v.visual_model_version "
                f"FROM frames f JOIN videos v ON v.id=f.video_id WHERE f.id IN ({placeholders}) "
                "AND v.available=1 AND f.embedding IS NOT NULL AND v.indexed_fingerprint=v.fingerprint "
                "AND v.visual_model_version IS NOT NULL",
                ids,
            ).fetchall()
            if len(rows) != len(ids):
                raise ValueError("部分示例画面没有可用索引，请刷新后重新选择")
            counts = Counter(r["video_id"] for r in rows)
            if len(counts) > 10 or max(counts.values()) > 3:
                raise ValueError("每个分类最多 10 部示例视频，每部最多 3 张画面")
        existing = conn.execute(
            "SELECT frame_id,video_id,video_fingerprint,model_version FROM tag_reference_frames WHERE tag_id=?",
            (tag_id,),
        ).fetchall()
        before = {(r["frame_id"], r["video_id"], r["video_fingerprint"], r["model_version"]) for r in existing}
        after = {(r["id"], r["video_id"], r["fingerprint"], r["visual_model_version"]) for r in rows}
        if before == after:
            return
        conn.execute("DELETE FROM tag_reference_frames WHERE tag_id=?", (tag_id,))
        for r in rows:
            conn.execute(
                "INSERT INTO tag_reference_frames(tag_id,video_id,frame_id,timestamp_ms,"
                "video_fingerprint,model_version) "
                "VALUES(?,?,?,?,?,?)",
                (tag_id, r["video_id"], r["id"], r["timestamp_ms"], r["fingerprint"], r["visual_model_version"]),
            )
        conn.execute("UPDATE tags SET updated_at=? WHERE id=?", (utcnow(), tag_id))


def example_evidence(db, video_id: str, tag_id: str, current_version: str | None = None) -> tuple[float, list[dict]]:
    with db.read() as conn:
        # Example videos are configuration, never evaluation candidates.
        if conn.execute(
            "SELECT 1 FROM tag_reference_frames WHERE tag_id=? AND video_id=?", (tag_id, video_id)
        ).fetchone():
            return -1.0, []
        version_filter = " AND r.model_version=? " if current_version is not None else " "
        parameters = [tag_id, video_id] + ([current_version] if current_version is not None else [])
        rows = conn.execute(
            "SELECT * FROM (SELECT DISTINCT ON(f.id) f.id,f.timestamp_ms,f.segment_start_ms,f.segment_end_ms,"
            "rf.id AS reference_frame_id,1-(f.embedding <=> rf.embedding) AS score "
            "FROM frames f JOIN videos v ON v.id=f.video_id "
            "CROSS JOIN tag_reference_frames r JOIN frames rf ON rf.id=r.frame_id AND rf.video_id=r.video_id "
            "JOIN videos rv ON rv.id=r.video_id "
            "WHERE r.tag_id=? AND f.video_id=? AND f.embedding IS NOT NULL AND rf.embedding IS NOT NULL "
            "AND v.available=1 AND rv.available=1 AND v.indexed_fingerprint=v.fingerprint "
            "AND rv.indexed_fingerprint=rv.fingerprint AND rv.fingerprint=r.video_fingerprint "
            "AND rv.visual_model_version=r.model_version AND v.visual_model_version=r.model_version "
            "AND vector_dims(f.embedding)=vector_dims(rf.embedding) "
            f"{version_filter} ORDER BY f.id,score DESC) matched ORDER BY score DESC,id LIMIT 3",
            parameters,
        ).fetchall()
    evidence = [
        {
            "kind": "example",
            "frame_id": r["id"],
            "timestamp_ms": r["timestamp_ms"],
            "segment_start_ms": r["segment_start_ms"],
            "segment_end_ms": r["segment_end_ms"],
            "reference_frame_id": r["reference_frame_id"],
            "similarity": float(r["score"]),
        }
        for r in rows
    ]
    return (float(rows[0]["score"]), evidence) if rows else (-1.0, [])
