from __future__ import annotations

import sqlite3
import uuid
from collections.abc import Iterable
from typing import Any

from .database import utcnow


def validate_tag_ids(conn: sqlite3.Connection, tag_ids: Iterable[str]) -> list[str]:
    selected = list(dict.fromkeys(str(value) for value in tag_ids))
    if not selected:
        return []
    placeholders = ",".join("?" for _ in selected)
    rows = conn.execute(
        f"SELECT t.id,t.group_id,g.selection_mode FROM tags t "
        f"JOIN tag_groups g ON g.id=t.group_id WHERE t.id IN ({placeholders})",
        selected,
    ).fetchall()
    if len(rows) != len(selected):
        raise KeyError([value for value in selected if value not in {str(row["id"]) for row in rows}])
    single_groups: set[str] = set()
    for row in rows:
        if row["selection_mode"] == "single":
            if row["group_id"] in single_groups:
                raise ValueError("单选分类组只能选择一个标签")
            single_groups.add(str(row["group_id"]))
    return selected


def apply_video_tags(
    conn: sqlite3.Connection,
    video_ids: Iterable[str],
    tag_ids: Iterable[str],
    *,
    append: bool = False,
) -> int:
    videos = list(dict.fromkeys(str(value) for value in video_ids))
    selected = validate_tag_ids(conn, tag_ids)
    if not videos or not selected:
        return 0
    placeholders = ",".join("?" for _ in selected)
    rows = conn.execute(
        f"SELECT t.id,t.group_id,g.selection_mode FROM tags t "
        f"JOIN tag_groups g ON g.id=t.group_id WHERE t.id IN ({placeholders})",
        selected,
    ).fetchall()
    single_groups = [str(row["group_id"]) for row in rows if row["selection_mode"] == "single"]
    for video_id in videos:
        if append:
            occupied = {
                str(row["group_id"])
                for row in conn.execute(
                    "SELECT t.group_id FROM video_tags vt JOIN tags t ON t.id=vt.tag_id "
                    "JOIN tag_groups g ON g.id=t.group_id WHERE vt.video_id=? AND g.selection_mode='single'",
                    (video_id,),
                ).fetchall()
            }
            additions = [
                str(row["id"])
                for row in rows
                if row["selection_mode"] != "single" or str(row["group_id"]) not in occupied
            ]
        else:
            additions = selected
        if single_groups and not append:
            group_placeholders = ",".join("?" for _ in single_groups)
            conn.execute(
                "DELETE FROM video_tags WHERE video_id=? AND tag_id IN ("
                f"SELECT id FROM tags WHERE group_id IN ({group_placeholders}))",
                (video_id, *single_groups),
            )
        conn.executemany(
            "INSERT OR IGNORE INTO video_tags(video_id,tag_id) VALUES(?,?)",
            ((video_id, tag_id) for tag_id in additions),
        )
    return len(videos)


def collection_tag_ids(conn: sqlite3.Connection, collection_id: str) -> list[str]:
    return [
        str(row["tag_id"])
        for row in conn.execute(
            "SELECT tag_id FROM collection_tags WHERE collection_id=? ORDER BY created_at,tag_id",
            (collection_id,),
        ).fetchall()
    ]


def set_collection_tags(conn: sqlite3.Connection, collection_id: str, tag_ids: Iterable[str]) -> int:
    if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
        raise LookupError(collection_id)
    selected = validate_tag_ids(conn, tag_ids)
    conn.execute("DELETE FROM collection_tags WHERE collection_id=?", (collection_id,))
    now = utcnow()
    conn.executemany(
        "INSERT INTO collection_tags(collection_id,tag_id,created_at) VALUES(?,?,?)",
        ((collection_id, tag_id, now) for tag_id in selected),
    )
    videos = _ordered_video_ids(conn, collection_id)
    apply_video_tags(conn, videos, selected)
    return len(videos)


def collection_by_name(conn: sqlite3.Connection, name: str) -> sqlite3.Row | None:
    return conn.execute("SELECT * FROM collections WHERE lower(name)=lower(?)", (name.strip(),)).fetchone()


