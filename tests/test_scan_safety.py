from __future__ import annotations

from types import SimpleNamespace

import pytest
from imagefind.database import Database, utcnow
from imagefind.jobs import JobQueue
from imagefind.scanner import Scanner, ScanSafetyError
from imagefind.sources import SourceItem


def item(key: str, fingerprint: str = "unchanged") -> SourceItem:
    return SourceItem(key, key, f"https://dav.example/{key}", 123, None, None, fingerprint)


@pytest.fixture
def library(tmp_path):
    db = Database(tmp_path / "data" / "postgresql")
    db.initialize()
    with db.transaction() as conn:
        conn.execute(
            "INSERT INTO sources(id,kind,name,config_json,created_at,updated_at,last_scan_at) "
            "VALUES('source','webdav','test','{}',?,?,?)",
            (utcnow(), utcnow(), "previous-success"),
        )
    jobs = JobQueue(db)
    connector = SimpleNamespace(items=lambda: iter(()))
    scanner = Scanner(
        db, SimpleNamespace(connector=lambda _: connector), jobs, SimpleNamespace(delete_video=lambda _: None)
    )

    def seed(count: int, *, available=1, status="indexed", indexed="unchanged", error=None):
        with db.transaction() as conn:
            for index in range(count):
                conn.execute(
                    "INSERT INTO videos(id,source_id,source_key,display_name,location,fingerprint,"
                    "indexed_fingerprint,available,status,error,created_at,updated_at) "
                    "VALUES(?,'source',?,?,?,'unchanged',?,?,?,?,?,?)",
                    (
                        str(index),
                        f"{index}.mp4",
                        f"{index}.mp4",
                        "old-location",
                        indexed,
                        available,
                        status,
                        error,
                        utcnow(),
                        utcnow(),
                    ),
                )

    def rows():
        with db.read() as conn:
            return {row["id"]: dict(row) for row in conn.execute("SELECT * FROM videos").fetchall()}

    yield SimpleNamespace(db=db, jobs=jobs, scanner=scanner, connector=connector, seed=seed, rows=rows)
    db.close()


@pytest.mark.parametrize("available", [0, 1])
def test_empty_scan_preserves_existing_library(library, available):
    library.seed(642, available=available, status="offline" if not available else "indexed")
    before = library.rows()
    with pytest.raises(ScanSafetyError, match="本次发现 0 个"):
        library.scanner.scan("scan", "source")
    assert library.rows() == before
    with library.db.read() as conn:
        source = conn.execute("SELECT * FROM sources").fetchone()
    assert source["status"] == "error"
    assert "已有资源 642 个" in source["last_error"]
    assert source["last_scan_at"] == "previous-success"


def test_first_empty_scan_succeeds(library):
    library.scanner.scan("scan", "source")
    with library.db.read() as conn:
        source = conn.execute("SELECT * FROM sources").fetchone()
    assert source["status"] == "idle"
    assert source["last_error"] is None
    assert source["last_scan_at"] != "previous-success"


@pytest.mark.parametrize("total,missing,protected", [(50, 10, True), (51, 10, False), (40, 9, False), (100, 21, True)])
def test_removal_guard_boundaries(library, total, missing, protected):
    library.seed(total)
    library.connector.items = lambda: (item(f"{i}.mp4") for i in range(missing, total))
    if protected:
        with pytest.raises(ScanSafetyError, match=f"拟离线 {missing} 个"):
            library.scanner.scan("scan", "source")
    else:
        library.scanner.scan("scan", "source")
    rows = library.rows()
    assert sum(row["available"] for row in rows.values()) == (total if protected else total - missing)
    assert all(rows[str(i)]["status"] == ("indexed" if protected else "offline") for i in range(missing))


