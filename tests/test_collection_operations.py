"""Reference operations run real SQL; PostgreSQL locking is tested separately."""

import sqlite3

import pytest
from imagefind.collection_operations import detach_videos, operate
from imagefind.collections import assign_videos, create_group, dissolve_collection
from imagefind.database import Database


class UnitConnection(sqlite3.Connection):
    def execute(self, sql, parameters=()):
        if 'pg_advisory_xact_lock' in sql:
            return super().execute('SELECT 1')
        return super().execute(sql.replace(" FOR UPDATE", ""), parameters)


@pytest.fixture
def conn():
    value = sqlite3.connect(":memory:", factory=UnitConnection)
    value.row_factory = sqlite3.Row
    value.executescript("""
        PRAGMA foreign_keys=ON;
        CREATE TABLE videos(id TEXT PRIMARY KEY,duration_ms INTEGER);
        CREATE TABLE collections(id TEXT PRIMARY KEY,name TEXT,description TEXT DEFAULT '',
          cover_video_id TEXT,created_at TEXT,updated_at TEXT);
        CREATE TABLE collection_items(id TEXT PRIMARY KEY,
          collection_id TEXT REFERENCES collections(id) ON DELETE CASCADE,
          parent_id TEXT REFERENCES collection_items(id) ON DELETE CASCADE,
          kind TEXT,name TEXT,video_id TEXT,position INTEGER,created_at TEXT,updated_at TEXT,
          UNIQUE(collection_id,video_id));
        CREATE TABLE collection_videos(collection_id TEXT REFERENCES collections(id) ON DELETE CASCADE,
          video_id TEXT,position INTEGER,added_at TEXT,PRIMARY KEY(collection_id,video_id));
        CREATE TABLE collection_tags(collection_id TEXT,tag_id TEXT,created_at TEXT);
        CREATE TABLE collection_covers(target_id TEXT PRIMARY KEY,collection_id TEXT,
          group_id TEXT,path TEXT,version TEXT,pending_version TEXT);
        CREATE TABLE video_metadata(video_id TEXT PRIMARY KEY,series TEXT,updated_at TEXT);
        INSERT INTO videos VALUES('v',1000),('w',2000);
        INSERT INTO collections(id,name) VALUES('a','A'),('b','B'),('c','C');
        INSERT INTO video_metadata VALUES('v','Original series','');
    """)
    yield value
    value.close()


def item(conn, cid, vid="v"):
    return conn.execute("SELECT id FROM collection_items WHERE collection_id=? AND video_id=?", (cid, vid)).fetchone()[
        0
    ]


def memberships(conn, vid="v"):
    return {r[0] for r in conn.execute("SELECT collection_id FROM collection_videos WHERE video_id=?", (vid,))}


def test_copy_and_scoped_move_keep_other_references_and_metadata(conn):
    assign_videos(conn, "a", ["v"])
    source = item(conn, "a")
    result = operate(conn, action="copy", source_collection_id="a", item_ids=[source], target_collection_id="b")
    assert result["completed"] == [source]
    assert memberships(conn) == {"a", "b"}
    assert conn.execute("SELECT series FROM video_metadata WHERE video_id='v'").fetchone()[0] == "Original series"
    operate(conn, action="move", source_collection_id="a", item_ids=[source], target_collection_id="c")
    assert memberships(conn) == {"b", "c"}
    detach_videos(conn, "b", ["v"])
    assert memberships(conn) == {"c"}
    assert conn.execute("SELECT 1 FROM videos WHERE id='v'").fetchone()


def test_duplicate_copy_skips_and_move_repositions_target(conn):
    assign_videos(conn, "a", ["v"])
    assign_videos(conn, "b", ["v"], append=True)
    folder = create_group(conn, "b", "目标")
    source = item(conn, "a")
    result = operate(conn, action="copy", source_collection_id="a", item_ids=[source], target_collection_id="b")
    assert result["skipped"] == [source]
    operate(
        conn,
        action="move",
        source_collection_id="a",
        item_ids=[source],
        target_collection_id="b",
        target_parent_id=folder,
    )
    assert memberships(conn) == {"b"}
    assert conn.execute("SELECT parent_id FROM collection_items WHERE id=?", (item(conn, "b"),)).fetchone()[0] == folder


def test_recursive_group_copy_renames_and_filters_nested_selection(conn):
    root = create_group(conn, "a", "旅程")
    child = create_group(conn, "a", "第一天", root)
    assign_videos(conn, "a", ["v"], parent_id=child)
    create_group(conn, "b", "旅程")
    operate(
        conn, action="copy", source_collection_id="a", item_ids=[root, child, item(conn, "a")], target_collection_id="b"
    )
    assert memberships(conn) == {"a", "b"}
    target = conn.execute(
        "SELECT id,name FROM collection_items WHERE collection_id='b' AND parent_id IS NULL ORDER BY created_at DESC,id"
    ).fetchall()
    assert {r["name"] for r in target} == {"旅程", "旅程 (2)"}
    assert (
        conn.execute("SELECT count(*) FROM collection_items WHERE collection_id='b' AND video_id='v'").fetchone()[0]
        == 1
    )


def test_cycles_and_unclassified_copy_are_rejected(conn):
    root = create_group(conn, "a", "顶层")
    child = create_group(conn, "a", "下级", root)
    for action in ["copy", "move"]:
        with pytest.raises(ValueError, match="自身或下级"):
            operate(
                conn,
                action=action,
                source_collection_id="a",
                item_ids=[root],
                target_collection_id="a",
                target_parent_id=child,
            )
    with pytest.raises(ValueError, match="复制引用"):
        operate(conn, action="copy", source_collection_id="a", item_ids=[root])


def test_dissolve_does_not_detach_other_collections(conn):
    assign_videos(conn, "a", ["v"])
    assign_videos(conn, "b", ["v"], append=True)
    dissolve_collection(conn, "a")
    assert memberships(conn) == {"b"}


def test_old_flat_backup_builds_membership_for_each_collection(conn):
    conn.executemany("INSERT INTO collection_videos VALUES(?, 'v', 0, '')", [("a",), ("b",)])
    Database._migrate_collection_items_v14(conn)
    assert conn.execute("SELECT count(*) FROM collection_items WHERE video_id='v'").fetchone()[0] == 2
    Database._migrate_collection_items_v14(conn)
    assert conn.execute("SELECT count(*) FROM collection_items WHERE video_id='v'").fetchone()[0] == 2


def test_unclassified_video_can_be_copied_into_collection(conn):
    operate(conn, action="copy", source_collection_id=None, item_ids=["v"], target_collection_id="a")
    assert memberships(conn) == {"a"}
    with pytest.raises(LookupError):
        operate(conn, action="copy", source_collection_id=None, item_ids=["v"], target_collection_id="b")
