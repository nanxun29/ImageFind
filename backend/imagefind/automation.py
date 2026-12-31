"""Explicit allowlist for direct REST automation tokens."""

import hashlib
import json
import logging
import re
from datetime import UTC, datetime, timedelta

from fastapi import HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.routing import APIRoute

logger = logging.getLogger(__name__)

MEDIA_DOWNLOAD_SCOPE = "media:download"

ROUTES_BY_SCOPE = {
    MEDIA_DOWNLOAD_SCOPE: (
        "GET /v1/videos/{video_id}/download",
        "HEAD /v1/videos/{video_id}/download",
    ),
    "catalog:read": (
        "GET /v1/duplicate-suggestions",
        "GET /v1/faces/{face_id}/thumbnail",
        "GET /v1/frames/{frame_id}/thumbnail",
        "GET /v1/videos",
        "GET /v1/videos/page",
        "GET /v1/videos/{video_id}",
        "GET /v1/videos/{video_id}/cover",
        "GET /v1/videos/{video_id}/cover/candidates",
        "GET /v1/videos/{video_id}/cover/pending",
        "GET /v1/videos/{video_id}/markers",
        "GET /v1/videos/{video_id}/reference-frames",
    ),
    "catalog:write": (
        "DELETE /v1/videos/{video_id}/cover",
        "DELETE /v1/videos/{video_id}/markers/{marker_id}",
        "PATCH /v1/videos/{video_id}/markers/{marker_id}",
        "PATCH /v1/videos/{video_id}/metadata",
        "POST /v1/duplicate-suggestions/analyze",
        "POST /v1/duplicate-suggestions/{suggestion_id}/dismiss",
        "POST /v1/videos/{video_id}/cover",
        "POST /v1/videos/{video_id}/cover/preview",
        "POST /v1/videos/{video_id}/markers",
    ),
    "collections:read": (
        "GET /v1/collections/{collection_id}/directory",
        "GET /v1/collections/{collection_id}/cover",
        "GET /v1/collections/{collection_id}/cover/candidates",
        "GET /v1/collections/{collection_id}/cover/pending",
        "GET /v1/collections",
        "GET /v1/collections/{collection_id}",
        "GET /v1/collections/{collection_id}/tags",
        "GET /v1/collections/{collection_id}/unassigned-videos",
    ),
    "collections:write": (
        "POST /v1/collections/{collection_id}/cover",
        "DELETE /v1/collections/{collection_id}/cover",
        "DELETE /v1/collections/{collection_id}",
        "DELETE /v1/collections/{collection_id}/groups/{group_id}",
        "DELETE /v1/collections/{collection_id}/videos/{video_id}",
        "PATCH /v1/collections/{collection_id}",
        "PATCH /v1/collections/{collection_id}/groups/{group_id}",
        "PATCH /v1/collections/{collection_id}/items/{item_id}/move",
        "PATCH /v1/collections/{collection_id}/videos/order",
        "POST /v1/collections",
        "POST /v1/collections/operations",
        "POST /v1/collections/{collection_id}/groups",
        "POST /v1/collections/{collection_id}/videos",
        "PUT /v1/collections/{collection_id}/tags",
    ),
    "jobs:read": (
        "GET /v1/jobs",
        "GET /v1/jobs/{job_id}",
    ),
    "jobs:write": (
        "DELETE /v1/jobs/{job_id}",
        "POST /v1/index/reconcile",
        "POST /v1/jobs/bulk-actions",
        "POST /v1/jobs/purge",
        "POST /v1/jobs/retry-failed",
        "POST /v1/jobs/{job_id}/cancel",
        "POST /v1/jobs/{job_id}/retry",
        "POST /v1/sources/{source_id}/scan",
        "POST /v1/videos/{video_id}/reference-frames/index",
    ),
    "people:read": (
        "GET /v1/actors",
        "GET /v1/actors/page",
        "GET /v1/people",
        "GET /v1/people/page",
        "GET /v1/people/{person_id}",
        "GET /v1/people/{person_id}/faces",
        "GET /v1/people/{person_id}/videos/page",
    ),
    "people:write": (
        "DELETE /v1/actors/{actor_id}",
        "DELETE /v1/people/{person_id}/reference-samples",
        "PATCH /v1/actors/{actor_id}",
        "PATCH /v1/people/{person_id}",
        "POST /v1/actors",
        "POST /v1/actors/{target_id}/merge",
        "POST /v1/people/{person_id}/split",
        "POST /v1/people/{target_id}/merge",
    ),
    "search:run": (
        "GET /v1/search-tasks",
        "GET /v1/search-tasks/{task_id}",
        "GET /v1/search-tasks/{task_id}/results",
        "POST /v1/query-images",
        "POST /v1/search",
        "POST /v1/search-tasks",
        "POST /v1/search-tasks/{task_id}/cancel",
    ),
    "state:write": (
        "PATCH /v1/videos/state/bulk",
        "PATCH /v1/videos/{video_id}/state",
    ),
    "tags:read": (
        "GET /v1/tag-groups",
        "GET /v1/tag-suggestions",
        "GET /v1/tags",
        "GET /v1/tags/{tag_id}/examples",
        "GET /v1/videos/{video_id}/tag-suggestions",
    ),
    "tags:write": (
        "DELETE /v1/tag-groups/{group_id}",
        "DELETE /v1/tags/{tag_id}",
        "PATCH /v1/tag-groups/{group_id}",
        "PATCH /v1/tags/{tag_id}",
        "POST /v1/tag-groups",
        "POST /v1/tag-suggestions/analyze",
        "POST /v1/tag-suggestions/decide",
        "POST /v1/tags",
        "POST /v1/tags/{tag_id}/examples/preview",
        "POST /v1/tags/{target_id}/merge",
        "POST /v1/videos/tags/bulk",
        "PUT /v1/tags/{tag_id}/examples",
    ),
    "trash:purge": (
        "DELETE /v1/trash/{trash_id}",
    ),
    "trash:read": (
        "GET /v1/trash",
    ),
    "trash:write": (
        "POST /v1/files/trash",
        "POST /v1/trash/{trash_id}/restore",
    ),
    "uploads:read": (
        "GET /v1/files",
        "GET /v1/sources",
        "GET /v1/uploads",
        "GET /v1/uploads/capabilities",
        "GET /v1/uploads/server-directory/batches",
        "GET /v1/uploads/server-directory/browse",
        "GET /v1/uploads/server-directory/{batch_id}",
        "GET /v1/uploads/{upload_id}",
    ),
    "uploads:write": (
        "DELETE /v1/uploads/{upload_id}",
        "DELETE /v1/uploads/{upload_id}/recovery",
        "PATCH /v1/uploads/{upload_id}",
        "POST /v1/files/directories",
        "POST /v1/files/move",
        "POST /v1/uploads",
        "POST /v1/uploads/bulk-actions",
        "POST /v1/uploads/purge",
        "POST /v1/uploads/recovery/cleanup",
        "POST /v1/uploads/server-directory",
        "POST /v1/uploads/server-directory/preview",
        "POST /v1/uploads/{upload_id}/cleanup",
        "POST /v1/uploads/{upload_id}/complete",
        "POST /v1/uploads/{upload_id}/retry",
        "PUT /v1/uploads/{upload_id}/chunks/{index}",
    ),
}

