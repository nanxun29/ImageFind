from __future__ import annotations

import asyncio
import json
import uuid
from collections import defaultdict

from .ai import EmbeddingService, ModelUnavailable
from .database import Database, utcnow
from .tag_examples import example_evidence
from .text import normalize_text


class TagSuggestionService:
    def __init__(self, db: Database, embeddings: EmbeddingService, vectors, jobs, model_version=None):
        self.db = db
        self.embeddings = embeddings
        self.vectors = vectors
        self.jobs = jobs
        self.model_version = model_version or (lambda: None)

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(
            self.analyze,
            job_id,
            list(dict.fromkeys(payload.get("video_ids") or [])),
            bool(payload.get("force")),
            payload.get("tag_ids"),
        )

    def enqueue(self, video_ids: list[str], *, force: bool = False, tag_ids: list[str] | None = None,
                connection=None) -> str:
        ids = list(dict.fromkeys(video_ids))
        if not ids:
            raise ValueError("至少选择一部影片")
        key = (
            "tag-suggestions:"
            + ",".join(sorted(ids))
            + ("|tags:" + ",".join(sorted(set(tag_ids))) if tag_ids is not None else "")
        )
        return self.jobs.enqueue(
            "suggest_tags",
            {"video_ids": ids, "force": force, "tag_ids": tag_ids},
            dedupe_key=key,
            connection=connection,
        )

    def _video(self, video_id: str) -> dict | None:
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT v.id,v.display_name,v.source_key,v.fingerprint,v.status,vm.title,vm.catalog_code,"
                "vm.studio,vm.series,vm.description FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                "WHERE v.id=? AND v.available=1",
                (video_id,),
            ).fetchone()
        return dict(row) if row else None

    def _enabled_tags(self) -> list[dict]:
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT t.*,g.name AS group_name,g.selection_mode FROM tags t JOIN tag_groups g ON g.id=t.group_id "
                "WHERE t.ai_enabled=1 ORDER BY g.sort_order,g.name,t.name"
            ).fetchall()
        result = []
        for row in rows:
            item = dict(row)
            item["match_terms"] = json.loads(item.pop("match_terms_json") or "[]")
            result.append(item)
        return result

    def _text_evidence(self, video_id: str, video: dict, terms: list[str]) -> tuple[float, list[dict]]:
        normalized_terms = [normalize_text(term) for term in terms if normalize_text(term)]
        if not normalized_terms:
            return 0.0, []
        evidence: list[dict] = []
        metadata = {
            "filename": video.get("display_name") or "",
            "path": video.get("source_key") or "",
            "title": video.get("title") or "",
            "catalog_code": video.get("catalog_code") or "",
            "studio": video.get("studio") or "",
            "series": video.get("series") or "",
            "description": video.get("description") or "",
        }
        for kind, value in metadata.items():
            normalized = normalize_text(value)
            matched = [term for term in normalized_terms if term in normalized]
            if matched:
                evidence.append({"kind": kind, "text": value[:240], "terms": matched})
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT kind,raw_text,start_ms,end_ms,frame_id FROM text_entries WHERE video_id=?",
                (video_id,),
            ).fetchall()
        for row in rows:
            normalized = normalize_text(row["raw_text"])
            matched = [term for term in normalized_terms if term in normalized]
            if matched:
                evidence.append(
                    {
                        "kind": row["kind"],
                        "text": row["raw_text"][:240],
                        "terms": matched,
                        "start_ms": row["start_ms"],
                        "end_ms": row["end_ms"],
                        "frame_id": row["frame_id"],
                    }
                )
            if len(evidence) >= 3:
                break
        return (1.0, evidence[:3]) if evidence else (0.0, [])

    def _visual_evidence(self, video_id: str, prompt: str) -> tuple[float, list[dict]]:
        vector = self.embeddings.encode_text(prompt)
        hits = self.vectors.search("frames", vector, 3, video_ids=[video_id])
        if not hits:
            return 0.0, []
        ids = [hit.id for hit in hits]
        placeholders = ",".join("?" for _ in ids)
        with self.db.read() as conn:
            rows = conn.execute(
                f"SELECT id,timestamp_ms,segment_start_ms,segment_end_ms FROM frames WHERE id IN ({placeholders})",
                ids,
            ).fetchall()
        frames = {row["id"]: dict(row) for row in rows}
        evidence = []
        for hit in hits:
            frame = frames.get(hit.id)
            if frame:
                evidence.append(
                    {
                        "kind": "visual",
                        "frame_id": hit.id,
                        "timestamp_ms": frame["timestamp_ms"],
                        "start_ms": frame["segment_start_ms"],
                        "end_ms": frame["segment_end_ms"],
                        "score": round(float(hit.score), 6),
                    }
                )
        return float(hits[0].score), evidence

    def _store(self, video: dict, tag: dict, confidence: float, evidence: list[dict], force: bool) -> None:
        now = utcnow()
        with self.db.transaction() as conn:
            assigned = conn.execute(
                "SELECT 1 FROM video_tags WHERE video_id=? AND tag_id=?", (video["id"], tag["id"])
            ).fetchone()
            existing = conn.execute(
                "SELECT status,video_fingerprint,tag_revision FROM tag_suggestions WHERE video_id=? AND tag_id=?",
                (video["id"], tag["id"]),
            ).fetchone()
            if assigned:
                return
            unchanged_decision = (
                existing
                and existing["status"] in {"accepted", "rejected"}
                and existing["video_fingerprint"] == video["fingerprint"]
                and existing["tag_revision"] == tag["updated_at"]
                and not force
            )
            if unchanged_decision:
                return
            conn.execute(
                "INSERT INTO tag_suggestions(id,video_id,tag_id,confidence,evidence_json,status,"
                "video_fingerprint,tag_revision,created_at,updated_at) VALUES(?,?,?,?,?,'pending',?,?,?,?) "
                "ON CONFLICT(video_id,tag_id) DO UPDATE SET confidence=excluded.confidence,"
                "evidence_json=excluded.evidence_json,status='pending',video_fingerprint=excluded.video_fingerprint,"
                "tag_revision=excluded.tag_revision,updated_at=excluded.updated_at",
                (
                    str(uuid.uuid4()),
                    video["id"],
                    tag["id"],
                    confidence,
                    json.dumps(evidence, ensure_ascii=False),
                    video["fingerprint"],
                    tag["updated_at"],
                    now,
                    now,
                ),
            )

    def analyze(self, job_id: str, video_ids: list[str], force: bool = False, tag_ids: list[str] | None = None) -> None:
        from .recognition import recognition_config

        enabled = recognition_config(self.db)
        tags = self._enabled_tags()
        if tag_ids is not None:
            tags = [tag for tag in tags if tag["id"] in set(tag_ids)]
        tags = [tag for tag in tags if tag["ai_method"] not in {"visual", "examples"} or enabled["visual"]]
        if not tags:
            self.jobs.update(job_id, 1, "没有启用 AI 的标签")
            return
        total = max(1, len(video_ids))
        visual_unavailable = False
        for position, video_id in enumerate(video_ids, 1):
            self.jobs.checkpoint(job_id, f"准备分析标签 {position}/{total}")
            video = self._video(video_id)
            if not video:
                continue
            candidates: dict[str, list[tuple[dict, float, list[dict]]]] = defaultdict(list)
            for tag in tags:
                self.jobs.checkpoint(job_id)
                if tag["ai_method"] == "text":
                    score, evidence = self._text_evidence(
                        video_id,
                        video,
                        tag["match_terms"] or [tag["name"]],
                    )
                elif tag["ai_method"] == "examples":
                    score, evidence = example_evidence(self.db, video_id, tag["id"], self.model_version())
                else:
                    prompt = "。".join(
                        value for value in (tag["group_name"], tag["name"], tag["ai_description"].strip()) if value
                    )
                    try:
                        score, evidence = self._visual_evidence(video_id, prompt)
                    except ModelUnavailable:
                        visual_unavailable = True
                        continue
                threshold = tag["example_threshold"] if tag["ai_method"] == "examples" else tag["ai_threshold"]
                if evidence and score >= float(threshold):
                    candidates[tag["group_id"]].append((tag, score, evidence))
            for items in candidates.values():
                items.sort(key=lambda value: value[1], reverse=True)
                selected = items[:1] if items[0][0]["selection_mode"] == "single" else items
                for tag, score, evidence in selected:
                    self._store(video, tag, score, evidence, force)
            self.jobs.update(job_id, position / total, f"分析标签 {position}/{total}")
        suffix = "；视觉模型未安装，已跳过画面标签" if visual_unavailable else ""
        self.jobs.update(job_id, 1, f"标签建议分析完成{suffix}")