def test_new_discoveries_do_not_dilute_missing_ratio_and_get_jobs(library):
    library.seed(50)
    library.connector.items = lambda: (item(f"{i}.mp4") for i in range(10, 150))
    with pytest.raises(ScanSafetyError):
        library.scanner.scan("scan", "source")
    assert sum(row["available"] for row in library.rows().values()) == 150
    with library.db.read() as conn:
        assert conn.execute("SELECT count(*) FROM jobs WHERE kind='index_video'").fetchone()[0] == 100


@pytest.mark.parametrize(
    "indexed,error,fingerprint,status,job_count",
    [
        ("unchanged", None, "unchanged", "indexed", 0),
        ("unchanged", "OCR unavailable", "unchanged", "partial", 0),
        (None, None, "unchanged", "pending", 1),
        ("unchanged", None, "changed", "pending", 1),
    ],
)
def test_rediscovery_restores_status_and_reuses_index(library, indexed, error, fingerprint, status, job_count):
    library.seed(1, available=0, status="offline", indexed=indexed, error=error)
    library.connector.items = lambda: iter([item("0.mp4", fingerprint)])
    library.scanner.scan("scan", "source")
    row = library.rows()["0"]
    assert row["available"] == 1
    assert row["status"] == status
    assert row["error"] == error
    assert row["indexed_fingerprint"] == indexed
    with library.db.read() as conn:
        assert conn.execute("SELECT count(*) FROM jobs WHERE kind='index_video'").fetchone()[0] == job_count


def test_partial_listing_failure_does_not_hide_unseen_resources(library):
    library.seed(110)

    def broken_listing():
        for index in range(100):
            yield item(f"{index}.mp4", "changed")
        raise RuntimeError("remote directory failed")

    library.connector.items = broken_listing
    with pytest.raises(RuntimeError, match="remote directory failed"):
        library.scanner.scan("scan", "source")
    assert all(row["available"] for row in library.rows().values())
    with library.db.read() as conn:
        assert conn.execute("SELECT count(*) FROM jobs WHERE kind='index_video'").fetchone()[0] == 100
        assert conn.execute("SELECT last_scan_at FROM sources").fetchone()[0] == "previous-success"


def test_tombstones_are_not_revived_or_counted_as_existing_library(library):
    library.seed(1, available=0, status="offline")
    with library.db.transaction() as conn:
        conn.execute(
            "INSERT INTO video_tombstones(source_id,source_key,display_name,source_deleted,deleted_at) "
            "VALUES('source','0.mp4','0.mp4',0,?)",
            (utcnow(),),
        )
    library.connector.items = lambda: iter([item("0.mp4")])
    library.scanner.scan("scan", "source")
    assert library.rows()["0"]["available"] == 0
    library.connector.items = lambda: iter(())
    library.scanner.scan("scan", "source")


def test_ingest_guards_exempt_resources_from_removal(library):
    library.seed(50)
    with library.db.transaction() as conn:
        conn.execute(
            "INSERT INTO uploads(id,source_id,relative_path,target_key,filename,size_bytes,chunk_size,total_chunks,"
            "temp_path,created_at,updated_at,expires_at) "
            "VALUES('test','source','','0.mp4','0.mp4',123,123,1,'unused',?,?,?)",
            (utcnow(), utcnow(), "2099-01-01T00:00:00+00:00"),
        )
        for index in range(10):
            conn.execute(
                "INSERT INTO ingest_guards(source_id,target_key,upload_id,created_at) VALUES('source',?,'test',?)",
                (f"{index}.mp4", utcnow()),
            )
    library.connector.items = lambda: (item(f"{i}.mp4") for i in range(10, 50))
    library.scanner.scan("scan", "source")
    assert all(row["available"] for row in library.rows().values())


def test_connector_failure_sets_source_error(library):
    def failed_connector(_):
        raise RuntimeError("cannot connect")

    library.scanner.sources.connector = failed_connector
    with pytest.raises(RuntimeError, match="cannot connect"):
        library.scanner.scan("scan", "source")
    with library.db.read() as conn:
        assert conn.execute("SELECT status,last_error FROM sources").fetchone() == ("error", "cannot connect")
