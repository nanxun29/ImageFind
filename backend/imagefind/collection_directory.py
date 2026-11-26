"""Immediate-child collection browsing; the flat compatibility projection is unchanged."""

from __future__ import annotations

import base64
import hashlib
import json
import re


def natural_key(value):
    return [(1, int(part)) if part.isdigit() else (0, part.casefold()) for part in re.split(r"(\d+)", value or "")]


def page_slice(items, *, scope, cursor=None, limit=60):
    revision = hashlib.sha256(json.dumps([scope, items], sort_keys=True, default=str).encode()).hexdigest()
    offset = 0
    if cursor:
        try:
            saved = json.loads(base64.urlsafe_b64decode(cursor.encode()))
            offset = saved["offset"]
            if not isinstance(offset, int) or offset < 0:
                raise ValueError()
        except Exception as exc:
            raise ValueError("分页标记无效，请刷新") from exc
        if saved.get("revision") != revision:
            raise RuntimeError("目录内容已变化，请刷新后继续")
    more = offset + limit < len(items)
    next_cursor = (
        base64.urlsafe_b64encode(
            json.dumps(
                {
                    "revision": revision,
                    "offset": offset + limit,
                }
            ).encode()
        ).decode()
        if more
        else None
    )
    return items[offset : offset + limit], next_cursor


def directory(
    conn, collection_id, parent_id=None, sort="default", descending=False, media_type="all", cursor=None, limit=60
):
    collection = conn.execute("SELECT * FROM collections WHERE id=?", (collection_id,)).fetchone()
    if not collection:
        raise LookupError("合集不存在")
    rows = conn.execute(
        "SELECT ci.*,v.media_type,v.available,coalesce(vm.title,v.display_name) AS title,"
        "v.updated_at AS media_updated_at,vc.version AS media_cover_version,"
        "(SELECT f.id FROM frames f WHERE f.video_id=v.id ORDER BY "
        "(f.id=v.auto_cover_frame_id) DESC NULLS LAST,f.timestamp_ms,f.id LIMIT 1) AS frame_id,"
        "cc.version AS cover_version FROM collection_items ci LEFT JOIN videos v ON v.id=ci.video_id "
        "LEFT JOIN video_metadata vm ON vm.video_id=v.id LEFT JOIN video_covers vc ON vc.video_id=v.id "
        "LEFT JOIN collection_covers cc ON cc.target_id=ci.id WHERE ci.collection_id=? "
        "ORDER BY ci.position,ci.created_at,ci.id",
        (collection_id,),
    ).fetchall()
    by_id = {str(row["id"]): dict(row) for row in rows}
    if parent_id and (parent_id not in by_id or by_id[parent_id]["kind"] != "group"):
        raise LookupError("分组不存在")
    children = {}
    for row in by_id.values():
        children.setdefault(row["parent_id"], []).append(row)
    breadcrumbs = []
    ancestor = parent_id
    seen = set()
    while ancestor:
        if ancestor in seen or ancestor not in by_id:
            raise ValueError("分组路径无效")
        seen.add(ancestor)
        row = by_id[ancestor]
        breadcrumbs.append({"id": ancestor, "name": row["name"]})
        ancestor = row["parent_id"]
    breadcrumbs.reverse()
    summaries = {}
    # Iterative post-order also handles deeply nested imported directories.
    stack = [(row, False) for row in reversed(children.get(None, []))]
    visited = set()
    while stack:
        row, expanded = stack.pop()
        key = str(row["id"])
        if not expanded:
            if key in visited:
                continue
            visited.add(key)
            stack.append((row, True))
            stack.extend((child, False) for child in reversed(children.get(key, [])))
            continue
        custom = row["cover_version"]
        if row["kind"] == "group":
            subs = [summaries[c["id"]] for c in children.get(key, []) if c["id"] in summaries]
            count = sum(c["video_count"] for c in subs)
            thumbnail = next((c["thumbnail_url"] for c in subs if c["thumbnail_url"]), None)
            if custom:
                thumbnail = f"/api/v1/collections/{collection_id}/cover?group_id={key}&v={custom}"
        else:
            count = int(bool(row["available"]))
            thumbnail = (
                f"/api/v1/videos/{row['video_id']}/cover?v={row['media_cover_version']}"
                if row["media_cover_version"]
                else f"/api/v1/frames/{row['frame_id']}/thumbnail"
                if row["frame_id"]
                else None
            )
            if not row["available"]:
                thumbnail = None
        summaries[key] = {
            "id": key,
            "parent_id": row["parent_id"],
            "kind": row["kind"],
            "name": row["name"] if row["kind"] == "group" else row["title"],
            "video_id": row["video_id"],
            "media_type": row["media_type"],
            "position": row["position"],
            "created_at": row["created_at"],
            "updated_at": row["media_updated_at"] or row["updated_at"],
            "video_count": count,
            "thumbnail_url": thumbnail,
        }
    items = [
        summaries[r["id"]]
        for r in children.get(parent_id, [])
        if r["id"] in summaries
        and (r["kind"] == "group" or (r["available"] and (media_type == "all" or r["media_type"] == media_type)))
    ]
    if sort != "default":
        field = {"name": "name", "added": "created_at", "updated": "updated_at"}[sort]

        def key(item):
            value = natural_key(item[field]) if sort == "name" else item[field]
            return value, item["id"]

        groups = sorted((i for i in items if i["kind"] == "group"), key=key, reverse=descending)
        media = sorted((i for i in items if i["kind"] != "group"), key=key, reverse=descending)
        items = groups + media
    page, next_cursor = page_slice(
        items, scope=[collection_id, parent_id, sort, descending, media_type], cursor=cursor, limit=limit
    )
    return {
        "collection": dict(collection),
        "parent_id": parent_id,
        "breadcrumbs": breadcrumbs,
        "items": page,
        "total": len(items),
        "next_cursor": next_cursor,
    }


SUBTREE = """WITH RECURSIVE subtree AS (
 SELECT id,video_id FROM collection_items WHERE collection_id=? AND parent_id IS NOT DISTINCT FROM ?
 UNION SELECT ci.id,ci.video_id FROM collection_items ci JOIN subtree s ON ci.parent_id=s.id
) """