def create_collection(
    conn: sqlite3.Connection,
    name: str,
    description: str = "",
) -> str:
    now = utcnow()
    collection_id = str(uuid.uuid4())
    conn.execute(
        "INSERT INTO collections(id,name,description,created_at,updated_at) VALUES(?,?,?,?,?)",
        (collection_id, name.strip(), description.strip(), now, now),
    )
    return collection_id


def get_or_create_collection(conn: sqlite3.Connection, name: str) -> str:
    row = collection_by_name(conn, name)
    return str(row["id"]) if row else create_collection(conn, name)


def _ensure_collection_items(conn: sqlite3.Connection, collection_id: str) -> None:
    """Import membership rows written by pre-v14 code or an old backup.

    ``collection_items`` is the canonical hierarchy.  ``collection_videos`` is
    deliberately kept as a flattened projection because older clients and the
    main video query use it efficiently.
    """
    rows = conn.execute(
        "SELECT cv.video_id,cv.position,cv.added_at FROM collection_videos cv "
        "LEFT JOIN collection_items ci ON ci.video_id=cv.video_id AND ci.collection_id=cv.collection_id "
        "WHERE cv.collection_id=? AND ci.id IS NULL ORDER BY cv.position,cv.added_at,cv.video_id",
        (collection_id,),
    ).fetchall()
    for row in rows:
        item_id = str(uuid.uuid5(uuid.NAMESPACE_URL, f"imagefind:collection-item:{collection_id}:{row['video_id']}"))
        conn.execute(
            "INSERT OR IGNORE INTO collection_items(id,collection_id,parent_id,kind,name,video_id,position,"
            "created_at,updated_at) VALUES(?,?,NULL,'video',NULL,?,?,?,?)",
            (item_id, collection_id, row["video_id"], int(row["position"] or 0), row["added_at"], row["added_at"]),
        )


def _item_rows(conn: sqlite3.Connection, collection_id: str) -> list[sqlite3.Row]:
    return conn.execute(
        "SELECT ci.*,coalesce(v.duration_ms,0) AS duration_ms FROM collection_items ci "
        "LEFT JOIN videos v ON v.id=ci.video_id WHERE ci.collection_id=? "
        "ORDER BY ci.position,ci.created_at,ci.id",
        (collection_id,),
    ).fetchall()


def _flatten_item_rows(conn: sqlite3.Connection, collection_id: str) -> list[sqlite3.Row]:
    rows = _item_rows(conn, collection_id)
    children: dict[str | None, list[sqlite3.Row]] = {}
    for row in rows:
        children.setdefault(str(row["parent_id"]) if row["parent_id"] else None, []).append(row)
    flattened: list[sqlite3.Row] = []
    visited: set[str] = set()

    def walk(parent_id: str | None) -> None:
        for row in children.get(parent_id, []):
            item_id = str(row["id"])
            if item_id in visited:
                continue
            visited.add(item_id)
            flattened.append(row)
            if row["kind"] == "group":
                walk(item_id)

    walk(None)
    # Corrupt/orphaned nodes must not make videos disappear.  Validation in the
    # write APIs prevents this path in normal operation.
    for row in rows:
        if str(row["id"]) not in visited:
            flattened.append(row)
    return flattened


def _sync_flat_projection(conn: sqlite3.Connection, collection_id: str) -> list[str]:
    videos = {}
    for row in _flatten_item_rows(conn, collection_id):
        if row["kind"] == "video":
            videos.setdefault(str(row["video_id"]), row)
    conn.execute("DELETE FROM collection_videos WHERE collection_id=?", (collection_id,))
    conn.executemany(
        "INSERT INTO collection_videos(collection_id,video_id,position,added_at) VALUES(?,?,?,?)",
        ((collection_id, row["video_id"], position, row["created_at"]) for position, row in enumerate(videos.values())),
    )
    return list(videos)


def _ordered_video_ids(conn: sqlite3.Connection, collection_id: str) -> list[str]:
    return [str(row["video_id"]) for row in _flatten_item_rows(conn, collection_id) if row["kind"] == "video"]


