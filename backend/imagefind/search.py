from __future__ import annotations

import base64
import json
import threading
import time
import uuid
from collections import defaultdict
from pathlib import Path

from PIL import Image

from .ai import EmbeddingService, ModelUnavailable, difference_hash, hash_similarity
from .database import Database
from .search_timing import measure, search_trace
from .text import chinese_variants, normalize_text, search_tokens

_RRF_CONSTANT = 60


def _image_hash_bonus(rank: int, similarity: float) -> float:
    # A matching hash can move a frame at most two image ranks. Keep the
    # first vector match ahead of hash-only promotions in image-only search.
    promoted_rank = max(1.5, rank - 2)
    return similarity * max(
        0.0, 1 / (_RRF_CONSTANT + promoted_rank) - 1 / (_RRF_CONSTANT + rank)
    )


def _short_exact_query(text: str) -> bool:
    compact = "".join(character for character in text.strip() if character.isalnum())
    cjk_count = sum("\u3400" <= character <= "\u9fff" for character in compact)
    return bool(compact) and (
        (cjk_count == len(compact) and cjk_count < 2) or (cjk_count == 0 and len(compact) < 3)
    )


class SearchService:
    def __init__(self, db: Database, embeddings: EmbeddingService, vectors):
        self.db = db
        self.embeddings = embeddings
        self.vectors = vectors
        self._session_guard = threading.Lock()
        self._sessions: dict[str, tuple[float, str, list[dict]]] = {}

    @staticmethod
    def _cursor(session_id: str, offset: int) -> str:
        raw = json.dumps([session_id, offset], separators=(",", ":")).encode()
        return base64.urlsafe_b64encode(raw).decode().rstrip("=")

    @staticmethod
    def _decode_cursor(cursor: str | None) -> tuple[str, int] | None:
        if not cursor:
            return None
        try:
            padded = cursor + "=" * (-len(cursor) % 4)
            value = json.loads(base64.urlsafe_b64decode(padded).decode())
            if not isinstance(value, list) or len(value) != 2:
                return None
            return str(value[0]), max(0, int(value[1]))
        except (ValueError, TypeError, UnicodeDecodeError, json.JSONDecodeError):
            return None

    def _cached_page(self, cursor: str | None, limit: int, owner: str = "admin") -> dict | None:
        decoded = self._decode_cursor(cursor)
        if decoded is None:
            return None
        session_id, offset = decoded
        now = time.monotonic()
        with self._session_guard:
            session = self._sessions.get(session_id)
            if session is None or session[0] <= now:
                self._sessions.pop(session_id, None)
                raise ValueError("搜索结果已过期，请重新搜索")
            if session[1] != owner:
                raise ValueError("搜索结果已过期，请重新搜索")
            items = session[2]
        page = [dict(item) for item in items[offset : offset + limit]]
        next_cursor = self._cursor(session_id, offset + limit) if offset + limit < len(items) else None
        return {"items": page, "next_cursor": next_cursor, "total_candidates": len(items)}

    def _store_page(self, items: list[dict], limit: int, owner: str = "admin") -> dict:
        now = time.monotonic()
        session_id = uuid.uuid4().hex
        with self._session_guard:
            self._sessions = {key: value for key, value in self._sessions.items() if value[0] > now}
            while len(self._sessions) >= 32:
                oldest = min(self._sessions, key=lambda key: self._sessions[key][0])
                self._sessions.pop(oldest, None)
            self._sessions[session_id] = (now + 300, owner, [dict(item) for item in items])
        page = [dict(item) for item in items[:limit]]
        next_cursor = self._cursor(session_id, limit) if limit < len(items) else None
        return {"items": page, "next_cursor": next_cursor, "total_candidates": len(items)}

    def _semantic(self, text: str | None, image_path: Path | None, source_ids: list[str] | None) -> list[str]:
        rankings: list[list[str]] = []
        if text:
            try:
                vector = self.embeddings.encode_text(text)
                rankings.append([hit.id for hit in self.vectors.search("frames", vector, 300, source_ids)])
            except ModelUnavailable:
                pass
        if image_path:
            with measure("image_encoding_ms"):
                vector = self.embeddings.encode_image(image_path)
            rankings.append([hit.id for hit in self.vectors.search("frames", vector, 500, source_ids)])
        return [item for ranking in rankings for item in ranking]

    def _text_rankings(
        self,
        text: str,
        source_ids: list[str] | None,
        kinds: set[str],
    ) -> tuple[dict[str, list[str]], dict[str, list[dict]]]:
        variants = chinese_variants(text)
        variant_tokens = [search_tokens(value) for value in variants]
        variant_tokens = [tokens for tokens in variant_tokens if tokens]
        if not variant_tokens:
            return {}, {}

        def quote(token: str) -> str:
            return f"'{token.replace(chr(39), chr(39) * 2)}'"

        partial_query = " | ".join(
            quote(token) for token in dict.fromkeys(token for tokens in variant_tokens for token in tokens)
        )
        complete_query = " | ".join(f"({' & '.join(quote(token) for token in tokens)})" for tokens in variant_tokens)
        with self.db.read() as conn:
            frame_ids: dict[str, list[str]] = defaultdict(list)
            match_details: dict[str, list[dict]] = defaultdict(list)
            # Each recognition kind owns its candidate budget.  A library with
            # hundreds of OCR rows can therefore no longer evict every subtitle
            # hit before the Python-side result merger sees it.
            for kind in sorted(kinds):
                phrase_checks = " OR ".join("lower(e.raw_text) LIKE ?" for _ in variants)
                args: list[object] = [
                    *(f"%{value}%" for value in variants),
                    complete_query,
                    partial_query,
                    kind,
                    partial_query,
                ]
                source_filter = ""
                if source_ids:
                    source_filter = f" AND v.source_id IN ({','.join('?' for _ in source_ids)})"
                    args.extend(source_ids)
                rows = conn.execute(
                    "WITH matched AS MATERIALIZED (SELECT e.id,e.video_id,e.frame_id,"
                    "e.start_ms,e.end_ms,e.kind,e.raw_text,"
                    f"CASE WHEN ({phrase_checks}) THEN 3 "
                    "WHEN e.search_vector @@ to_tsquery('simple',?) THEN 2 ELSE 1 END AS match_tier,"
                    "ts_rank_cd(e.search_vector,to_tsquery('simple',?)) AS rank "
                    "FROM text_entries e JOIN videos v ON v.id=e.video_id "
                    "WHERE e.kind=? AND e.search_vector @@ to_tsquery('simple',?) AND v.available=1 "
                    + source_filter
                    + " ORDER BY match_tier DESC,rank DESC,e.start_ms,e.id LIMIT 500) "
                    "SELECT e.*,coalesce(e.frame_id,nearest.id) AS resolved_frame_id FROM matched e "
                    "LEFT JOIN LATERAL (SELECT f.id FROM frames f WHERE e.frame_id IS NULL AND f.video_id=e.video_id "
                    "ORDER BY abs(f.timestamp_ms-e.start_ms),f.id LIMIT 1) nearest ON TRUE "
                    "ORDER BY e.match_tier DESC,e.rank DESC,e.start_ms,e.id",
                    args,
                ).fetchall()
                for row in rows:
                    frame_id = row["resolved_frame_id"]
                    if frame_id:
                        frame_ids[row["kind"]].append(frame_id)
                        detail_type = "metadata" if row["kind"] in {"filename", "path"} else row["kind"]
                        if len(match_details[frame_id]) < 3:
                            match_details[frame_id].append(
                                {
                                    "type": detail_type,
                                    "text": row["raw_text"],
                                    "start_ms": row["start_ms"],
                                    "end_ms": row["end_ms"],
                                }
                            )
        return dict(frame_ids), dict(match_details)

    def _person_ranking(self, text: str, source_ids: list[str] | None, *, exact: bool = False) -> list[str]:
        normalized = normalize_text(text)
        if not normalized:
            return []
        args: list[object] = [normalized, text.strip()] if exact else [f"%{normalized}%", f"%{normalized}%"]
        source_filter = ""
        if source_ids:
            source_filter = f" AND v.source_id IN ({','.join('?' for _ in source_ids)})"
            args.extend(source_ids)
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT DISTINCT f.frame_id FROM people p JOIN faces f ON f.person_id=p.id "
                "JOIN videos v ON v.id=f.video_id WHERE p.is_named=1 AND p.hidden=0 "
                + (
                    "AND (p.normalized_name = ? OR lower(p.name) = lower(?)) AND v.available=1 "
                    if exact
                    else "AND (p.normalized_name ILIKE ? OR p.name ILIKE ?) AND v.available=1 "
                )
                + source_filter
                + " LIMIT 500",
                args,
            ).fetchall()
        return [row["frame_id"] for row in rows]

    def _metadata_ranking(self, text: str, source_ids: list[str] | None, *, exact: bool = False) -> list[str]:
        value = text.strip()
        if not value:
            return []
        pattern = value if exact else f"%{value}%"
        args: list[object] = [pattern] * (3 if exact else 7)
        source_filter = ""
        if source_ids:
            source_filter = f" AND v.source_id IN ({','.join('?' for _ in source_ids)})"
            args.extend(source_ids)
        with self.db.read() as conn:
            condition = (
                "(lower(coalesce(vm.title,''))=lower(?) OR lower(coalesce(a.name,''))=lower(?) "
                "OR lower(coalesce(t.name,''))=lower(?))"
                if exact
                else "(coalesce(vm.title,'') ILIKE ? OR coalesce(vm.catalog_code,'') ILIKE ? "
                "OR coalesce(vm.studio,'') ILIKE ? OR coalesce(vm.series,'') ILIKE ? "
                "OR coalesce(vm.description,'') ILIKE ? OR coalesce(a.name,'') ILIKE ? "
                "OR coalesce(t.name,'') ILIKE ?)"
            )
            rows = conn.execute(
                "SELECT DISTINCT (SELECT f.id FROM frames f WHERE f.video_id=v.id ORDER BY f.timestamp_ms LIMIT 1) "
                "AS frame_id FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                "LEFT JOIN video_actors va ON va.video_id=v.id LEFT JOIN actors a ON a.id=va.actor_id "
                "LEFT JOIN video_tags vt ON vt.video_id=v.id LEFT JOIN tags t ON t.id=vt.tag_id "
                "WHERE v.available=1 AND " + condition + source_filter + " LIMIT 500",
                args,
            ).fetchall()
        return [row["frame_id"] for row in rows if row["frame_id"]]

    @staticmethod
    def _rrf(rankings: list[list[str]], constant: int = _RRF_CONSTANT) -> dict[str, float]:
        scores: dict[str, float] = defaultdict(float)
        for ranking in rankings:
            seen: set[str] = set()
            for rank, item_id in enumerate(ranking, 1):
                if item_id in seen:
                    continue
                seen.add(item_id)
                scores[item_id] += 1 / (constant + rank)
        return scores

    def search(self, **kwargs) -> dict:
        with search_trace():
            result = self._search(**kwargs)
        if _short_exact_query(kwargs.get("text") or ""):
            result["query_notice"] = (
                "关键词过短，仅进行精确人物、标签和标题匹配；搜索文字/OCR 至少输入 2 个汉字或 3 个拉丁字符。"
            )
        return result

    def _search(
        self,
        *,
        text: str | None,
        image_path: Path | None,
        source_ids: list[str] | None,
        min_duration_ms: int | None,
        max_duration_ms: int | None,
        min_width: int | None,
        has_people: bool | None,
        tag_ids: list[str] | None,
        sort: str,
        limit: int,
        cursor: str | None,
        recognition_types: list[str] | None = None,
        owner: str = "admin",
        snapshot: bool = False,
        media_type: str = "video",
    ) -> dict:
        if not text and not image_path:
            raise ValueError("文字和图片至少提供一项")
        if cursor:
            cached = self._cached_page(cursor, limit, owner)
            if cached is not None:
                return cached
        rankings: list[list[str]] = []
        match_sources: dict[str, set[str]] = defaultdict(set)
        match_details: dict[str, list[dict]] = defaultdict(list)
        allowed_types = set(recognition_types or ("visual", "ocr", "person", "subtitle", "metadata"))
        supported_types = {"visual", "ocr", "person", "subtitle", "metadata"}
        if not allowed_types <= supported_types:
            raise ValueError("搜索识别类型无效")

        def add_ranking(name: str, ranking: list[str]) -> None:
            if not ranking:
                return
            rankings.append(ranking)
            for frame_id in ranking:
                match_sources[frame_id].add(name)

        if text:
            short_exact = _short_exact_query(text)
            text_kinds = set()
            if "ocr" in allowed_types and not short_exact:
                text_kinds.add("ocr")
            if "subtitle" in allowed_types and not short_exact:
                text_kinds.add("subtitle")
            if "metadata" in allowed_types and not short_exact:
                text_kinds.update(("filename", "path"))
            with measure("text_matching_ms"):
                text_rankings, text_details = self._text_rankings(text, source_ids, text_kinds)
            for frame_id, details in text_details.items():
                match_details[frame_id].extend(details)
            for kind, ranking in text_rankings.items():
                add_ranking(kind, ranking)
            if "person" in allowed_types:
                person = self._person_ranking(text, source_ids, exact=short_exact)
                add_ranking("person", person)
            if "metadata" in allowed_types:
                add_ranking("metadata", self._metadata_ranking(text, source_ids, exact=short_exact))
            if "visual" in allowed_types and not short_exact:
                try:
                    with measure("text_encoding_ms"):
                        vector = self.embeddings.encode_text(text)
                    add_ranking(
                        "semantic",
                        [hit.id for hit in self.vectors.search("frames", vector, 500, source_ids)],
                    )
                except ModelUnavailable:
                    pass
        query_hash = None
        image_ranks: dict[str, int] = {}
        if image_path:
            if "visual" not in allowed_types:
                raise ValueError("以图搜索必须启用画面语义类型")
            with Image.open(image_path) as image:
                query_hash = difference_hash(image)
            with measure("image_encoding_ms"):
                vector = self.embeddings.encode_image(image_path)
            image_hits = self.vectors.search("frames", vector, 800, source_ids)
            image_ranks = {hit.id: rank for rank, hit in enumerate(image_hits, 1)}
            add_ranking("image", list(image_ranks))
        merge_started = time.perf_counter()
        scores = self._rrf(rankings)
        if not scores:
            return {"items": [], "next_cursor": None, "total_candidates": 0}
        ids = list(scores)
        placeholders = ",".join("?" for _ in ids)
        args: list[object] = ids
        where = [f"f.id IN ({placeholders})", "v.available=1"]
        if media_type not in {"all", "video", "image"}:
            raise ValueError("媒体类型无效")
        if media_type != "all":
            where.append("v.media_type=?")
            args.append(media_type)
        if min_duration_ms is not None:
            where.append("v.duration_ms>=?")
            args.append(min_duration_ms)
        if max_duration_ms is not None:
            where.append("v.duration_ms<=?")
            args.append(max_duration_ms)
        if min_width is not None:
            where.append("coalesce(v.width,0)>=?")
            args.append(min_width)
        if has_people is not None:
            expression = (
                "(EXISTS(SELECT 1 FROM faces sf WHERE sf.video_id=v.id) "
                "OR EXISTS(SELECT 1 FROM video_actors sva WHERE sva.video_id=v.id))"
            )
            where.append(expression if has_people else f"NOT {expression}")
        if tag_ids:
            where.append(
                f"EXISTS(SELECT 1 FROM video_tags svt WHERE svt.video_id=v.id "
                f"AND svt.tag_id IN ({','.join('?' for _ in tag_ids)}))"
            )
            args.extend(tag_ids)
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT f.id AS frame_id,f.timestamp_ms,f.segment_start_ms,f.segment_end_ms,"
                "f.thumbnail_path,f.perceptual_hash,v.id AS video_id,coalesce(vm.title,v.display_name) AS display_name,"
                "vm.catalog_code,v.source_key,"
                "v.duration_ms,v.width,v.height,v.source_id,v.updated_at,v.media_type,"
                "s.name AS source_name,s.kind AS source_kind "
                "FROM frames f JOIN videos v ON v.id=f.video_id JOIN sources s ON s.id=v.source_id "
                "LEFT JOIN video_metadata vm ON vm.video_id=v.id WHERE " + " AND ".join(where),
                args,
            ).fetchall()
        candidates = []
        for row in rows:
            item = dict(row)
            score = scores[item["frame_id"]]
            image_rank = image_ranks.get(item["frame_id"])
            if query_hash and image_rank is not None:
                similarity = hash_similarity(query_hash, item["perceptual_hash"])
                if similarity >= 0.75:
                    score += _image_hash_bonus(image_rank, similarity)
                    item["near_duplicate"] = True
            item["score"] = score
            item["match_sources"] = sorted(match_sources[item["frame_id"]])
            item["match_details"] = match_details[item["frame_id"]][:3]
            timed = next(
                (detail for detail in item["match_details"] if detail["end_ms"] > detail["start_ms"]),
                None,
            )
            if timed:
                item["timestamp_ms"] = timed["start_ms"]
                item["segment_start_ms"] = timed["start_ms"]
                item["segment_end_ms"] = timed["end_ms"]
            candidates.append(item)
        if sort == "newest":
            candidates.sort(key=lambda item: item.get("updated_at") or "", reverse=True)
        elif sort == "duration":
            candidates.sort(key=lambda item: item.get("duration_ms") or 0, reverse=True)
        else:
            candidates.sort(key=lambda item: item["score"], reverse=True)

        # Merge near-adjacent hits from the same video while preserving separate scenes.
        merged: list[dict] = []
        by_video: dict[str, list[int]] = defaultdict(list)
        for item in candidates:
            duplicate = False
            for position in by_video[item["video_id"]]:
                prior = merged[position]
                if abs(prior["timestamp_ms"] - item["timestamp_ms"]) <= 10000:
                    prior["segment_start_ms"] = min(prior["segment_start_ms"], item["segment_start_ms"])
                    prior["segment_end_ms"] = max(prior["segment_end_ms"], item["segment_end_ms"])
                    prior["match_sources"] = sorted(set(prior["match_sources"]) | set(item["match_sources"]))
                    known = {
                        (detail["type"], detail["text"], detail["start_ms"], detail["end_ms"])
                        for detail in prior["match_details"]
                    }
                    for detail in item["match_details"]:
                        key = (detail["type"], detail["text"], detail["start_ms"], detail["end_ms"])
                        if key not in known and len(prior["match_details"]) < 3:
                            prior["match_details"].append(detail)
                            known.add(key)
                    duplicate = True
                    break
            if not duplicate:
                by_video[item["video_id"]].append(len(merged))
                merged.append(item)
        if sort == "newest":
            merged.sort(key=lambda item: item.get("updated_at") or "", reverse=True)
        elif sort == "duration":
            merged.sort(key=lambda item: item.get("duration_ms") or 0, reverse=True)
        else:
            merged.sort(key=lambda item: item["score"], reverse=True)
        for item in merged:
            item["thumbnail_url"] = f"/api/v1/frames/{item['frame_id']}/thumbnail"
            item["preview_url"] = (
                f"/api/v1/media/{item['video_id']}/preview" if item["media_type"] == "image" else None
            )
            item["playback_url"] = (
                None if item["media_type"] == "image" else f"/api/v1/videos/{item['video_id']}/stream"
            )
            item.pop("thumbnail_path", None)
            item.pop("perceptual_hash", None)
        from .search_timing import timings

        if timings.get() is not None:
            timings.get()["result_merge_ms"] = (time.perf_counter() - merge_started) * 1000
        if snapshot:
            return {"items": merged, "next_cursor": None, "total_candidates": len(merged)}
        return self._store_page(merged, limit, owner)