SCOPES_BY_ROUTE = {
    tuple(route.split(" ", 1)): scope
    for scope, routes in ROUTES_BY_SCOPE.items()
    for route in routes
}

BUSINESS_JOB_KINDS = frozenset({
    "scan_source", "refresh_path", "index_video", "transfer_upload",
    "server_directory_upload", "suggest_tags", "suggest_duplicates", "set_video_cover", "hash_media",
})
DERIVED_IMAGE_ROUTES = frozenset({
    "/v1/videos/{video_id}/cover",
    "/v1/frames/{frame_id}/thumbnail",
    "/v1/faces/{face_id}/thumbnail",
})


class AutomationRoute(APIRoute):
    def get_route_handler(self):
        handler = super().get_route_handler()

        async def audit(request: Request):
            status = 500
            objects = dict(request.path_params)
            try:
                response = await handler(request)
                status = response.status_code
                auth = getattr(request.state, "automation_auth", None)
                body = getattr(response, "body", b"")
                if auth and request.method not in {"GET", "HEAD", "OPTIONS"} and 0 < len(body) <= 65536:
                    try:
                        value = json.loads(body)
                    except (ValueError, UnicodeDecodeError):
                        value = None
                    if isinstance(value, dict):
                        for key in ("id", "job_id", "source_id", "collection_id", "video_id", "upload_id"):
                            candidate = value.get(key)
                            if isinstance(candidate, str) and re.fullmatch(r"[A-Za-z0-9_-]{1,128}", candidate):
                                objects[key] = candidate
                return response
            except HTTPException as exc:
                status = exc.status_code
                raise
            except RequestValidationError:
                status = 422
                raise
            finally:
                auth = getattr(request.state, "automation_auth", None)
                if auth and auth.get("download_only"):
                    logger.info(
                        "automation_download token_id=%s method=%s video_id=%s status=%s",
                        auth["token_id"], request.method, objects.get("video_id"), status,
                    )
                if auth and request.method not in {"GET", "HEAD", "OPTIONS"}:
                    logger.info(
                        "automation_write token_id=%s method=%s route=%s objects=%r status=%s",
                        auth["token_id"], request.method, self.path, objects, status,
                    )

        return audit


def search_owner(auth: dict) -> str:
    return f"token:{auth['token_id']}" if auth["kind"] == "api" else "admin"


def require_scopes(auth: dict, *scopes: str) -> None:
    if auth.get("scoped") and not set(scopes).issubset(auth["scopes"]):
        raise HTTPException(403, "API Token 缺少此操作所需权限")


def receipt(conn, auth: dict, key: str | None, operation: str, payload: dict):
    if key is None:
        return None, None
    if not re.fullmatch(r"[A-Za-z0-9_-]{8,128}", key):
        raise HTTPException(422, "Idempotency-Key 必须为 8–128 个字母、数字、下划线或连字符")
    owner = search_owner(auth)
    digest = hashlib.sha256(json.dumps([operation, payload], sort_keys=True).encode()).hexdigest()
    conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", (f"api-receipt:{owner}:{key}",))
    row = conn.execute(
        "SELECT digest,response_json FROM automation_receipts WHERE owner=? AND key=? AND expires_at>?",
        (owner, key, datetime.now(UTC).isoformat()),
    ).fetchone()
    if row:
        if row["digest"] != digest:
            raise HTTPException(409, "Idempotency-Key 已用于其他请求")
        return None, json.loads(row["response_json"])
    return (owner, key, digest), None


def save_receipt(conn, identity, result: dict) -> None:
    if identity is None:
        return
    expires = (datetime.now(UTC) + timedelta(hours=24)).isoformat()
    conn.execute(
        "INSERT INTO automation_receipts(owner,key,digest,response_json,expires_at) VALUES(?,?,?,?,?) "
        "ON CONFLICT(owner,key) DO UPDATE SET digest=excluded.digest,response_json=excluded.response_json,"
        "expires_at=excluded.expires_at",
        (*identity, json.dumps(result), expires),
    )
