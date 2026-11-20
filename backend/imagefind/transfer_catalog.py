"""Logical collection directories used by the direct transfer client."""

import json

from .collections import _ensure_collection_items, _validate_parent, assign_videos, create_collection, create_group
from .remote import safe_relative_path


def validate_destination(conn, collection_id, parent_id):
    if not collection_id:
        if parent_id:
            raise ValueError("分组必须属于合集")
        return
    if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
        raise ValueError("目标合集已删除，请重新选择")
    _validate_parent(conn, collection_id, parent_id)


def apply_registration_destination(conn, registration_id, video_id, *, explicit=False, legacy=False):
    row = conn.execute(
        "SELECT payload_json FROM direct_transfer_records WHERE id=? AND status='registered' FOR UPDATE",
        (registration_id,),
    ).fetchone()
    if not row:
        return
    payload = json.loads(row["payload_json"])
    if payload.get("organization_status") and not explicit:
        return
    target = payload.get("destination") or {}
    collection, parent = target.get("collection_id"), target.get("parent_id")
    try:
        validate_destination(conn, collection, parent)
        already_in_target = collection and not explicit and conn.execute(
            "SELECT 1 FROM collection_items WHERE video_id=? AND collection_id=? "
            "AND parent_id IS NOT DISTINCT FROM ?",
            (video_id, collection, parent),
        ).fetchone()
        if already_in_target:
            payload["organization_status"] = "completed"
        elif legacy and conn.execute(
            "SELECT 1 FROM collection_items WHERE video_id=? AND "
            "(collection_id<>? OR parent_id IS DISTINCT FROM ?)",
            (video_id, collection or "", parent),
        ).fetchone():
            payload["organization_status"] = "needs_destination"
            payload["organization_error"] = "视频已有其他归属，请确认目标"
        elif collection:
            if not explicit and conn.execute(
                "SELECT 1 FROM collection_videos WHERE video_id=? AND collection_id<>?",
                (video_id, collection),
            ).fetchone():
                payload["organization_status"] = "needs_destination"
                payload["organization_error"] = "视频已有其他合集归属，请确认目标"
            else:
                assign_videos(conn, collection, [video_id], parent_id=parent, append=True, move_existing=True)
        elif target.get("detach_all") and not legacy:
            assign_videos(conn, None, [video_id])
        payload.setdefault("organization_status", "completed")
    except (ValueError, LookupError):
        payload["organization_status"] = "needs_destination"
        payload["organization_error"] = "目标合集或分组已删除，请重新选择归属"
    conn.execute(
        "UPDATE direct_transfer_records SET payload_json=? WHERE id=?",
        (json.dumps(payload), registration_id),
    )


def resolve_directories(service, body):
    service.source(body["source_id"])
    collection, parent = body.get("collection_id"), body.get("parent_id")
    result = {}
    with service.app.db.transaction() as conn:
        # Serialize creation so concurrent imports reuse the same logical nodes.
        conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("transfer-catalog",))
        validate_destination(conn, collection, parent)
        for raw in body["paths"]:
            path = safe_relative_path(raw)
            cid, pid = collection, parent
            parts = path.split("/") if path else []
            if not cid and parts:
                name = parts.pop(0)
                found = conn.execute("SELECT id FROM collections WHERE lower(name)=lower(?)", (name,)).fetchone()
                cid = found["id"] if found else create_collection(conn, name, "")
            for name in parts:
                found = conn.execute(
                    "SELECT id FROM collection_items WHERE collection_id=? AND kind='group' "
                    "AND parent_id IS NOT DISTINCT FROM ? AND name=? ORDER BY created_at,id LIMIT 1",
                    (cid, pid, name),
                ).fetchone()
                pid = found["id"] if found else create_group(conn, cid, name, pid)
            result[raw] = {"collection_id": cid, "parent_id": pid}
    return {"directories": result}