def _validate_parent(conn: sqlite3.Connection, collection_id: str, parent_id: str | None) -> sqlite3.Row | None:
    if parent_id is None:
        return None
    row = conn.execute(
        "SELECT * FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
        (parent_id, collection_id),
    ).fetchone()
    if not row:
        raise ValueError("目标分组不存在或不属于当前合集")
    return row


def _normalize_siblings(conn: sqlite3.Connection, collection_id: str, parent_id: str | None) -> None:
    condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"
    args: tuple[object, ...] = (collection_id,) if parent_id is None else (collection_id, parent_id)
    rows = conn.execute(
        f"SELECT id FROM collection_items WHERE collection_id=? AND {condition} ORDER BY position,created_at,id",
        args,
    ).fetchall()
    conn.executemany(
        "UPDATE collection_items SET position=? WHERE id=?",
        ((position, row["id"]) for position, row in enumerate(rows)),
    )


def collection_tree(conn: sqlite3.Connection, collection_id: str) -> list[dict[str, Any]]:
    rows = _item_rows(conn, collection_id)
    paths: dict[str, list[str]] = {}
    nodes: dict[str, dict[str, Any]] = {}
    child_rows: dict[str | None, list[sqlite3.Row]] = {}
    for row in rows:
        child_rows.setdefault(str(row["parent_id"]) if row["parent_id"] else None, []).append(row)

    def build(parent_id: str | None, prefix: list[str], ancestry: set[str]) -> list[dict[str, Any]]:
        result: list[dict[str, Any]] = []
        for row in child_rows.get(parent_id, []):
            item_id = str(row["id"])
            if item_id in ancestry:
                continue
            if row["kind"] == "group":
                path = [*prefix, str(row["name"])]
                children = build(item_id, path, ancestry | {item_id})
                node: dict[str, Any] = {
                    "id": item_id,
                    "collection_id": collection_id,
                    "parent_id": row["parent_id"],
                    "kind": "group",
                    "name": row["name"],
                    "position": int(row["position"]),
                    "path": path,
                    "children": children,
                    "video_count": sum(child["video_count"] if child["kind"] == "group" else 1 for child in children),
                    "duration_ms": sum(
                        child["duration_ms"] if child["kind"] == "group" else int(child.get("duration_ms") or 0)
                        for child in children
                    ),
                }
            else:
                path = list(prefix)
                paths[str(row["video_id"])] = path
                node = {
                    "id": item_id,
                    "collection_id": collection_id,
                    "parent_id": row["parent_id"],
                    "kind": "video",
                    "video_id": row["video_id"],
                    "position": int(row["position"]),
                    "path": path,
                    "duration_ms": int(row["duration_ms"] or 0),
                }
            nodes[item_id] = node
            result.append(node)
        return result

    return build(None, [], set())


def video_item_metadata(conn: sqlite3.Connection, collection_id: str) -> dict[str, dict[str, Any]]:
    result: dict[str, dict[str, Any]] = {}

    def visit(nodes: list[dict[str, Any]]) -> None:
        for node in nodes:
            if node["kind"] == "group":
                visit(node["children"])
            else:
                result[str(node["video_id"])] = {
                    "collection_item_id": node["id"],
                    "collection_parent_id": node["parent_id"],
                    "collection_path": node["path"],
                }

    visit(collection_tree(conn, collection_id))
    return result


def _refresh_collection(conn: sqlite3.Connection, collection_id: str) -> None:
    _ensure_collection_items(conn, collection_id)
    rows = _sync_flat_projection(conn, collection_id)
    cover = conn.execute("SELECT cover_video_id FROM collections WHERE id=?", (collection_id,)).fetchone()
    if not cover:
        return
    cover_video_id = cover["cover_video_id"]
    if not cover_video_id or cover_video_id not in rows:
        cover_video_id = rows[0] if rows else None
    conn.execute(
        "UPDATE collections SET cover_video_id=?,updated_at=? WHERE id=?",
        (cover_video_id, utcnow(), collection_id),
    )


