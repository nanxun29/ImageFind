"""Transactional operations on collection references, never physical media."""

from __future__ import annotations

from .collections import (
    _available_group_name,
    _ensure_collection_items,
    _normalize_siblings,
    _refresh_collection,
    _validate_parent,
    assign_videos,
    create_group,
    move_item,
)


def detach_videos(conn, collection_id, video_ids):
    for video_id in video_ids:
        conn.execute("DELETE FROM collection_items WHERE collection_id=? AND video_id=?", (collection_id, video_id))
        conn.execute("DELETE FROM collection_videos WHERE collection_id=? AND video_id=?", (collection_id, video_id))
    _refresh_collection(conn, collection_id)


def operate(conn, *, action, source_collection_id, item_ids, target_collection_id=None, target_parent_id=None):
    if action not in {"copy", "move"}:
        raise ValueError("未知合集操作")
    if not target_collection_id and (action == "copy" or target_parent_id):
        raise ValueError("未归类目录不能接收复制引用")
    for cid in {source_collection_id, target_collection_id} - {None}:
        if not conn.execute("SELECT 1 FROM collections WHERE id=?", (cid,)).fetchone():
            raise LookupError("合集不存在")
        _ensure_collection_items(conn, cid)
    if target_collection_id:
        _validate_parent(conn, target_collection_id, target_parent_id)
    rows = [
        dict(row)
        for row in conn.execute(
            "SELECT * FROM collection_items WHERE collection_id=? ORDER BY position,created_at,id",
            (source_collection_id,),
        ).fetchall()
    ]
    if source_collection_id is None:
        if not target_collection_id:
            raise ValueError("请先选择目标合集")
        placeholders = ",".join("?" for _ in item_ids)
        unassigned = conn.execute(
            f"SELECT id FROM videos WHERE id IN ({placeholders}) "
            "AND NOT EXISTS(SELECT 1 FROM collection_videos cv WHERE cv.video_id=videos.id) ORDER BY id FOR UPDATE",
            item_ids,
        ).fetchall()
        rows = [{"id": row["id"], "kind": "video", "video_id": row["id"], "parent_id": None} for row in unassigned]
    by_id = {row["id"]: row for row in rows}
    chosen = set(item_ids)
    if chosen - by_id.keys():
        raise LookupError("部分条目已不存在，请刷新")

    # Selecting a parent and a child must not perform the operation twice.
    def ancestors(row):
        seen = set()
        while row.get("parent_id") in by_id:
            parent = row["parent_id"]
            if parent in seen:
                raise ValueError("分组结构存在循环")
            seen.add(parent)
            row = by_id[parent]
        return seen

    roots = [row for row in rows if row["id"] in chosen and not (ancestors(row) & chosen)]
    if source_collection_id == target_collection_id and target_parent_id:
        target = by_id[target_parent_id]
        if ({target_parent_id} | ancestors(target)) & {row["id"] for row in roots if row["kind"] == "group"}:
            raise ValueError("分组不能复制或移动到自身或下级")
    result = {"completed": [], "skipped": [], "conflicts": []}

    def transfer(row, parent):
        if row["kind"] == "video":
            existing = (
                None
                if not target_collection_id
                else conn.execute(
                    "SELECT id,parent_id FROM collection_items WHERE collection_id=? AND video_id=?",
                    (target_collection_id, row["video_id"]),
                ).fetchone()
            )
            if action == "copy" and existing:
                result["skipped"].append(row["id"])
                return
            if target_collection_id:
                assign_videos(
                    conn,
                    target_collection_id,
                    [row["video_id"]],
                    parent_id=parent,
                    append=True,
                    move_existing=action == "move",
                )
            if action == "move" and source_collection_id and source_collection_id != target_collection_id:
                detach_videos(conn, source_collection_id, [row["video_id"]])
            result["completed"].append(row["id"])
            return
        if action == "move" and source_collection_id == target_collection_id:
            name = _available_group_name(conn, target_collection_id, parent, row["name"], row["id"])
            conn.execute("UPDATE collection_items SET name=? WHERE id=?", (name, row["id"]))
            move_item(conn, source_collection_id, row["id"], parent, 2147483647)
            result["completed"].append(row["id"])
            return
        dest = None
        if target_collection_id:
            name = _available_group_name(conn, target_collection_id, parent, row["name"], "")
            dest = create_group(conn, target_collection_id, name, parent)
            conn.execute(
                'INSERT INTO collection_covers(target_id,collection_id,group_id,path,version) '
                'SELECT ?,?,?,path,version FROM collection_covers WHERE target_id=? AND path IS NOT NULL',
                (dest, target_collection_id, dest, row['id']),
            )
        for child in rows:
            if child["parent_id"] == row["id"]:
                transfer(child, dest)
        if action == "move":
            conn.execute(
                "DELETE FROM collection_items WHERE id=? AND collection_id=?", (row["id"], source_collection_id)
            )
        result["completed"].append(row["id"])

    for row in roots:
        transfer(row, target_parent_id)
    for cid in {source_collection_id, target_collection_id} - {None}:
        parents = conn.execute(
            "SELECT DISTINCT parent_id FROM collection_items WHERE collection_id=?", (cid,)
        ).fetchall()
        for row in parents:
            _normalize_siblings(conn, cid, row["parent_id"])
        _refresh_collection(conn, cid)
    return result
