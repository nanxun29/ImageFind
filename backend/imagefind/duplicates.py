"""Manually requested, bounded duplicate suggestions over existing local indexes."""

from __future__ import annotations

import asyncio
import json
import math
import uuid
from collections import Counter, defaultdict

from .database import utcnow
from .vectors import unpack_vector

ALGORITHM = "timeline-v1"
MAX_FRAMES = 250_000
MAX_BUCKET = 64
MAX_CANDIDATES = 100


def usable_hash(value):
    try:
        number = int(value, 16)
        return number if len(value) == 16 and 8 <= number.bit_count() <= 56 else None
    except (TypeError, ValueError):
        return None


def bands(value):
    return tuple((i, (value >> (i * 8)) & 255) for i in range(8))


def cosine(left, right):
    if not left or not right or len(left) != len(right):
        return 0.0
    norm = math.sqrt(sum(x * x for x in left) * sum(x * x for x in right))
    return sum(a * b for a, b in zip(left, right, strict=True)) / norm if norm else 0.0


def compare_timelines(left, right, left_duration, right_duration, *, same_model=False):
    """Require distinct, ordered visual matches; semantics alone never match."""
    matches = []
    for a in left:
        for b in right:
            distance = (a["hash"] ^ b["hash"]).bit_count()
            visual = distance <= 6
            if not visual and distance <= 12 and same_model:
                visual = cosine(a.get("vector"), b.get("vector")) >= 0.97
            if visual:
                matches.append((a, b, distance))
    # Offset voting tolerates extraction jitter while preserving playback order.
    offsets = Counter(round((b["time"] - a["time"]) / 3000) for a, b, _ in matches)
    best = None
    for offset, _ in offsets.most_common(8):
        pool = sorted(
            ((a, b, d) for a, b, d in matches if abs((b["time"] - a["time"]) - offset * 3000) <= 3000),
            key=lambda match: (match[0]["time"], match[2], match[1]["time"]),
        )
        chain, last_a, last_b, hashes = [], -1, -1, set()
        for a, b, distance in pool:
            # Repeated static frames / shared title cards are not evidence of a sequence.
            if a["time"] <= last_a or b["time"] <= last_b or a["hash"] in hashes:
                continue
            if chain and abs((b["time"] - last_b) - (a["time"] - last_a)) > 3000:
                continue
            chain.append((a, b, distance))
            last_a, last_b = a["time"], b["time"]
            hashes.add(a["hash"])
        if len(chain) < 3:
            continue
        span = min(chain[-1][0]["time"] - chain[0][0]["time"], chain[-1][1]["time"] - chain[0][1]["time"])
        if span < 10_000:
            continue
        a_start, a_end = chain[0][0]["time"], chain[-1][0]["time"]
        b_start, b_end = chain[0][1]["time"], chain[-1][1]["time"]
        # Do not bridge an unrelated middle merely because both share an intro/outro.
        gaps = [chain[i + 1][0]["time"] - chain[i][0]["time"] for i in range(len(chain) - 1)]
        sample_gap = max(10_000, min(left_duration, right_duration) / 12)
        if max(gaps) > sample_gap * 2:
            continue
        coverage_a = span / max(1, left_duration)
        coverage_b = span / max(1, right_duration)
        full = (
            abs(left_duration - right_duration) <= max(2000, max(left_duration, right_duration) * 0.02)
            and min(coverage_a, coverage_b) >= 0.8
            and len(chain) >= 5
        )
        evidence = {
            "kind": "full" if full else "overlap",
            "left_start_ms": a_start,
            "left_end_ms": a_end,
            "right_start_ms": b_start,
            "right_end_ms": b_end,
            "matched_frames": len(chain),
            "coverage_left": min(1, coverage_a),
            "coverage_right": min(1, coverage_b),
            "mean_hash_distance": sum(d for _, _, d in chain) / len(chain),
            "samples": [
                {"left_ms": a["time"], "right_ms": b["time"], "left_frame_id": a["id"], "right_frame_id": b["id"]}
                for a, b, _ in chain[:12]
            ],
        }
        if best is None or span > best[0]:
            best = span, evidence
    return best[1] if best else None