def assign_videos(
    conn: sqlite3.Connection,
    collection_id: str | None,
    video_ids: Iterable[str],
    position: int | None = None,
    parent_id: str | None = None,
    *,
    append: bool = True,
    preserve_tags: bool = False,
    move_existing: bool = False,
) -> int:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    selected = list(dict.fromkeys(str(value) for value in video_ids))
    if collection_id is None:
        append = False
    if not selected:
        return 0
    placeholders = ",".join("?" for _ in selected)
    existing = {
        str(row["id"])
        for row in conn.execute(
            f"SELECT id FROM videos WHERE id IN ({placeholders}) ORDER BY id FOR UPDATE", sorted(selected)
        ).fetchall()
    }
    missing = [video_id for video_id in selected if video_id not in existing]
    if missing:
        raise KeyError(missing)
    if collection_id is not None:
        target = conn.execute("SELECT name FROM collections WHERE id=?", (collection_id,)).fetchone()
        if not target:
            raise LookupError(collection_id)
        _validate_parent(conn, collection_id, parent_id)
    legacy_memberships = conn.execute(
        f"SELECT DISTINCT collection_id FROM collection_videos WHERE video_id IN ({placeholders})",
        selected,
    ).fetchall()
    for row in legacy_memberships:
        _ensure_collection_items(conn, str(row["collection_id"]))
    membership_rows = conn.execute(
        f"SELECT id,video_id,collection_id,parent_id FROM collection_items "
        f"WHERE kind='video' AND video_id IN ({placeholders})",
        selected,
    ).fetchall()
    memberships = {
        str(row["video_id"]): row for row in membership_rows if not append or str(row["collection_id"]) == collection_id
    }
    membership_counts = {}
    for row in membership_rows:
        key = str(row["video_id"])
        membership_counts[key] = membership_counts.get(key, 0) + 1
    previous_ids = (
        {str(row["collection_id"]) for row in legacy_memberships}
        if not append
        else {str(row["collection_id"]) for row in memberships.values()}
    )
    moving = [
        video_id
        for video_id in selected
        if (not append or move_existing or memberships.get(video_id) is None)
        and (
            collection_id is None
            or (not append and membership_counts.get(video_id, 0) > 1)
            or memberships.get(video_id) is None
            or str(memberships[video_id]["collection_id"]) != collection_id
            or memberships[video_id]["parent_id"] != parent_id
            or position is not None
        )
    ]
    previous_parents: list[tuple[str, str | None]] = []
    for video_id in moving:
        membership = memberships.get(video_id)
        if membership:
            previous_parents.extend(
                (str(row["collection_id"]), str(row["parent_id"]) if row["parent_id"] else None)
                for row in membership_rows
                if str(row["video_id"]) == video_id and (not append or str(row["collection_id"]) == collection_id)
            )
            if not append:
                conn.execute("DELETE FROM collection_items WHERE video_id=?", (video_id,))
            else:
                conn.execute("DELETE FROM collection_items WHERE id=?", (membership["id"],))
    if moving:
        moving_placeholders = ",".join("?" for _ in moving)
        conn.execute(
            f"DELETE FROM collection_videos WHERE video_id IN ({moving_placeholders})"
            + (" AND collection_id=?" if append else ""),
            (*moving, collection_id) if append else moving,
        )
    for previous_collection, previous_parent in previous_parents:
        _normalize_siblings(conn, previous_collection, previous_parent)
    if collection_id is not None:
        condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"
        sibling_args: tuple[object, ...] = (collection_id,) if parent_id is None else (collection_id, parent_id)
        siblings = conn.execute(
            f"SELECT id FROM collection_items WHERE collection_id=? AND {condition} ORDER BY position,created_at,id",
            sibling_args,
        ).fetchall()
        insertion = len(siblings) if position is None else min(max(position, 0), len(siblings))
        for offset, row in enumerate(siblings[insertion:], start=insertion + len(moving)):
            conn.execute("UPDATE collection_items SET position=? WHERE id=?", (offset, row["id"]))
        now = utcnow()
        for offset, video_id in enumerate(moving):
            conn.execute(
                "INSERT INTO collection_items(id,collection_id,parent_id,kind,name,video_id,position,"
                "created_at,updated_at) "
                "VALUES(?,?,?,'video',NULL,?,?,?,?)",
                (str(uuid.uuid4()), collection_id, parent_id, video_id, insertion + offset, now, now),
            )
        _normalize_siblings(conn, collection_id, parent_id)
        apply_video_tags(conn, selected, collection_tag_ids(conn, collection_id), append=append or preserve_tags)
    for affected in previous_ids | ({collection_id} if collection_id else set()):
        _refresh_collection(conn, affected)
    return len(selected)


