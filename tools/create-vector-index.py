#!/usr/bin/env python3
"""Explicit, restartable online migration. Never runs at application startup."""

import argparse
import configparser
from pathlib import Path

import psycopg
from psycopg import sql


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--postgres-conf", type=Path, required=True)
    parser.add_argument("--dimensions", type=int, default=512)
    args = parser.parse_args()
    if not 1 <= args.dimensions <= 2000:
        parser.error("HNSW vector dimensions must be between 1 and 2000")
    config = configparser.ConfigParser(interpolation=None)
    config.read_string("[postgres]\n" + args.postgres_conf.read_text())
    values = config["postgres"]
    with psycopg.connect(
        host=values["host"],
        port=values["port"],
        dbname=values["database"],
        user=values["username"],
        password=values["password"],
        sslmode=values.get("sslmode", "disable").lower(),
        autocommit=True,
    ) as conn:
        conn.execute("SET maintenance_work_mem = '64MB'")
        conn.execute("SET max_parallel_maintenance_workers = 0")
        conn.execute("SET lock_timeout = '5s'")
        name = f"idx_frames_embedding_hnsw_{args.dimensions}"
        existing = conn.execute("SELECT indisvalid FROM pg_index WHERE indexrelid=to_regclass(%s)", (name,)).fetchone()
        if existing and existing[0]:
            print("Index already valid:", name)
            return
        if existing:
            conn.execute(sql.SQL("DROP INDEX CONCURRENTLY {}").format(sql.Identifier(name)))
        conn.execute(
            sql.SQL(
                "CREATE INDEX CONCURRENTLY {} ON frames USING hnsw "
                "((embedding::vector({})) vector_cosine_ops) WITH (m=16, ef_construction=64) "
                "WHERE embedding IS NOT NULL AND vector_dims(embedding)={}"
            ).format(sql.Identifier(name), sql.Literal(args.dimensions), sql.Literal(args.dimensions))
        )
        print("Index ready:", name)


if __name__ == "__main__":
    main()
