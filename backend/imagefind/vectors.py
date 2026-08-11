from __future__ import annotations

import array
import math
from dataclasses import dataclass
from typing import Literal

from .database import Database

Collection = Literal["frames", "faces"]


def pack_vector(vector: list[float]) -> bytes:
    return array.array("f", vector).tobytes()


def unpack_vector(blob: bytes | None) -> list[float]:
    if not blob:
        return []
    values = array.array("f")
    values.frombytes(blob)
    return values.tolist()


def normalize(vector: list[float]) -> list[float]:
    norm = math.sqrt(sum(value * value for value in vector))
    return [value / norm for value in vector] if norm else vector


def cosine(left: list[float], right: list[float]) -> float:
    if len(left) != len(right) or not left:
        return -1.0
    return sum(a * b for a, b in zip(left, right, strict=True))


@dataclass(slots=True)
class VectorHit:
    id: str
    score: float
    payload: dict


class PgVectorStore:
    """Store semantic vectors in PostgreSQL via pgvector."""

    def __init__(self, db: Database):
        self.db = db

    def ensure(self, collection: Collection, dimensions: int) -> None:
        return None

    def upsert(self, collection: Collection, item_id: str, vector: list[float], payload: dict) -> None:
        table = "frames" if collection == "frames" else "faces"
        literal = "[" + ",".join(f"{value:.9g}" for value in vector) + "]"
        with self.db.transaction() as conn:
            conn.execute(
                f"UPDATE {table} SET vector_blob=?, embedding=?::vector WHERE id=?",
                (pack_vector(vector), literal, item_id),
            )

    def delete_video(self, video_id: str) -> None:
        return None

    def search(
        self,
        collection: Collection,
        vector: list[float],
        limit: int,
        source_ids: list[str] | None = None,
        video_ids: list[str] | None = None,
    ) -> list[VectorHit]:
        table = "frames" if collection == "frames" else "faces"
        literal = "[" + ",".join(f"{value:.9g}" for value in vector) + "]"
        filter_args: list[object] = []
        where = "t.embedding IS NOT NULL AND v.available=1"
        if source_ids:
            placeholders = ",".join("?" for _ in source_ids)
            where += f" AND v.source_id IN ({placeholders})"
            filter_args.extend(source_ids)
        if video_ids:
            placeholders = ",".join("?" for _ in video_ids)
            where += f" AND t.video_id IN ({placeholders})"
            filter_args.extend(video_ids)
        # The first vector placeholder is in SELECT, before all WHERE filter
        # placeholders.  Preserve SQL placeholder order for psycopg.
        args: list[object] = [literal, *filter_args, literal, limit]
        with self.db.read() as conn:
            rows = conn.execute(
                f"SELECT t.id,t.video_id,1 - (t.embedding <=> ?::vector) AS score "
                f"FROM {table} t JOIN videos v ON v.id=t.video_id WHERE {where} "
                "ORDER BY t.embedding <=> ?::vector LIMIT ?",
                args,
            ).fetchall()
        return [VectorHit(row["id"], float(row["score"] or 0), {"video_id": row["video_id"]}) for row in rows]


def make_vector_store(db: Database):
    return PgVectorStore(db)