def create_group(
    conn: sqlite3.Connection,
    collection_id: str,
    name: str,
    parent_id: str | None = None,
    position: int | None = None,
) -> str:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
        raise LookupError(collection_id)
    _validate_parent(conn, collection_id, parent_id)
    cleaned = name.strip()
    if not cleaned:
        raise ValueError("分组名称不能为空")
    condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"
    args: tuple[object, ...] = (collection_id,) if parent_id is None else (collection_id, parent_id)
    siblings = conn.execute(
        f"SELECT id FROM collection_items WHERE collection_id=? AND {condition} ORDER BY position,created_at,id",
        args,
    ).fetchall()
    insertion = len(siblings) if position is None else min(max(position, 0), len(siblings))
    for new_position, row in enumerate(siblings[insertion:], start=insertion + 1):
        conn.execute("UPDATE collection_items SET position=? WHERE id=?", (new_position, row["id"]))
    item_id = str(uuid.uuid4())
    now = utcnow()
    conn.execute(
        "INSERT INTO collection_items(id,collection_id,parent_id,kind,name,video_id,position,created_at,updated_at) "
        "VALUES(?,?,?,'group',?,NULL,?,?,?)",
        (item_id, collection_id, parent_id, cleaned, insertion, now, now),
    )
    _refresh_collection(conn, collection_id)
    return item_id


def rename_group(conn: sqlite3.Connection, collection_id: str, group_id: str, name: str) -> None:
    cleaned = name.strip()
    if not cleaned:
        raise ValueError("分组名称不能为空")
    if not conn.execute(
        "UPDATE collection_items SET name=?,updated_at=? WHERE id=? AND collection_id=? AND kind='group'",
        (cleaned, utcnow(), group_id, collection_id),
    ).rowcount:
        raise LookupError(group_id)
    _refresh_collection(conn, collection_id)


def _available_group_name(
    conn: sqlite3.Connection,
    collection_id: str,
    parent_id: str | None,
    name: str,
    exclude_id: str | None = None,
) -> str:
    condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"

    def occupied(candidate: str) -> bool:
        args: tuple[object, ...] = (
            (collection_id, candidate, exclude_id or "")
            if parent_id is None
            else (collection_id, parent_id, candidate, exclude_id or "")
        )
        return bool(
            conn.execute(
                f"SELECT 1 FROM collection_items WHERE collection_id=? AND {condition} "
                "AND kind='group' AND lower(name)=lower(?) AND id<>?",
                args,
            ).fetchone()
        )

    if not occupied(name):
        return name
    suffix = 2
    candidate = f"{name} ({suffix})"
    while occupied(candidate):
        suffix += 1
        candidate = f"{name} ({suffix})"
    return candidate