def directory(service, source_id, collection_id=None, parent_id=None, q="", offset=0, limit=50, media_type="video"):
    service.source(source_id)
    limit, offset = min(max(limit, 1), 100), max(offset, 0)
    with service.app.db.transaction() as conn:
        validate_destination(conn, collection_id, parent_id)
        if collection_id:
            _ensure_collection_items(conn, collection_id)
        conditions = ["v.source_id=?", "v.available=1"]
        args = [source_id]
        if media_type not in {"all", "video", "image"}:
            raise ValueError("媒体类型无效")
        if media_type != "all":
            conditions.append("v.media_type=?")
            args.append(media_type)
        if q.strip():
            conditions.append("coalesce(nullif(vm.title,''),v.display_name) ILIKE ?")
            args.append("%" + q.strip() + "%")
        elif collection_id:
            conditions.append(
                "EXISTS(SELECT 1 FROM collection_items ci WHERE ci.video_id=v.id "
                "AND ci.collection_id=? AND ci.parent_id IS NOT DISTINCT FROM ?)"
            )
            args.extend([collection_id, parent_id])
        else:
            conditions.append("NOT EXISTS(SELECT 1 FROM collection_videos cv WHERE cv.video_id=v.id)")
        where = " AND ".join(conditions)
        nodes = []
        if not q.strip():
            if collection_id:
                groups = conn.execute(
                    "SELECT id,name FROM collection_items WHERE collection_id=? AND kind='group' "
                    "AND parent_id IS NOT DISTINCT FROM ? ORDER BY position,created_at,id",
                    (collection_id, parent_id),
                ).fetchall()
                nodes = [dict(r, kind="group", collection_id=collection_id, parent_id=r["id"]) for r in groups]
            else:
                groups = conn.execute(
                    "SELECT c.id,c.name,(SELECT count(*) FROM collection_videos cv JOIN videos v ON v.id=cv.video_id "
                    "WHERE cv.collection_id=c.id AND v.source_id=? AND v.available=1) AS video_count "
                    "FROM collections c ORDER BY c.name,c.id",
                    (source_id,),
                ).fetchall()
                nodes = [dict(r, kind="collection", collection_id=r["id"], parent_id=None) for r in groups]
        folder_count = len(nodes)
        folders = nodes[offset : offset + limit]
        video_limit = limit - len(folders)
        video_offset = max(0, offset - folder_count)
        rows = conn.execute(
            "SELECT v.id,v.display_name,v.size_bytes,v.duration_ms,v.media_type,v.mime_type,vm.title,"
            "(SELECT version FROM video_covers WHERE video_id=v.id) AS cover_version,"
            "(SELECT id FROM frames WHERE video_id=v.id ORDER BY "
            "(id=v.auto_cover_frame_id) DESC NULLS LAST,timestamp_ms LIMIT 1) AS "
            "frame_id,"
            "(SELECT string_agg(c.name,' / ' ORDER BY c.name) FROM collection_videos cv "
            "JOIN collections c ON c.id=cv.collection_id WHERE cv.video_id=v.id) AS "
            "location "
            "FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id WHERE "
            + where
            + " ORDER BY v.created_at DESC,v.id LIMIT ? OFFSET ?",
            [*args, video_limit + 1, video_offset],
        ).fetchall()
        nodes = folders
        for row in rows[:video_limit]:
            item = dict(row)
            membership = conn.execute(
                "SELECT id FROM collection_items WHERE collection_id=? AND video_id=?",
                (collection_id, item["id"]),
            ).fetchone() if collection_id else None
            item["item_id"] = membership["id"] if membership else None
            item.update(kind=item["media_type"], name=item["title"] or item["display_name"], video_id=item["id"])
            item["thumbnail_url"] = (
                f"/api/v1/videos/{item['id']}/cover?v={item['cover_version']}"
                if item["cover_version"]
                else f"/api/v1/frames/{item['frame_id']}/thumbnail"
                if item["frame_id"]
                else None
            )
            nodes.append(item)
    return {
        "items": nodes,
        "more": offset + len(folders) < folder_count or len(rows) > video_limit,
        "next_offset": offset + len(nodes),
    }
