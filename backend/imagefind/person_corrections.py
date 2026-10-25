"""Manual identity corrections survive replacement of detected face rows."""

import hashlib
import json
import uuid

from .database import utcnow
from .vectors import normalize, pack_vector, unpack_vector


def recalculate_person(conn, person_id):
    rows = conn.execute(
        "SELECT vector_blob FROM faces WHERE person_id=? AND vector_blob IS NOT NULL ORDER BY id", (person_id,)
    ).fetchall()
    vectors = [unpack_vector(r["vector_blob"]) for r in rows]
    # Old model dimensions may coexist during an upgrade; never average them together.
    dimensions = max({len(v) for v in vectors}, key=lambda d: sum(len(v) == d for v in vectors)) if vectors else 0
    same = [v for v in vectors if len(v) == dimensions]
    center = normalize([sum(v[i] for v in same) / len(same) for i in range(dimensions)]) if same else None
    count = conn.execute("SELECT count(*) AS c FROM faces WHERE person_id=?", (person_id,)).fetchone()["c"]
    conn.execute(
        "UPDATE people SET face_count=?,centroid_blob=?,updated_at=? WHERE id=?",
        (count, pack_vector(center) if center else None, utcnow(), person_id),
    )
    return count


def remember_faces(conn, person_ids, target_id):
    marks = ",".join("?" for _ in person_ids)
    rows = conn.execute(
        f"SELECT f.*,fr.timestamp_ms,v.fingerprint,v.faces_model_version FROM faces f "
        "JOIN frames fr ON fr.id=f.frame_id JOIN videos v ON v.id=f.video_id "
        f"WHERE f.person_id IN ({marks}) AND f.vector_blob IS NOT NULL "
        "AND v.faces_model_version IS NOT NULL AND v.indexed_fingerprint=v.fingerprint",
        person_ids,
    ).fetchall()
    for row in rows:
        origin = json.dumps([row["fingerprint"], row["timestamp_ms"], json.loads(row["bbox_json"])], ensure_ascii=False)
        key = hashlib.sha256(origin.encode()).hexdigest()
        vector = unpack_vector(row["vector_blob"])
        if not vector:
            continue
        literal = "[" + ",".join(str(v) for v in vector) + "]"
        conn.execute(
            "INSERT INTO person_reference_samples(id,person_id,video_id,model_version,"
            "origin_key,source_fingerprint,source_face_id,vector_blob,embedding,"
            "created_at) "
            "VALUES(?,?,?,?,?,?,?,?,?::vector,?) ON CONFLICT(video_id,model_version,"
            "origin_key) DO UPDATE SET person_id=excluded.person_id,"
            "source_face_id=excluded.source_face_id",
            (
                str(uuid.uuid4()),
                target_id,
                row["video_id"],
                row["faces_model_version"],
                key,
                row["fingerprint"],
                row["id"],
                row["vector_blob"],
                literal,
                utcnow(),
            ),
        )


def merge_identities(conn, target_id, source_ids):
    sources = sorted(set(source_ids) - {target_id})
    if not sources:
        raise ValueError("请选择其他人物进行合并")
    ids = sorted([target_id, *sources])
    rows = conn.execute(
        f"SELECT id FROM people WHERE id IN ({','.join('?' for _ in ids)}) ORDER BY id FOR UPDATE", ids
    ).fetchall()
    if {r["id"] for r in rows} != set(ids):
        raise LookupError("人物已变化或不存在，请刷新后重试")
    remember_faces(conn, ids, target_id)
    for source_id in sources:
        conn.execute("UPDATE faces SET person_id=? WHERE person_id=?", (target_id, source_id))
        conn.execute("UPDATE actors SET person_id=?,updated_at=? WHERE person_id=?", (target_id, utcnow(), source_id))
        conn.execute("UPDATE person_reference_samples SET person_id=? WHERE person_id=?", (target_id, source_id))
        conn.execute("DELETE FROM people WHERE id=?", (source_id,))
    return recalculate_person(conn, target_id)


def assign_identity(conn, vector, model_version, threshold):
    """Keep the chosen identity locked until its new face is inserted."""
    literal = "[" + ",".join(str(v) for v in vector) + "]"
    if model_version:
        for table, version in [("person_reference_samples", "s.model_version"), ("faces", "v.faces_model_version")]:
            rows = conn.execute(
                f"SELECT s.person_id,1-(s.embedding <=> ?::vector) AS score FROM {table} s "
                "JOIN videos v ON v.id=s.video_id WHERE v.available=1 AND s.embedding IS NOT NULL "
                f"AND vector_dims(s.embedding)=? AND {version}=? "
                + (
                    "AND v.fingerprint=s.source_fingerprint "
                    if table == "person_reference_samples"
                    else "AND v.indexed_fingerprint=v.fingerprint "
                )
                + "ORDER BY s.embedding <=> ?::vector LIMIT 3",
                (literal, len(vector), model_version, literal),
            ).fetchall()
            for row in rows:
                if (
                    row["score"] >= threshold
                    and conn.execute("SELECT id FROM people WHERE id=? FOR KEY SHARE", (row["person_id"],)).fetchone()
                ):
                    return row["person_id"]
    person_id = str(uuid.uuid4())
    now = utcnow()
    conn.execute(
        "INSERT INTO people(id,name,normalized_name,centroid_blob,face_count,"
        "created_at,updated_at) VALUES(?,?,?,?,0,?,?)",
        (person_id, f"未命名人物 {person_id[:6]}", "", pack_vector(vector), now, now),
    )
    return person_id