def delete_group(conn: sqlite3.Connection, collection_id: str, group_id: str) -> int:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    group = conn.execute(
        "SELECT * FROM collection_items WHERE id=? AND collection_id=? AND kind='group'",
        (group_id, collection_id),
    ).fetchone()
    if not group:
        raise LookupError(group_id)
    parent_id = str(group["parent_id"]) if group["parent_id"] else None
    children = conn.execute(
        "SELECT id,kind,name FROM collection_items WHERE parent_id=? ORDER BY position,created_at,id",
        (group_id,),
    ).fetchall()
    if children:
        sibling_condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"
        sibling_args: tuple[object, ...] = (
            (len(children) - 1, collection_id, int(group["position"]), group_id)
            if parent_id is None
            else (len(children) - 1, collection_id, parent_id, int(group["position"]), group_id)
        )
        conn.execute(
            f"UPDATE collection_items SET position=position+? WHERE collection_id=? AND {sibling_condition} "
            "AND position>? AND id<>?",
            sibling_args,
        )
    for offset, child in enumerate(children):
        promoted_name = child["name"]
        if child["kind"] == "group":
            promoted_name = _available_group_name(conn, collection_id, parent_id, str(child["name"]), str(child["id"]))
        conn.execute(
            "UPDATE collection_items SET parent_id=?,name=?,position=?,updated_at=? WHERE id=?",
            (
                parent_id,
                promoted_name,
                int(group["position"]) + offset,
                utcnow(),
                child["id"],
            ),
        )
    conn.execute("DELETE FROM collection_items WHERE id=?", (group_id,))
    _normalize_siblings(conn, collection_id, parent_id)
    _refresh_collection(conn, collection_id)
    return len(children)


def move_item(
    conn: sqlite3.Connection,
    collection_id: str,
    item_id: str,
    parent_id: str | None,
    position: int,
) -> None:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    item = conn.execute(
        "SELECT * FROM collection_items WHERE id=? AND collection_id=?", (item_id, collection_id)
    ).fetchone()
    if not item:
        raise LookupError(item_id)
    _validate_parent(conn, collection_id, parent_id)
    if item_id == parent_id:
        raise ValueError("分组不能移动到自身")
    if item["kind"] == "group" and parent_id:
        descendants = conn.execute(
            "WITH RECURSIVE descendants(id) AS (SELECT id FROM collection_items WHERE parent_id=? "
            "UNION ALL SELECT ci.id FROM collection_items ci JOIN descendants d ON ci.parent_id=d.id) "
            "SELECT 1 FROM descendants WHERE id=? LIMIT 1",
            (item_id, parent_id),
        ).fetchone()
        if descendants:
            raise ValueError("分组不能移动到自己的下级")
    old_parent = str(item["parent_id"]) if item["parent_id"] else None
    conn.execute("UPDATE collection_items SET position=2147483647 WHERE id=?", (item_id,))
    _normalize_siblings(conn, collection_id, old_parent)
    condition = "parent_id IS NULL" if parent_id is None else "parent_id=?"
    args: tuple[object, ...] = (collection_id,) if parent_id is None else (collection_id, parent_id)
    siblings = conn.execute(
        f"SELECT id FROM collection_items WHERE collection_id=? AND {condition} AND id<>? "
        "ORDER BY position,created_at,id",
        (*args, item_id),
    ).fetchall()
    insertion = min(max(position, 0), len(siblings))
    conn.execute(
        "UPDATE collection_items SET parent_id=?,position=?,updated_at=? WHERE id=?",
        (parent_id, insertion, utcnow(), item_id),
    )
    _normalize_siblings(conn, collection_id, parent_id)
    _refresh_collection(conn, collection_id)


def reorder_videos(conn: sqlite3.Connection, collection_id: str, video_ids: Iterable[str]) -> int:
    ordered = list(str(value) for value in video_ids)
    if len(ordered) != len(set(ordered)):
        raise ValueError("合集排序不能包含重复视频")
    rows = _item_rows(conn, collection_id)
    if any(row["kind"] == "group" or row["parent_id"] is not None for row in rows):
        raise ValueError("分层合集请使用节点移动接口调整顺序")
    current = _ordered_video_ids(conn, collection_id)
    if set(ordered) != set(current) or len(ordered) != len(current):
        raise ValueError("排序列表必须完整包含合集中的全部视频")
    for position, video_id in enumerate(ordered):
        conn.execute(
            "UPDATE collection_items SET position=? WHERE video_id=? AND collection_id=?",
            (position, video_id, collection_id),
        )
    _refresh_collection(conn, collection_id)
    return len(ordered)