class DuplicateSuggestions:
    def __init__(self, db, jobs):
        self.db, self.jobs = db, jobs

    def enqueue(self):
        # No lifecycle/background hook calls this method; only the authenticated API.
        with self.db.transaction() as conn:
            job_id = self.jobs.enqueue("suggest_duplicates", {}, dedupe_key="suggest-duplicates", connection=conn)
            conn.execute(
                "INSERT INTO duplicate_runs(job_id,stats_json) VALUES(?,?) ON CONFLICT DO NOTHING", (job_id, "{}")
            )
        return job_id

    async def handle(self, job_id, payload):
        await asyncio.to_thread(self.run, job_id)

    def _frames(self, video):
        if video["basic_fingerprint"] != video["fingerprint"]:
            return []
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT id,timestamp_ms,perceptual_hash,vector_blob FROM ("
                "SELECT *, row_number() OVER (ORDER BY timestamp_ms,id) AS n, "
                "count(*) OVER () AS total FROM frames WHERE video_id=?) sampled "
                "WHERE (n-1) % greatest(1,ceil(total/96.0)::int)=0 ORDER BY timestamp_ms,id LIMIT 96",
                (video["id"],),
            ).fetchall()
        output = []
        for row in rows:
            value = usable_hash(row["perceptual_hash"])
            if value is not None:
                try:
                    vector = unpack_vector(row["vector_blob"]) if row["vector_blob"] else []
                except (ValueError, TypeError):
                    vector = []
                output.append({"id": row["id"], "time": row["timestamp_ms"], "hash": value, "vector": vector})
        return output

    def _store(self, job_id, a, b, evidence):
        if a["id"] > b["id"]:
            a, b = b, a
            for key in ("start_ms", "end_ms"):
                evidence[f"left_{key}"], evidence[f"right_{key}"] = (
                    evidence.get(f"right_{key}", 0),
                    evidence.get(f"left_{key}", 0),
                )
            evidence["coverage_left"], evidence["coverage_right"] = (
                evidence.get("coverage_right", 1),
                evidence.get("coverage_left", 1),
            )
            for sample in evidence.get("samples", []):
                sample["left_ms"], sample["right_ms"] = sample["right_ms"], sample["left_ms"]
                sample["left_frame_id"], sample["right_frame_id"] = sample["right_frame_id"], sample["left_frame_id"]
        key = str(
            uuid.uuid5(
                uuid.NAMESPACE_URL, json.dumps([ALGORITHM, a["id"], a["fingerprint"], b["id"], b["fingerprint"]])
            )
        )
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO duplicate_suggestions(id,job_id,left_id,right_id,left_fingerprint,right_fingerprint,"
                "kind,evidence_json,algorithm,status,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?) "
                "ON CONFLICT(id) DO UPDATE SET job_id=excluded.job_id,kind=excluded.kind,"
                "evidence_json=excluded.evidence_json,updated_at=excluded.updated_at",
                (
                    key,
                    job_id,
                    a["id"],
                    b["id"],
                    a["fingerprint"],
                    b["fingerprint"],
                    evidence["kind"],
                    json.dumps(evidence),
                    ALGORITHM,
                    "pending",
                    utcnow(),
                ),
            )

    def run(self, job_id):
        with self.db.read() as conn:
            videos = [
                dict(row)
                for row in conn.execute(
                    "SELECT id,fingerprint,basic_fingerprint,duration_ms,visual_model_version,content_sha256,"
                    "content_fingerprint FROM videos WHERE available=1 ORDER BY id"
                ).fetchall()
            ]
        by_id = {v["id"]: v for v in videos}
        buckets, exact = defaultdict(list), defaultdict(list)
        stats = {
            "total_videos": len(videos),
            "indexed_videos": 0,
            "sampled_frames": 0,
            "suggestions": 0,
            "candidate_limit_hits": 0,
            "common_buckets_skipped": 0,
            "frame_budget_exhausted": False,
            "algorithm": ALGORITHM,
        }
        for index, video in enumerate(videos):
            self.jobs.checkpoint(job_id, f"检查重复内容 {index + 1}/{len(videos)}")
            verified = video["content_sha256"] and video["content_fingerprint"] == video["fingerprint"]
            if verified:
                # Link copies to a representative; never create quadratic result groups.
                prior = exact[video["content_sha256"]]
                if prior:
                    self._store(job_id, prior[0], video, {"kind": "exact", "verified_sha256": True})
                    stats["suggestions"] += 1
                prior.append(video)
            frames = self._frames(video) if stats["sampled_frames"] < MAX_FRAMES else []
            if stats["sampled_frames"] >= MAX_FRAMES:
                stats["frame_budget_exhausted"] = True
            if frames:
                stats["indexed_videos"] += 1
            stats["sampled_frames"] += len(frames)
            votes = Counter()
            for frame in frames:
                for band in bands(frame["hash"]):
                    for other in set(buckets[band]):
                        votes[other] += 1
            if len(votes) > MAX_CANDIDATES:
                stats["candidate_limit_hits"] += 1
            for other, count in votes.most_common(MAX_CANDIDATES):
                if count < 3:
                    continue
                self.jobs.checkpoint(job_id)
                target = by_id[other]
                if (
                    verified
                    and target["content_sha256"] == video["content_sha256"]
                    and target["content_fingerprint"] == target["fingerprint"]
                ):
                    continue
                other_frames = self._frames(target)
                evidence = compare_timelines(
                    other_frames,
                    frames,
                    target["duration_ms"] or 0,
                    video["duration_ms"] or 0,
                    same_model=bool(video["visual_model_version"])
                    and video["visual_model_version"] == target["visual_model_version"],
                )
                if evidence:
                    self._store(job_id, target, video, evidence)
                    stats["suggestions"] += 1
            for frame in frames:
                for band in bands(frame["hash"]):
                    bucket = buckets[band]
                    if video["id"] in bucket:
                        continue
                    if len(bucket) >= MAX_BUCKET:
                        stats["common_buckets_skipped"] += 1
                    else:
                        bucket.append(video["id"])
            # Only hashes and video ids survive each iteration; vectors stay bounded.
            if index % 20 == 0 or index == len(videos) - 1:
                self.jobs.update(
                    job_id,
                    (index + 1) / max(1, len(videos)),
                    f"已检查 {index + 1} 个视频，发现 {stats['suggestions']} 条建议",
                )
                with self.db.transaction() as conn:
                    conn.execute("UPDATE duplicate_runs SET stats_json=? WHERE job_id=?", (json.dumps(stats), job_id))
        if not videos:
            with self.db.transaction() as conn:
                conn.execute("UPDATE duplicate_runs SET stats_json=? WHERE job_id=?", (json.dumps(stats), job_id))
        self.jobs.update(job_id, 1, f"检查完成：{stats['suggestions']} 条建议；未自动删除文件")

    def page(self, *, after="", limit=24, status="pending"):
        with self.db.read() as conn:
            run = conn.execute(
                "SELECT j.id,j.status,j.progress,j.message,j.error,r.stats_json FROM "
                "duplicate_runs r JOIN jobs j ON j.id=r.job_id ORDER BY j.created_at DESC,"
                "j.id DESC LIMIT 1"
            ).fetchone()
            if not run:
                return {"items": [], "next_cursor": None, "run": None}
            rows = conn.execute(
                "SELECT d.*,a.fingerprint AS current_left,b.fingerprint AS current_right FROM duplicate_suggestions d "
                "JOIN videos a ON a.id=d.left_id JOIN videos b ON b.id=d.right_id "
                "WHERE d.job_id=? AND d.status=? AND d.id>? AND a.available=1 AND b.available=1 "
                "ORDER BY d.id LIMIT ?",
                (run["id"], status, after, limit + 1),
            ).fetchall()
            ids = {r[key] for r in rows[:limit] for key in ("left_id", "right_id")}
            records = {}
            if ids:
                records = {
                    r["id"]: dict(r)
                    for r in conn.execute(
                        "SELECT v.id,v.fingerprint,coalesce(m.title,v.display_name) AS title,"
                        "v.duration_ms,v.size_bytes,v.width,v.height,"
                        "s.name AS source_name,c.version AS cover_version,"
                        "(SELECT id FROM frames WHERE video_id=v.id ORDER BY timestamp_ms,id LIMIT 1) AS frame_id "
                        "FROM videos v JOIN sources s ON s.id=v.source_id LEFT JOIN video_metadata m "
                        "ON m.video_id=v.id "
                        "LEFT JOIN video_covers c ON c.video_id=v.id WHERE v.id IN ("
                        + ",".join("?" for _ in ids)
                        + ")",
                        tuple(ids),
                    ).fetchall()
                }
        items = []
        for row in rows[:limit]:
            item = {k: row[k] for k in ("id", "kind", "status", "algorithm")}
            item["evidence"] = json.loads(row["evidence_json"])
            item["stale"] = (
                row["current_left"] != row["left_fingerprint"] or row["current_right"] != row["right_fingerprint"]
            )
            for side in ("left", "right"):
                record = records[row[f"{side}_id"]]
                record["thumbnail_url"] = (
                    f"/api/v1/videos/{record['id']}/cover?v={record['cover_version']}"
                    if record["cover_version"]
                    else f"/api/v1/frames/{record['frame_id']}/thumbnail"
                    if record["frame_id"]
                    else None
                )
                item[side] = record
            items.append(item)
        state = dict(run)
        state["stats"] = json.loads(state.pop("stats_json"))
        return {"items": items, "next_cursor": rows[limit - 1]["id"] if len(rows) > limit else None, "run": state}

    def dismiss(self, suggestion_id):
        with self.db.transaction() as conn:
            changed = conn.execute(
                "UPDATE duplicate_suggestions SET status='ignored',updated_at=? WHERE id=?", (utcnow(), suggestion_id)
            ).rowcount
        if not changed:
            raise KeyError("建议不存在")