def merge_collections(conn: sqlite3.Connection, source_id: str, target_id: str) -> int:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    if source_id == target_id:
        return 0
    source = conn.execute("SELECT id FROM collections WHERE id=?", (source_id,)).fetchone()
    target = conn.execute("SELECT name FROM collections WHERE id=?", (target_id,)).fetchone()
    if not source or not target:
        raise LookupError(source_id if not source else target_id)
    source_rules = conn.execute(
        "SELECT ct.tag_id,t.group_id,g.selection_mode FROM collection_tags ct "
        "JOIN tags t ON t.id=ct.tag_id JOIN tag_groups g ON g.id=t.group_id "
        "WHERE ct.collection_id=? ORDER BY ct.created_at,ct.tag_id",
        (source_id,),
    ).fetchall()
    target_rules = conn.execute(
        "SELECT ct.tag_id,t.group_id,g.selection_mode FROM collection_tags ct "
        "JOIN tags t ON t.id=ct.tag_id JOIN tag_groups g ON g.id=t.group_id "
        "WHERE ct.collection_id=? ORDER BY ct.created_at,ct.tag_id",
        (target_id,),
    ).fetchall()
    target_single_groups = {str(row["group_id"]) for row in target_rules if row["selection_mode"] == "single"}
    merged_rules = [str(row["tag_id"]) for row in target_rules]
    merged_rules.extend(
        str(row["tag_id"])
        for row in source_rules
        if row["selection_mode"] != "single" or str(row["group_id"]) not in target_single_groups
    )
    set_collection_tags(conn, target_id, merged_rules)
    source_videos = _ordered_video_ids(conn, source_id)
    _ensure_collection_items(conn, target_id)
    _ensure_collection_items(conn, source_id)
    target_roots = conn.execute(
        "SELECT id,name FROM collection_items WHERE collection_id=? AND parent_id IS NULL "
        "ORDER BY position,created_at,id",
        (target_id,),
    ).fetchall()
    used_names = {str(row["name"]).casefold() for row in target_roots if row["name"]}
    source_roots = conn.execute(
        "SELECT * FROM collection_items WHERE collection_id=? AND parent_id IS NULL ORDER BY position,created_at,id",
        (source_id,),
    ).fetchall()
    for offset, row in enumerate(source_roots, start=len(target_roots)):
        if row["kind"] == "group" and str(row["name"]).casefold() in used_names:
            base = str(row["name"])
            suffix = 2
            candidate = f"{base} ({suffix})"
            while candidate.casefold() in used_names:
                suffix += 1
                candidate = f"{base} ({suffix})"
            conn.execute("UPDATE collection_items SET name=? WHERE id=?", (candidate, row["id"]))
            used_names.add(candidate.casefold())
        conn.execute("UPDATE collection_items SET position=? WHERE id=?", (offset, row["id"]))
    conn.execute(
        "DELETE FROM collection_items WHERE collection_id=? AND video_id IN (SELECT "
        "video_id FROM collection_items WHERE collection_id=? AND video_id IS NOT "
        "NULL)",
        (source_id, target_id),
    )
    conn.execute("UPDATE collection_items SET collection_id=? WHERE collection_id=?", (target_id, source_id))
    if source_videos:
        now = utcnow()
        conn.executemany(
            "INSERT INTO video_metadata(video_id,series,updated_at) VALUES(?,?,?) "
            "ON CONFLICT(video_id) DO UPDATE SET series=excluded.series,updated_at=excluded.updated_at",
            ((video_id, str(target["name"]), now) for video_id in source_videos),
        )
        apply_video_tags(conn, source_videos, collection_tag_ids(conn, target_id))
    conn.execute("DELETE FROM collections WHERE id=?", (source_id,))
    _refresh_collection(conn, target_id)
    return len(source_videos)


def dissolve_collection(conn: sqlite3.Connection, collection_id: str) -> int:
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
    video_ids = _ordered_video_ids(conn, collection_id)
    result = conn.execute("DELETE FROM collections WHERE id=?", (collection_id,))
    if not result.rowcount:
        raise LookupError(collection_id)
    return len(video_ids)
