from __future__ import annotations

import asyncio
import hashlib
import inspect as _media_inspect
import json
import logging
import math
import mimetypes
import os
import secrets
import shutil
import sqlite3
import threading
import time
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import quote, urlsplit

import httpx
from fastapi import APIRouter, Cookie, Depends, File, Form, Header, HTTPException, Query, Request, Response, UploadFile
from fastapi.responses import FileResponse, RedirectResponse, StreamingResponse
from pydantic import BaseModel, Field, HttpUrl

from . import __version__
from .ai import ModelUnavailable
from .automation import (
    BUSINESS_JOB_KINDS,
    DERIVED_IMAGE_ROUTES,
    MEDIA_DOWNLOAD_SCOPE,
    ROUTES_BY_SCOPE,
    SCOPES_BY_ROUTE,
    AutomationRoute,
    receipt,
    require_scopes,
    save_receipt,
    search_owner,
)
from .backups import BackupError, BackupLimitError, BackupNotEmptyError, BackupStorageError
from .collections import (
    assign_videos,
    collection_by_name,
    collection_tree,
    create_collection,
    create_group,
    delete_group,
    dissolve_collection,
    get_or_create_collection,
    merge_collections,
    move_item,
    rename_group,
    reorder_videos,
    set_collection_tags,
    video_item_metadata,
)
from .container import Services
from .database import DEFAULT_TAG_GROUP_ID, utcnow
from .direct_access import DirectAccessUnavailable
from .downloads import Aria2Unavailable
from .gateway import is_gateway_scope
from .models import ModelBusyError
from .offline_helper import offline_helper_script
from .pagination import decode_cursor, encode_cursor
from .recognition import recognition_config
from .remote import safe_relative_path
from .security import LoginRateLimitError
from .server_identity import server_identity
from .tls import TLSInitializationError
from .uploads import ChunkConflict

router = APIRouter(prefix="/api", route_class=AutomationRoute)
API_READ_DEADLINE_SECONDS = 2.0


async def _background_api(function, /, *args, **kwargs):
    """Run blocking service reads away from the ASGI event loop."""

    return await asyncio.to_thread(function, *args, **kwargs)


async def _background_api_with_fallback(function, fallback, /, *args, **kwargs):
    """Bound UI read latency while allowing a slow PostgreSQL refresh to finish."""

    task = asyncio.create_task(_background_api(function, *args, **kwargs))
    try:
        return await asyncio.wait_for(asyncio.shield(task), timeout=API_READ_DEADLINE_SECONDS)
    except TimeoutError:
        # asyncio.to_thread cannot stop a running database call. Let it refresh
        # the service cache, consume any eventual exception, and serve the last
        # complete snapshot now so the UI remains usable under disk writeback.
        def consume_result(completed: asyncio.Task) -> None:
            try:
                completed.result()
            except Exception:
                pass

        task.add_done_callback(consume_result)
        return fallback(*args, **kwargs)


def services(request: Request) -> Services:
    return request.app.state.services


def _bearer(value: str | None) -> str | None:
    if value and value.lower().startswith("bearer "):
        return value[7:].strip()
    return None


def require_auth(
    request: Request,
    authorization: Annotated[str | None, Header()] = None,
    imagefind_session: Annotated[str | None, Cookie()] = None,
    imagefind_gateway_session: Annotated[str | None, Cookie()] = None,
    x_imagefind_gateway_session: Annotated[str | None, Header()] = None,
    x_csrf_token: Annotated[str | None, Header()] = None,
) -> dict:
    app = services(request)
    if is_gateway_scope(request.scope):
        identity = _gateway_identity(request)
        gateway_token = imagefind_gateway_session
        session = app.auth.session(gateway_token)
        if (
            (
                not session
                or session.get("auth_source") != "gateway"
                or session.get("external_user_id") != identity["user_id"]
            )
            and x_imagefind_gateway_session
            and x_imagefind_gateway_session != gateway_token
        ):
            gateway_token = x_imagefind_gateway_session
            session = app.auth.session(gateway_token)
        if (
            not session
            or session.get("auth_source") != "gateway"
            or session.get("external_user_id") != identity["user_id"]
        ):
            raise HTTPException(401, "飞牛管理员会话需要重新建立")
        if request.method not in {"GET", "HEAD", "OPTIONS"} and x_csrf_token != session["csrf_token"]:
            raise HTTPException(403, "CSRF 校验失败")
        return {
            "kind": "gateway",
            "csrf": session["csrf_token"],
            "nas_user_id": identity["user_id"],
            "nas_username": identity["username"],
            "session_token": gateway_token,
        }
    token = _bearer(authorization)
    if token:
        route = request.scope["route"].path.removeprefix("/api")
        scope = SCOPES_BY_ROUTE.get((request.method, route), "admin")
        token_info = app.auth.authenticate_api_token(token, None)
        if token_info:
            auth = {
                "kind": "api",
                "token_id": token_info["id"],
                "scoped": "admin" not in token_info["scopes"],
                "scopes": token_info["scopes"],
            }
            request.state.automation_auth = auth
            if auth["scoped"] and scope not in token_info["scopes"]:
                raise HTTPException(403, "API Token 缺少此操作所需权限")
            return auth
    session = app.auth.session(imagefind_session)
    if not session:
        raise HTTPException(401, "需要管理员登录")
    if request.method not in {"GET", "HEAD", "OPTIONS"} and x_csrf_token != session["csrf_token"]:
        raise HTTPException(403, "CSRF 校验失败")
    return {"kind": "session", "csrf": session["csrf_token"]}


def require_media_auth(
    request: Request,
    authorization: Annotated[str | None, Header()] = None,
    imagefind_session: Annotated[str | None, Cookie()] = None,
    imagefind_gateway_session: Annotated[str | None, Cookie()] = None,
    x_imagefind_gateway_session: Annotated[str | None, Header()] = None,
    media_token: str | None = None,
) -> dict:
    """Authenticate GET/HEAD media without widening query-token access to APIs."""
    if request.method not in {"GET", "HEAD"}:
        raise HTTPException(405, "媒体令牌只允许读取媒体")
    app = services(request)
    if is_gateway_scope(request.scope):
        identity = _gateway_identity(request)
        if media_token:
            session = app.auth.gateway_media_session(media_token, str(identity["user_id"]))
            if not session:
                raise HTTPException(401, "媒体访问凭证已失效，请刷新页面")
            return {
                "kind": "gateway-media",
                "nas_user_id": identity["user_id"],
                "nas_username": identity["username"],
                "media_token": media_token,
            }
        gateway_token = imagefind_gateway_session
        session = app.auth.session(gateway_token)
        if (
            (
                not session
                or session.get("auth_source") != "gateway"
                or session.get("external_user_id") != identity["user_id"]
            )
            and x_imagefind_gateway_session
            and x_imagefind_gateway_session != gateway_token
        ):
            gateway_token = x_imagefind_gateway_session
            session = app.auth.session(gateway_token)
        if (
            not session
            or session.get("auth_source") != "gateway"
            or session.get("external_user_id") != identity["user_id"]
        ):
            raise HTTPException(401, "飞牛管理员会话需要重新建立")
        return {"kind": "gateway", "session_token": gateway_token}
    token = _bearer(authorization)
    if token and app.auth.verify_api_token(token, "media:read"):
        return {"kind": "api"}
    if token:
        route = request.scope["route"].path.removeprefix("/api")
        scope = SCOPES_BY_ROUTE.get((request.method, route))
        if scope == MEDIA_DOWNLOAD_SCOPE:
            token_info = app.auth.authenticate_api_token(token, None)
            if token_info:
                if scope not in token_info["scopes"]:
                    raise HTTPException(403, "API Token 缺少下载视频原件的权限")
                auth = {"kind": "api", "token_id": token_info["id"], "download_only": True}
                request.state.automation_auth = auth
                return auth
        if route in DERIVED_IMAGE_ROUTES and scope and app.auth.verify_api_token(token, scope):
            return {"kind": "api"}
    if not app.auth.session(imagefind_session):
        raise HTTPException(401, "需要管理员登录")
    return {"kind": "session"}


def _gateway_identity(request: Request) -> dict[str, str | None]:
    if not is_gateway_scope(request.scope):
        raise HTTPException(404, "接口不存在")
    is_admin = request.headers.get("X-Trim-Isadmin")
    if is_admin is None:
        raise HTTPException(401, "飞牛登录状态已失效，请重新从桌面打开 ImageFind")
    if is_admin.strip().lower() not in {"1", "true"}:
        raise HTTPException(403, "仅飞牛管理员可以访问 ImageFind")
    user_id = (request.headers.get("X-Trim-Userid") or "").strip()
    if not user_id or len(user_id) > 256:
        raise HTTPException(401, "飞牛用户身份无效，请重新登录")
    username = (request.headers.get("X-Trim-Username") or "").strip()[:256] or None
    return {"user_id": user_id, "username": username}


class SetupBody(BaseModel):
    password: str = Field(min_length=10, max_length=256)
    remember_device: bool = True


class LoginBody(BaseModel):
    password: str = Field(max_length=256)
    remember_device: bool = True


class LocalSourceBody(BaseModel):
    name: str = Field(default="", max_length=100)
    path: str = Field(min_length=1, max_length=4096)


class WebDavSourceBody(BaseModel):
    name: str = Field(default="", max_length=100)
    base_url: HttpUrl
    username: str = Field(default="", max_length=500)
    password: str = Field(default="", max_length=2000)
    verify_tls: bool = True


class AlistSourceBody(BaseModel):
    name: str = Field(default="", max_length=100)
    base_url: HttpUrl
    root_path: str = Field(default="", max_length=4096)
    username: str = Field(min_length=1, max_length=500)
    password: str = Field(min_length=1, max_length=2000)
    mode: Literal["direct", "encrypted"] = "encrypted"
    verify_tls: bool = True


class OpenListNativeBody(BaseModel):
    enabled: bool = True
    endpoint: HttpUrl | None = None
    username: str | None = Field(default=None, max_length=500)
    password: str | None = Field(default=None, max_length=2000)
    local_staging_path: str = Field(default="", max_length=4096)
    source_path: str = Field(default="", max_length=4096)
    target_path: str | None = Field(default=None, max_length=4096)
    verify_tls: bool = True


class AlistRecoveryData(BaseModel):
    format: Literal["imagefind-rclone-crypt-v1"]
    base_url: HttpUrl
    root_path: str = Field(default="", max_length=4096)
    username: str = Field(min_length=1, max_length=500)
    crypt_password: str = Field(min_length=1, max_length=2000)
    crypt_salt: str = Field(min_length=1, max_length=2000)


class AlistRestoreBody(BaseModel):
    name: str = Field(default="", max_length=100)
    password: str = Field(min_length=1, max_length=2000)
    verify_tls: bool = True
    recovery: AlistRecoveryData


class SourceWritableBody(BaseModel):
    writable: bool


class SourceCapacityOverrideBody(BaseModel):
    total_bytes: int | None = Field(default=None, ge=1, le=10 * 1024**6)
    available_bytes: int | None = Field(default=None, ge=0, le=10 * 1024**6)


class UploadCompleteBody(BaseModel):
    sha256: str | None = Field(default=None, pattern=r"^[0-9a-fA-F]{64}$")


class UploadCreateBody(BaseModel):
    upload_mode: Literal["standard", "stream"] = "standard"
    preserve_structure: bool = False
    client_task_id: str | None = Field(default=None, min_length=1, max_length=128)
    source_id: str
    relative_path: str = Field(default="", max_length=4096)
    filename: str = Field(min_length=1, max_length=1024)
    title: str | None = Field(default=None, max_length=500)
    collection_id: str | None = None
    collection_parent_id: str | None = None
    tag_ids: list[str] = Field(default_factory=list, max_length=500)
    size_bytes: int = Field(gt=0, le=200 * 1024**3)
    sha256: str | None = Field(default=None, pattern=r"^[0-9a-fA-F]{64}$")
    conflict: Literal["rename", "replace", "skip"] = "rename"


class UploadUpdateBody(BaseModel):
    title: str | None = Field(default=None, max_length=500)
    collection_id: str | None = None
    collection_parent_id: str | None = None
    tag_ids: list[str] | None = Field(default=None, max_length=500)


class UploadBulkActionBody(BaseModel):
    upload_ids: list[str] = Field(min_length=1, max_length=200)
    action: Literal["cancel", "retry", "discard"]
    # 仅对 action="cancel" 生效：连同暂存与恢复副本一起清理，保留已取消的任务记录。
    purge_staging: bool = False


class ServerDirectoryBody(BaseModel):
    path: str = Field(min_length=1, max_length=4096)


class ServerUploadBody(ServerDirectoryBody):
    source_id: str = Field(min_length=1, max_length=128)


class RecoveryCleanupBody(BaseModel):
    dry_run: bool = True


class UploadPurgeBody(BaseModel):
    scope: Literal["failed", "cancelled", "completed", "terminal"] = "terminal"
    older_than_days: int | None = Field(default=None, ge=0, le=3650)
    include_recovery: bool = True
    dry_run: bool = False


class JobsPurgeBody(BaseModel):
    scope: Literal["failed", "completed", "terminal"] = "terminal"
    older_than_days: int | None = Field(default=None, ge=0, le=3650)
    dry_run: bool = False


class JobsBulkActionBody(BaseModel):
    job_ids: list[str] = Field(min_length=1, max_length=200)
    action: Literal["cancel", "retry"]


class DownloadProxyBody(BaseModel):
    mode: Literal["inherit", "direct", "custom"] = "inherit"
    enabled: bool = False
    url: str = Field(default="", max_length=2048)
    username: str = Field(default="", max_length=500)
    password: str | None = Field(default=None, max_length=2000)
    clear_password: bool = False


class DownloadCreateBody(BaseModel):
    proxy: DownloadProxyBody | None = None
    url: str = Field(min_length=1, max_length=8192)
    source_id: str
    relative_path: str = Field(default="", max_length=4096)


class FileMkdirBody(BaseModel):
    source_id: str
    path: str = Field(min_length=1, max_length=4096)


class FileMoveBody(BaseModel):
    source_id: str
    source_key: str = Field(min_length=1, max_length=4096)
    destination_key: str = Field(min_length=1, max_length=4096)
    overwrite: bool = False


class FileTrashBody(BaseModel):
    source_id: str
    keys: list[str] = Field(min_length=1, max_length=500)


class VideoMetadataBody(BaseModel):
    title: str | None = Field(default=None, max_length=500)
    catalog_code: str | None = Field(default=None, max_length=100)
    studio: str | None = Field(default=None, max_length=200)
    series: str | None = Field(default=None, max_length=200)
    release_date: str | None = Field(default=None, max_length=20)
    description: str | None = Field(default=None, max_length=5000)
    actors: list[str] = Field(default_factory=list, max_length=100)
    tags: list[str] = Field(default_factory=list, max_length=100)
    tag_ids: list[str] | None = Field(default=None, max_length=100)


class SearchBody(BaseModel):
    media_type: Literal["all", "video", "image"] = "video"
    text: str | None = Field(default=None, max_length=1000)
    image_id: str | None = None
    source_ids: list[str] | None = None
    min_duration_ms: int | None = Field(default=None, ge=0)
    max_duration_ms: int | None = Field(default=None, ge=0)
    min_width: int | None = Field(default=None, ge=0)
    has_people: bool | None = None
    tag_ids: list[str] | None = None
    sort: Literal["relevance", "newest", "duration"] = "relevance"
    limit: int = Field(default=50, ge=1, le=100)
    cursor: str | None = None
    recognition_types: list[Literal["visual", "ocr", "person", "subtitle", "metadata"]] | None = None


class SearchTaskAccepted(BaseModel):
    id: str
    status: Literal["queued"]
    status_url: str


class SearchTaskStatus(BaseModel):
    id: str
    status: Literal["queued", "running", "completed", "failed", "cancelled"]
    label: str
    is_image: bool
    created_at: str
    started_at: str | None = None
    finished_at: str | None = None
    pause_reason: str | None = None
    error: str | None = None


class SearchTaskResults(BaseModel):
    items: list[dict]
    next_cursor: int | None
    total_candidates: int
    query_notice: str | None = None


class PersonBody(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    hidden: bool | None = None


class MergePeopleBody(BaseModel):
    source_ids: list[str] = Field(min_length=1)


class SplitFacesBody(BaseModel):
    face_ids: list[str] = Field(min_length=1)
    name: str = Field(default="", max_length=100)


class TokenBody(BaseModel):
    name: str = Field(default="API Token", max_length=100)
    scopes: list[str] = Field(default_factory=lambda: ["admin"], min_length=1, max_length=32)


class ModelInstallBody(BaseModel):
    component: Literal["visual", "ocr", "faces", "all"] = "all"
    url: str | None = None
    sha256: str | None = Field(default=None, pattern=r"^[0-9a-fA-F]{64}$")


class RecognitionConfigBody(BaseModel):
    visual: bool | None = None
    ocr: bool | None = None
    faces: bool | None = None


class ModelConfigBody(BaseModel):
    recognition_enabled: RecognitionConfigBody | None = None
    hf_endpoint: str | None = Field(default=None, min_length=8, max_length=2048)
    pip_index_url: str | None = Field(default=None, min_length=8, max_length=2048)
    pytorch_index_url: str | None = Field(default=None, max_length=2048)
    proxy_enabled: bool | None = None
    proxy_url: str | None = Field(default=None, max_length=2048)
    proxy_username: str | None = Field(default=None, max_length=500)
    proxy_password: str | None = Field(default=None, max_length=2000)
    clear_proxy_password: bool = False


class ResourcePolicyBody(BaseModel):
    profile: Literal["quiet", "balanced", "turbo"] | None = None
    manual_pause: bool | None = None
    manual_transfer_pause: bool | None = None
    cpu_pause_percent: float | None = Field(default=None, ge=20, le=100)
    cpu_resume_percent: float | None = Field(default=None, ge=10, le=95)
    memory_reserve_mb: int | None = Field(default=None, ge=128, le=65536)
    memory_reserve_percent: float | None = Field(default=None, ge=5, le=80)
    disk_reserve_gb: float | None = Field(default=None, ge=0.5, le=1024)
    ai_gpu_device: str | None = Field(default=None, pattern=r"^(auto|GPU(?:\.\d+)*)$")
    ai_gpu_mode: Literal["low", "balanced", "throughput"] | None = None


class CacheCleanupBody(BaseModel):
    targets: list[Literal["remote_media", "rclone_vfs", "compile_cache"]] = Field(default_factory=lambda: ["remote_media"])


class ProfileBody(BaseModel):
    nickname: str = Field(min_length=1, max_length=60)


class ProfilePasswordBody(BaseModel):
    current_password: str = Field(min_length=1, max_length=256)
    new_password: str = Field(min_length=10, max_length=256)


class SeriesUpdateBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    new_name: str = Field(min_length=1, max_length=200)


class BulkSeriesBody(BaseModel):
    video_ids: list[str] = Field(min_length=1, max_length=500)
    series: str | None = Field(default=None, max_length=200)


class CollectionCreateBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=5000)
    video_ids: list[str] = Field(default_factory=list, max_length=500)


class CollectionUpdateBody(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=200)
    description: str | None = Field(default=None, max_length=5000)
    cover_video_id: str | None = None


class CollectionVideosBody(BaseModel):
    video_ids: list[str] = Field(min_length=1, max_length=500)
    position: int | None = Field(default=None, ge=0)
    parent_id: str | None = None
    append: bool = True
    unassigned_only: bool = False


class CollectionOrderBody(BaseModel):
    video_ids: list[str] = Field(max_length=500)


class CollectionGroupCreateBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)
    parent_id: str | None = None
    position: int | None = Field(default=None, ge=0)


class CollectionGroupUpdateBody(BaseModel):
    name: str = Field(min_length=1, max_length=200)


class CollectionItemMoveBody(BaseModel):
    parent_id: str | None = None
    position: int = Field(ge=0)


class CollectionTagsBody(BaseModel):
    tag_ids: list[str] = Field(default_factory=list, max_length=500)


class MarkerCreateBody(BaseModel):
    position_ms: int = Field(ge=0)
    title: str | None = Field(default=None, max_length=120)


class MarkerUpdateBody(BaseModel):
    position_ms: int | None = Field(default=None, ge=0)
    title: str | None = Field(default=None, max_length=120)


class PreviewBody(BaseModel):
    start_ms: int = Field(default=0, ge=0)
    wait_ready: bool = True


class PlaybackQualityBody(BaseModel):
    quality: Literal["1080p", "720p", "480p"]
    start_ms: int = Field(default=0, ge=0)


class DirectAccessBody(BaseModel):
    purpose: Literal["playback", "download"]


class TagGroupCreateBody(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    selection_mode: Literal["single", "multi"] = "multi"
    sort_order: int = 0


class TagGroupUpdateBody(BaseModel):
    name: str | None = Field(default=None, min_length=1, max_length=100)
    selection_mode: Literal["single", "multi"] | None = None
    sort_order: int | None = None


class TagCreateBody(BaseModel):
    group_id: str
    name: str = Field(min_length=1, max_length=100)
    ai_enabled: bool = False
    ai_method: Literal["visual", "text", "examples"] = "visual"
    example_threshold: float = Field(default=0.75, ge=-1, le=1)
    ai_description: str = Field(default="", max_length=1000)
    ai_threshold: float = Field(default=0.28, ge=-1, le=1)
    match_terms: list[str] = Field(default_factory=list, max_length=100)


class TagUpdateBody(BaseModel):
    group_id: str | None = None
    name: str | None = Field(default=None, min_length=1, max_length=100)
    ai_enabled: bool | None = None
    ai_method: Literal["visual", "text", "examples"] | None = None
    example_threshold: float | None = Field(default=None, ge=-1, le=1)
    ai_description: str | None = Field(default=None, max_length=1000)
    ai_threshold: float | None = Field(default=None, ge=-1, le=1)
    match_terms: list[str] | None = Field(default=None, max_length=100)


class TagMergeBody(BaseModel):
    source_ids: list[str] = Field(min_length=1, max_length=100)


class BulkTagsBody(BaseModel):
    video_ids: list[str] = Field(min_length=1, max_length=500)
    tag_ids: list[str] = Field(min_length=1, max_length=100)
    action: Literal["add", "remove", "replace"] = "add"


class AnalyzeTagsBody(BaseModel):
    tag_ids: list[str] | None = Field(default=None, max_length=100)
    video_ids: list[str] = Field(min_length=1, max_length=500)
    force: bool = False


class SuggestionDecisionBody(BaseModel):
    suggestion_ids: list[str] = Field(min_length=1, max_length=500)
    action: Literal["accept", "reject"]
    replace_single: bool = False


class VideoStateBody(BaseModel):
    progress_event_id: str | None = Field(default=None, min_length=1, max_length=64)
    base_last_played_at: str | None = Field(default=None, max_length=64)
    liked: bool | None = None
    favorited: bool | None = None
    progress_ms: int | None = Field(default=None, ge=0)
    completed: bool | None = None


class BulkVideoStateBody(BaseModel):
    video_ids: list[str] = Field(min_length=1, max_length=500)
    action: Literal["unfavorite", "unlike", "clear_history"]


class PreferencesBody(BaseModel):
    autoplay: bool | None = None
    mask_covers: bool | None = None
    theme: Literal["system", "light", "dark"] | None = None
    upload_paths: dict[str, str] | None = None
    home_video_columns: Literal[1, 2] | None = None


class BackupExportBody(BaseModel):
    scope: Literal["keys", "full"] = "full"
    password: str = Field(min_length=10, max_length=256)


class ActorBody(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    aliases: list[str] = Field(default_factory=list, max_length=100)
    person_id: str | None = None


class ActorMergeBody(BaseModel):
    source_ids: list[str] = Field(min_length=1, max_length=100)


def _preferences(app: Services) -> dict:
    value = app.db.setting("preferences", {})
    if not isinstance(value, dict):
        value = {}
    home_video_columns = value.get("home_video_columns", 2)
    if isinstance(home_video_columns, bool) or home_video_columns not in (1, 2):
        home_video_columns = 2
    return {
        "autoplay": bool(value.get("autoplay", True)),
        "mask_covers": bool(value.get("mask_covers", False)),
        "theme": value.get("theme") if value.get("theme") in {"system", "light", "dark"} else "system",
        "upload_paths": value.get("upload_paths", {}),
        "home_video_columns": home_video_columns,
        "notifications_seen_at": value.get("notifications_seen_at"),
    }


def _set_cookie(
    response: Response,
    app: Services,
    *,
    name: str,
    path: str,
    token: str,
    csrf: str,
    expires: datetime,
    remember_device: bool,
    secure: bool | None = None,
) -> dict:
    max_age = app.settings.session_days * 24 * 60 * 60 if remember_device else None
    response.set_cookie(
        name,
        token,
        max_age=max_age,
        httponly=True,
        secure=app.settings.cookie_secure if secure is None else secure,
        samesite="lax",
        expires=expires if remember_device else None,
        path=path,
    )
    return {"authenticated": True, "csrf_token": csrf}


def _set_session(
    response: Response,
    app: Services,
    password: str,
    remember_device: bool = True,
    *,
    client_key: str = "local",
    secure: bool | None = None,
) -> dict:
    token, csrf, expires = app.auth.login(password, remember_device=remember_device, client_key=client_key)
    return _set_cookie(
        response,
        app,
        name="imagefind_session",
        path="/",
        token=token,
        csrf=csrf,
        expires=expires,
        remember_device=remember_device,
        secure=secure,
    )


@router.get("/v1/status")
def status(request: Request, app: Annotated[Services, Depends(services)]):
    return {
        "configured": app.auth.is_configured(),
        "server_id": server_identity(app.settings.data_dir),
        "version": __version__,
        "access_mode": "gateway" if is_gateway_scope(request.scope) else "direct",
    }


@router.get("/v1/backups/status")
def backup_status(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.backups.status()


@router.get("/v1/backups")
def backup_exports(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.backups.list_exports()


@router.post("/v1/backups", status_code=202)
def queue_backup_export(
    body: BackupExportBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.backups.queue_export(body.scope, body.password)
    except BackupStorageError as exc:
        raise HTTPException(507, str(exc)) from exc
    except BackupError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/backups/{export_id}/download")
def download_backup_export(
    export_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        path, filename = app.backups.export_file(export_id)
    except KeyError as exc:
        raise HTTPException(404, "备份记录不存在") from exc
    except BackupError as exc:
        raise HTTPException(409, str(exc)) from exc

    def content():
        with path.open("rb") as backup_file:
            while chunk := backup_file.read(1024 * 1024):
                yield chunk

    return StreamingResponse(
        content(),
        media_type="application/vnd.imagefind.backup",
        headers={
            "Cache-Control": "no-store",
            "Content-Disposition": f'attachment; filename="{filename}"',
            "Content-Length": str(path.stat().st_size),
        },
    )


@router.post("/v1/backups/export")
async def export_backup(
    body: BackupExportBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        artifact = await asyncio.to_thread(app.backups.export, body.scope, body.password)
    except BackupStorageError as exc:
        raise HTTPException(507, str(exc)) from exc
    except OSError as exc:
        raise HTTPException(507, "备份临时空间不足或无法写入") from exc
    except BackupError as exc:
        raise HTTPException(400, str(exc)) from exc

    async def content():
        try:
            with artifact.path.open("rb") as backup_file:
                while chunk := backup_file.read(1024 * 1024):
                    yield chunk
                    await asyncio.sleep(0)
        finally:
            artifact.cleanup()

    return StreamingResponse(
        content(),
        media_type="application/vnd.imagefind.backup",
        headers={
            "Cache-Control": "no-store",
            "Content-Disposition": f'attachment; filename="{artifact.filename}"',
            "Content-Length": str(artifact.size_bytes),
            "X-Content-Type-Options": "nosniff",
            "X-ImageFind-Backup-Scope": artifact.scope,
        },
    )


@router.post("/v1/backups/restore")
async def restore_backup(
    file: Annotated[UploadFile, File()],
    password: Annotated[str, Form(min_length=10, max_length=256)],
    confirmed: Annotated[bool, Form()],
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if not (file.filename or "").lower().endswith(".ifbackup"):
        raise HTTPException(400, "请选择 .ifbackup 备份文件")
    temporary = app.backups.temporary_directory()
    upload_path = temporary / "upload.ifbackup"
    total = 0
    try:
        with app.backups.secure_open(upload_path, "xb") as output:
            while chunk := await file.read(1024 * 1024):
                total += len(chunk)
                if total > app.backups.max_upload_bytes:
                    raise BackupLimitError("备份文件超过上传上限")
                app.backups.ensure_free_space(len(chunk), temporary)
                output.write(chunk)
        if not total:
            raise BackupError("备份文件为空")
        return await asyncio.to_thread(app.backups.restore, upload_path, password, confirmed)
    except BackupNotEmptyError as exc:
        raise HTTPException(409, str(exc)) from exc
    except BackupLimitError as exc:
        raise HTTPException(413, str(exc)) from exc
    except BackupStorageError as exc:
        raise HTTPException(507, str(exc)) from exc
    except OSError as exc:
        raise HTTPException(507, "备份临时空间不足或无法写入") from exc
    except BackupError as exc:
        raise HTTPException(400, str(exc)) from exc
    finally:
        await file.close()
        shutil.rmtree(temporary, ignore_errors=True)


@router.post("/v1/setup")
def setup(
    body: SetupBody,
    request: Request,
    response: Response,
    app: Annotated[Services, Depends(services)],
):
    if is_gateway_scope(request.scope):
        raise HTTPException(404, "接口不存在")
    try:
        app.auth.setup(body.password)
        return _set_session(
            response,
            app,
            body.password,
            body.remember_device,
            secure=app.settings.cookie_secure or request.url.scheme == "https",
        )
    except ModelUnavailable as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/auth/login")
def login(
    body: LoginBody,
    request: Request,
    response: Response,
    app: Annotated[Services, Depends(services)],
):
    if is_gateway_scope(request.scope):
        raise HTTPException(404, "接口不存在")
    try:
        client_key = request.client.host if request.client else "unknown"
        return _set_session(
            response,
            app,
            body.password,
            body.remember_device,
            client_key=client_key,
            secure=app.settings.cookie_secure or request.url.scheme == "https",
        )
    except LoginRateLimitError as exc:
        raise HTTPException(429, str(exc), headers={"Retry-After": str(exc.retry_after)}) from exc
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc


@router.post("/v1/auth/gateway")
def gateway_login(
    request: Request,
    response: Response,
    app: Annotated[Services, Depends(services)],
):
    identity = _gateway_identity(request)
    try:
        token, csrf, expires = app.auth.login_gateway(
            str(identity["user_id"]),
            identity["username"],
        )
        media_token, media_expires = app.auth.create_gateway_media_token(token)
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    root_path = request.scope.get("root_path", "").rstrip("/")
    payload = _set_cookie(
        response,
        app,
        name="imagefind_gateway_session",
        path=f"{root_path}/" if root_path else "/",
        token=token,
        csrf=csrf,
        expires=expires,
        remember_device=True,
        secure=app.settings.cookie_secure or request.url.scheme == "https",
    )
    return {
        **payload,
        "kind": "gateway",
        "gateway_session_token": token,
        "gateway_media_token": media_token,
        "gateway_media_expires_at": media_expires.isoformat(),
        "nas_user_id": identity["user_id"],
        "nas_username": identity["username"],
    }


@router.post("/v1/auth/gateway/media-token")
def refresh_gateway_media_token(
    request: Request,
    app: Annotated[Services, Depends(services)],
    principal: Annotated[dict, Depends(require_auth)],
):
    if not is_gateway_scope(request.scope) or principal.get("kind") != "gateway":
        raise HTTPException(404, "接口不存在")
    try:
        token, expires = app.auth.create_gateway_media_token(principal.get("session_token"))
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc
    return {"gateway_media_token": token, "gateway_media_expires_at": expires.isoformat()}


@router.get("/v1/auth/me")
def me(principal: Annotated[dict, Depends(require_auth)]):
    return {"authenticated": True, **principal}


@router.post("/v1/auth/logout")
def logout(
    request: Request,
    response: Response,
    app: Annotated[Services, Depends(services)],
    principal: Annotated[dict, Depends(require_auth)],
    imagefind_session: Annotated[str | None, Cookie()] = None,
    imagefind_gateway_session: Annotated[str | None, Cookie()] = None,
):
    if principal["kind"] == "gateway":
        app.auth.logout(principal.get("session_token") or imagefind_gateway_session)
        root_path = request.scope.get("root_path", "").rstrip("/")
        response.delete_cookie(
            "imagefind_gateway_session",
            path=f"{root_path}/" if root_path else "/",
            secure=app.settings.cookie_secure or request.url.scheme == "https",
            samesite="lax",
        )
    else:
        app.auth.logout(imagefind_session)
        response.delete_cookie(
            "imagefind_session",
            path="/",
            secure=app.settings.cookie_secure or request.url.scheme == "https",
            samesite="lax",
        )
    return {"ok": True}


def _profile(app: Services) -> dict:
    nickname = app.db.setting("profile_nickname", "管理员")
    if not isinstance(nickname, str) or not nickname.strip():
        nickname = "管理员"
    nickname = nickname.strip()
    digest = hashlib.sha256(nickname.encode("utf-8")).digest()
    palette = (
        ("#3974dc", "#6f9df1"),
        ("#6256c7", "#9588ea"),
        ("#16877d", "#55b8a8"),
        ("#b16720", "#e19a4b"),
        ("#ad486a", "#df7e9e"),
        ("#38789e", "#70afd0"),
    )
    first = nickname[0]
    if "\u3400" <= first <= "\u9fff":
        avatar_text = first
    else:
        ascii_letters = "".join(value for value in nickname if value.isascii() and value.isalnum())
        avatar_text = (ascii_letters[:2] or first).upper()
    color, accent = palette[digest[0] % len(palette)]
    with app.db.read() as conn:
        admin = conn.execute("SELECT created_at FROM admin WHERE id=1").fetchone()
        row = conn.execute(
            "SELECT coalesce(sum(favorited),0) AS favorites,coalesce(sum(liked),0) AS likes,"
            "coalesce(sum(CASE WHEN last_played_at IS NOT NULL THEN 1 ELSE 0 END),0) AS history,"
            "coalesce(sum(CASE WHEN progress_ms>0 AND completed=0 THEN 1 ELSE 0 END),0) AS continue_watching "
            "FROM video_state"
        ).fetchone()
    counts = {key: int(row[key] or 0) for key in ("favorites", "likes", "history", "continue_watching")}
    return {
        "nickname": nickname,
        "avatar": {"text": avatar_text, "color": color, "accent": accent},
        "role": "administrator",
        "created_at": admin["created_at"] if admin else None,
        "counts": counts,
        **counts,
    }


@router.get("/v1/profile")
def get_profile(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return _profile(app)


@router.patch("/v1/profile")
def update_profile(
    body: ProfileBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    nickname = body.nickname.strip()
    if not nickname:
        raise HTTPException(400, "昵称不能为空")
    app.db.set_setting("profile_nickname", nickname)
    return _profile(app)


@router.patch("/v1/profile/password")
def change_profile_password(
    body: ProfilePasswordBody,
    request: Request,
    response: Response,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.auth.change_password(body.current_password, body.new_password)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    if is_gateway_scope(request.scope):
        root_path = request.scope.get("root_path", "").rstrip("/")
        response.delete_cookie(
            "imagefind_gateway_session",
            path=f"{root_path}/" if root_path else "/",
            secure=app.settings.cookie_secure or request.url.scheme == "https",
            samesite="lax",
        )
    else:
        response.delete_cookie(
            "imagefind_session",
            path="/",
            secure=app.settings.cookie_secure or request.url.scheme == "https",
            samesite="lax",
        )
    return {"ok": True, "reauthenticate": True}


@router.get("/v1/sources")
def list_sources(app: Annotated[Services, Depends(services)], auth: Annotated[dict, Depends(require_auth)]):
    rows = app.sources.list_sources()
    if auth.get("scoped"):
        return [
            {
                **{key: row[key] for key in ("id", "kind", "name", "enabled", "status")},
                "writable": app.storage._writable(row),
            }
            for row in rows
        ]
    return rows


@router.post("/v1/sources/local", status_code=201)
def add_local(
    body: LocalSourceBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        source_id = app.sources.add_local(body.name, body.path)
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc
    job_id = app.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
    return {"id": source_id, "scan_job_id": job_id}


@router.post("/v1/sources/webdav", status_code=201)
def add_webdav(
    body: WebDavSourceBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        source_id = app.sources.add_webdav(body.name, str(body.base_url), body.username, body.password, body.verify_tls)
    except Exception as exc:
        raise HTTPException(400, f"无法连接 WebDAV：{exc}") from exc
    job_id = app.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
    return {"id": source_id, "scan_job_id": job_id}


@router.post("/v1/sources/alist", status_code=201)
def add_alist(
    body: AlistSourceBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        source_id, recovery = app.sources.add_alist(
            body.name,
            str(body.base_url),
            body.root_path,
            body.username,
            body.password,
            mode=body.mode,
            verify_tls=body.verify_tls,
        )
    except Exception as exc:
        raise HTTPException(400, f"无法连接 AList：{exc}") from exc
    job_id = app.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
    return {"id": source_id, "scan_job_id": job_id, "recovery": recovery}


@router.post("/v1/sources/alist/restore", status_code=201)
def restore_alist(
    body: AlistRestoreBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    recovery = body.recovery
    try:
        source_id = app.sources.restore_alist(
            body.name,
            str(recovery.base_url),
            recovery.root_path,
            recovery.username,
            body.password,
            recovery.crypt_password,
            recovery.crypt_salt,
            verify_tls=body.verify_tls,
        )
    except Exception as exc:
        raise HTTPException(400, f"无法恢复 AList 加密库：{exc}") from exc
    job_id = app.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
    return {"id": source_id, "scan_job_id": job_id}


@router.post("/v1/sources/{source_id}/openlist/test")
def test_openlist_native(
    source_id: str,
    body: OpenListNativeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.openlist_native.probe(source_id, body.model_dump(mode="json"))
    except KeyError as exc:
        raise HTTPException(404, "媒体库不存在") from exc
    except Exception as exc:
        raise HTTPException(400, f"OpenList 完整链路测试失败：{exc}") from exc


@router.patch("/v1/sources/{source_id}/openlist")
def configure_openlist_native(
    source_id: str,
    body: OpenListNativeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.openlist_native.configure(source_id, body.model_dump(mode="json"))
    except KeyError as exc:
        raise HTTPException(404, "媒体库不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    except Exception as exc:
        raise HTTPException(400, f"无法启用 OpenList 原生后台复制：{exc}") from exc


@router.patch("/v1/sources/{source_id}/writable")
def set_source_writable(
    source_id: str,
    body: SourceWritableBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.storage.set_writable(source_id, body.writable)
    except KeyError as exc:
        raise HTTPException(404, "数据源不存在") from exc
    except (OSError, PermissionError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/sources/{source_id}/scan", status_code=202)
def scan_source(
    source_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    try:
        app.sources.get(source_id)
    except KeyError as exc:
        raise HTTPException(404, "数据源不存在") from exc
    with app.db.transaction() as conn:
        identity, previous = receipt(conn, _, idempotency_key, f"source:{source_id}:scan", {})
        if previous is not None:
            return previous
        job_id = app.jobs.enqueue(
            "scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}", connection=conn,
        )
        result = {"job_id": job_id}
        save_receipt(conn, identity, result)
        return result


@router.delete("/v1/sources/{source_id}", status_code=204)
def delete_source(
    source_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    app.sources.delete(source_id)


@router.get("/v1/videos")
def videos(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    source_id: str | None = None,
    tag_ids: str | None = None,
    min_width: int | None = None,
    min_duration_ms: int | None = None,
    has_people: bool | None = None,
    organized: bool | None = None,
    unassigned_only: bool = False,
    q: str | None = None,
    favorite: bool | None = None,
    liked: bool | None = None,
    continue_only: bool = False,
    played_only: bool = False,
    series: str | None = None,
    collection_id: str | None = None,
    source_mode: Literal["local", "encrypted", "direct", "webdav"] | None = None,
    sort: Literal["updated", "added", "last_played", "collection", "favorited"] = "updated",
    limit: int = 100,
    offset: int = 0,
    video_id: str | None = None,
    video_ids: str | None = None,
    person_id: str | None = None,
    media_type: Literal["all", "video", "image"] = "video",
):
    return _videos(**locals())


def _videos(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    source_id: str | None = None,
    tag_ids: str | None = None,
    min_width: int | None = None,
    min_duration_ms: int | None = None,
    has_people: bool | None = None,
    organized: bool | None = None,
    unassigned_only: bool = False,
    q: str | None = None,
    favorite: bool | None = None,
    liked: bool | None = None,
    continue_only: bool = False,
    played_only: bool = False,
    series: str | None = None,
    collection_id: str | None = None,
    source_mode: Literal["local", "encrypted", "direct", "webdav"] | None = None,
    sort: Literal["updated", "added", "last_played", "collection", "favorited"] = "updated",
    limit: int = 100,
    offset: int = 0,
    video_id: str | None = None,
    video_ids: str | None = None,
    person_id: str | None = None,
    _page: dict | None = None,
    media_type: Literal["all", "video", "image"] = "video",
):
    args: list[object] = []
    filters: list[str] = ["v.available=1"]
    if media_type != "all":
        filters.append("v.media_type=?")
        args.append(media_type)
    if unassigned_only:
        filters.append("NOT EXISTS(SELECT 1 FROM collection_videos own WHERE own.video_id=v.id)")
    if q and q.strip():
        filters.append("(v.display_name ILIKE ? OR coalesce(vm.title,'') ILIKE ?)")
        args.extend([f"%{q.strip()}%"] * 2)
    if video_id:
        filters.append("v.id=?")
        args.append(video_id)
    if video_ids is not None:
        selected_ids = video_ids.split(",")[:100]
        filters.append(f"v.id IN ({','.join('?' for _ in selected_ids)})")
        args.extend(selected_ids)
    if source_id:
        filters.append("v.source_id=?")
        args.append(source_id)
    selected_tags = [value for value in (tag_ids or "").split(",") if value]
    if selected_tags:
        filters.append(
            f"EXISTS(SELECT 1 FROM video_tags filter_vt WHERE filter_vt.video_id=v.id "
            f"AND filter_vt.tag_id IN ({','.join('?' for _ in selected_tags)}))"
        )
        args.extend(selected_tags)
    if min_width is not None:
        filters.append("coalesce(v.width,0)>=?")
        args.append(max(0, min_width))
    if min_duration_ms is not None:
        filters.append("coalesce(v.duration_ms,0)>=?")
        args.append(max(0, min_duration_ms))
    if has_people is not None:
        expression = (
            "(EXISTS(SELECT 1 FROM faces ff WHERE ff.video_id=v.id) "
            "OR EXISTS(SELECT 1 FROM video_actors fva WHERE fva.video_id=v.id))"
        )
        filters.append(expression if has_people else f"NOT {expression}")
    if person_id is not None:
        filters.append(
            "(EXISTS(SELECT 1 FROM faces pf WHERE pf.video_id=v.id AND pf.person_id=?) "
            "OR EXISTS(SELECT 1 FROM video_actors pva JOIN actors pa ON pa.id=pva.actor_id "
            "WHERE pva.video_id=v.id AND pa.person_id=?))"
        )
        args.extend([person_id, person_id])
    organized_expression = (
        "(vm.video_id IS NOT NULL OR EXISTS(SELECT 1 FROM video_tags ovt WHERE ovt.video_id=v.id) "
        "OR EXISTS(SELECT 1 FROM video_actors ova WHERE ova.video_id=v.id))"
    )
    if organized is not None:
        filters.append(organized_expression if organized else f"NOT {organized_expression}")
    if favorite is not None:
        filters.append("coalesce(vs.favorited,0)=?")
        args.append(int(favorite))
    if liked is not None:
        filters.append("coalesce(vs.liked,0)=?")
        args.append(int(liked))
    if continue_only:
        filters.append("v.media_type='video'")
        filters.append("coalesce(vs.progress_ms,0)>0 AND coalesce(vs.completed,0)=0")
    if played_only:
        filters.append("vs.last_played_at IS NOT NULL")
    if series is not None:
        normalized_series = series.strip()
        if normalized_series:
            filters.append("lower(coalesce(c.name,vm.series))=lower(?)")
            args.append(normalized_series)
        else:
            filters.append("(c.id IS NULL AND (vm.series IS NULL OR trim(vm.series)=''))")
    if collection_id is not None:
        filters.append("cv.collection_id=?")
        args.append(collection_id)
    if source_mode == "local":
        filters.append("s.kind='local'")
    elif source_mode in {"encrypted", "direct"}:
        filters.append("(s.config_json::jsonb ->> 'mode')=?")
        args.append(source_mode)
    elif source_mode == "webdav":
        filters.append("s.kind='webdav' AND coalesce(s.config_json::jsonb ->> 'driver','webdav')='webdav'")
    page_columns = {
        "updated": [("v.updated_at", "DESC")],
        "added": [("v.created_at", "DESC")],
        "last_played": [("vs.last_played_at", "DESC")],
        "favorited": [("vs.favorited_at", "DESC")],
        "collection": [("cv.position", "ASC"), ("cv.added_at", "ASC")],
    }[sort]
    if _page is not None:
        filters.extend(["v.created_at<=?", "v.updated_at<=?"])
        args.extend([_page["snapshot"], _page["snapshot"]])
        last = _page.get("last")
        if last is not None:
            if not isinstance(last, list) or len(last) != len(page_columns) + 1:
                raise HTTPException(422, "分页游标无效，请刷新")
            parts, prefix, prefix_args = [], [], []
            for (column, direction), value in zip([*page_columns, ("v.id", "ASC")], last, strict=True):
                if value is not None:
                    numeric = column == "cv.position"
                    if (
                        numeric
                        and (type(value) not in (int, float) or abs(value) > 2**63 - 1 or not math.isfinite(value))
                    ) or (not numeric and not isinstance(value, str)):
                        raise HTTPException(422, "分页游标无效，请刷新")
                elif column == "v.id":
                    raise HTTPException(422, "分页游标无效，请刷新")
                if value is None:
                    step, step_args = "false", []
                    equal, equal_args = f"{column} IS NULL", []
                else:
                    step = f"{column}{'<' if direction == 'DESC' else '>'}?"
                    if direction == "DESC":
                        step = f"({step} OR {column} IS NULL)"
                    step_args = [value]
                    equal, equal_args = f"{column}=?", [value]
                parts.append("(" + " AND ".join([*prefix, step]) + ")")
                args.extend([*prefix_args, *step_args])
                prefix.append(equal)
                prefix_args.extend(equal_args)
            filters.append("(" + " OR ".join(parts) + ")")
    where = f"WHERE {' AND '.join(filters)}" if filters else ""
    ordering = {
        "updated": "v.updated_at DESC,v.id",
        "added": "v.created_at DESC,v.id",
        "last_played": "vs.last_played_at DESC NULLS LAST,v.id",
        "favorited": "vs.favorited_at DESC NULLS LAST,v.id",
        "collection": "cv.position,cv.added_at,v.id",
    }[sort]
    if sort == "collection" and collection_id is None:
        raise HTTPException(422, "sort=collection 需要 collection_id")
    collection_filter = ""
    if collection_id is not None:
        collection_filter = " AND cv0.collection_id=?"
        args.insert(0, collection_id)
    elif series and series.strip():
        collection_filter = " AND lower(c0.name)=lower(?)"
        args.insert(0, series.strip())
    collection_join = (
        "LEFT JOIN LATERAL (SELECT cv0.* FROM collection_videos cv0 "
        "JOIN collections c0 ON c0.id=cv0.collection_id WHERE cv0.video_id=v.id"
        + collection_filter
        + " ORDER BY cv0.added_at,cv0.collection_id LIMIT 1) cv ON true "
        "LEFT JOIN collections c ON c.id=cv.collection_id "
    )
    args.extend([min(max(limit, 1), 500), max(offset, 0)])
    tag_items_by_video: dict[str, list[dict]] = {}
    with app.db.read() as conn:
        # Materialize the page before evaluating cover/frame/actor projections.
        # Keep filtering and rendering in one database snapshot.
        page_sql = (
            "SELECT v.id,"
            + ",".join(f"{column} AS page_sort_{i}" for i, (column, _) in enumerate(page_columns))
            + " FROM videos v JOIN sources s ON s.id=v.source_id "
            "LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            f"{collection_join if collection_id is not None or series is not None else ''}"
            "LEFT JOIN video_state vs ON vs.video_id=v.id "
            f"{where} ORDER BY {ordering} LIMIT ? OFFSET ?"
        )
        detail_args = [args[0]] if collection_filter else []
        rows = conn.execute(
            f"WITH page AS MATERIALIZED ({page_sql}) "
            "SELECT " + ",".join(f"page.page_sort_{i}" for i in range(len(page_columns))) + ","
            "v.id,v.source_id,v.display_name,v.source_key,v.size_bytes,v.modified_at,v.duration_ms,v.media_type,v.mime_type,v.image_format,"
            "v.width,v.height,v.codec,v.container,v.video_bitrate_bps,v.container_bitrate_bps,v.status,v.available,v.error,v.created_at,v.updated_at,"
            "v.fingerprint,v.basic_fingerprint,v.visual_model_version,v.ocr_model_version,v.faces_model_version,"
            "(SELECT version FROM video_covers WHERE video_id=v.id) AS cover_version,s.name AS source_name,"
            "s.kind AS source_kind,s.config_json,vm.title,vm.catalog_code,vm.studio,"
            "coalesce(c.name,vm.series) AS series,c.id AS collection_id,c.name AS collection_name,"
            "cv.position AS collection_position,vm.release_date,"
            "vm.description,(SELECT f.id FROM frames f WHERE f.video_id=v.id ORDER BY "
            "(f.id=v.auto_cover_frame_id) DESC NULLS LAST,f.timestamp_ms LIMIT 1) "
            "AS frame_id,(SELECT string_agg(a.name,'||' ORDER BY a.name) FROM video_actors va "
            "JOIN actors a ON a.id=va.actor_id WHERE va.video_id=v.id) AS actor_names,"
            "(SELECT string_agg(t.name,'||' ORDER BY t.name) FROM video_tags vt "
            "JOIN tags t ON t.id=vt.tag_id WHERE vt.video_id=v.id) AS tag_names,"
            "coalesce(vs.liked,0) AS liked,coalesce(vs.favorited,0) AS favorited,vs.favorited_at,"
            "coalesce(vs.progress_ms,0) AS progress_ms,coalesce(vs.completed,0) AS completed,vs.last_played_at "
            "FROM page JOIN videos v ON v.id=page.id "
            "JOIN sources s ON s.id=v.source_id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            f"{collection_join}"
            "LEFT JOIN video_state vs ON vs.video_id=v.id "
            f"ORDER BY {ordering}",
            [*args, *detail_args],
        ).fetchall()
        video_ids = [row["id"] for row in rows]
        if video_ids:
            tag_rows = conn.execute(
                "SELECT vt.video_id,t.id,t.name,t.group_id,g.name AS group_name,g.selection_mode "
                "FROM video_tags vt JOIN tags t ON t.id=vt.tag_id "
                "JOIN tag_groups g ON g.id=t.group_id "
                f"WHERE vt.video_id IN ({','.join('?' for _ in video_ids)}) "
                "ORDER BY vt.video_id,g.sort_order,g.name,t.name",
                video_ids,
            ).fetchall()
            for tag_row in tag_rows:
                value = dict(tag_row)
                video_id = value.pop("video_id")
                tag_items_by_video.setdefault(video_id, []).append(value)
    result = []
    model_versions = app.models.component_versions()
    for row in rows:
        item = dict(row)
        page_values = [item.pop(f"page_sort_{i}") for i in range(len(page_columns))]
        if _page is not None:
            _page.setdefault("keys", []).append([*page_values, item["id"]])
        config = json.loads(item.pop("config_json"))
        item["title"] = item["title"] or item["display_name"]
        actor_names = item.pop("actor_names")
        tag_names = item.pop("tag_names")
        item["actors"] = actor_names.split("||") if actor_names else []
        item["tags"] = tag_names.split("||") if tag_names else []
        item["tag_items"] = tag_items_by_video.get(item["id"], [])
        frame_id = item.pop("frame_id")
        item["thumbnail_url"] = (
            f"/api/v1/videos/{item['id']}/cover?v={item['cover_version']}"
            if item["cover_version"]
            else f"/api/v1/frames/{frame_id}/thumbnail"
            if frame_id
            else None
        )
        item["preview_url"] = f"/api/v1/media/{item['id']}/preview" if item["media_type"] == "image" else None
        item["playback_url"] = None if item["media_type"] == "image" else f"/api/v1/videos/{item['id']}/stream"
        item["download_url"] = f"/api/v1/media/{item['id']}/download"
        item["source_driver"] = config.get("driver", item["source_kind"])
        item["source_mode"] = config.get("mode")
        basic_ready = bool(item.pop("basic_fingerprint") == item.pop("fingerprint"))
        index_state = {"basic": "ready" if basic_ready else ("failed" if item["status"] == "error" else "pending")}
        for capability in ("visual", "ocr", "faces"):
            indexed_version = item.pop(f"{capability}_model_version")
            current_version = model_versions[capability]
            if not current_version:
                state = "unavailable"
            elif not basic_ready or not indexed_version:
                state = "pending"
            elif indexed_version != current_version:
                state = "outdated"
            else:
                state = "ready"
            index_state[capability] = state
        item["index_state"] = index_state
        result.append(item)
    return result


@router.get("/v1/home/feed")
def mobile_home_feed(
    app: Annotated[Services, Depends(services)],
    current_user: Annotated[dict, Depends(require_auth)],
    channel: Literal["recommended", "latest", "unorganized"] = "recommended",
    cursor: str | None = None,
    limit: int = 24,
):
    limit = min(max(limit, 1), 60)
    kind = f"home:{channel}"
    try:
        seed, snapshot, last_order, last_id = (
            decode_cursor(cursor, kind, 4) if cursor else [uuid.uuid4().hex, utcnow(), None, None]
        )
        if not all(isinstance(value, str) and len(value) <= 80 for value in [seed, snapshot]):
            raise ValueError("分页游标无效，请刷新")
        if last_order is not None and (not isinstance(last_order, str) or not isinstance(last_id, str)):
            raise ValueError("分页游标无效，请刷新")
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    mixed = channel == "recommended"
    order = "md5(v.id || ?)" if mixed else "v.created_at"
    args: list[object] = [seed] if mixed else []
    filters = ["v.available=1", "COALESCE(v.media_type,'video')='video'", "v.created_at<=?"]
    args.append(snapshot)
    if channel == "unorganized":
        filters.append(
            "NOT (EXISTS(SELECT 1 FROM video_metadata vm WHERE vm.video_id=v.id) "
            "OR EXISTS(SELECT 1 FROM video_tags vt WHERE vt.video_id=v.id) "
            "OR EXISTS(SELECT 1 FROM video_actors va WHERE va.video_id=v.id))"
        )
    if last_order is not None:
        key = "md5(v.id || ?)" if mixed else "v.created_at"
        comparison = ">" if mixed else "<"
        filters.append(f"({key} {comparison} ? OR ({key}=? AND v.id>?))")
        if mixed:
            args.extend([seed, last_order, seed, last_order, last_id])
        else:
            args.extend([last_order, last_order, last_id])
    args.append(limit + 1)
    with app.db.read() as conn:
        rows = conn.execute(
            f"SELECT v.id,{order} AS page_order FROM videos v WHERE "
            + " AND ".join(filters)
            + f" ORDER BY page_order {'ASC' if mixed else 'DESC'},v.id LIMIT ?",
            args,
        ).fetchall()
    page = rows[:limit]
    items = videos(app, current_user, video_ids=",".join(row["id"] for row in page), limit=limit) if page else []
    by_id = {item["id"]: item for item in items}
    next_cursor = (
        encode_cursor(kind, [seed, snapshot, str(page[-1]["page_order"]), page[-1]["id"]])
        if len(rows) > limit
        else None
    )
    return {"items": [by_id[row["id"]] for row in page if row["id"] in by_id], "next_cursor": next_cursor}


@router.get("/v1/videos/page")
def videos_page(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    source_id: str | None = None,
    tag_ids: str | None = None,
    min_width: int | None = None,
    min_duration_ms: int | None = None,
    has_people: bool | None = None,
    organized: bool | None = None,
    unassigned_only: bool = False,
    q: str | None = None,
    favorite: bool | None = None,
    liked: bool | None = None,
    continue_only: bool = False,
    played_only: bool = False,
    series: str | None = None,
    collection_id: str | None = None,
    source_mode: Literal["local", "encrypted", "direct", "webdav"] | None = None,
    sort: Literal["updated", "added", "last_played", "collection", "favorited"] = "updated",
    limit: int = 100,
    cursor: str | None = None,
    video_id: str | None = None,
    video_ids: str | None = None,
    person_id: str | None = None,
    media_type: Literal["all", "video", "image"] = "video",
):
    options = locals().copy()
    options.pop("cursor")
    scope = {key: value for key, value in options.items() if key not in {"app", "_", "limit"}}
    kind = "videos:" + hashlib.sha256(json.dumps(scope, sort_keys=True).encode()).hexdigest()[:24]
    try:
        snapshot, last = decode_cursor(cursor, kind, 2) if cursor else [utcnow(), None]
        if not isinstance(snapshot, str):
            raise ValueError
        datetime.fromisoformat(snapshot)
    except (ValueError, TypeError) as exc:
        raise HTTPException(422, "分页游标无效，请刷新") from exc
    limit = min(max(limit, 1), 499)
    state = {"snapshot": snapshot, "last": last}
    options["limit"] = limit + 1
    items = _videos(**options, _page=state)
    more = len(items) > limit
    return {
        "items": items[:limit],
        "next_cursor": encode_cursor(kind, [snapshot, state["keys"][limit - 1]]) if more else None,
    }


def media_list(*args, **kwargs):
    kwargs.setdefault("media_type", "all")
    return videos(*args, **kwargs)


def media_page(*args, **kwargs):
    kwargs.setdefault("media_type", "all")
    return videos_page(*args, **kwargs)


for _handler, _original, _path in ((media_list, videos, "/v1/media"), (media_page, videos_page, "/v1/media/page")):
    _signature = _media_inspect.signature(_original)
    _handler.__signature__ = _signature.replace(parameters=[
        p.replace(default="all") if p.name == "media_type" else p
        for p in _signature.parameters.values()
    ])
    router.add_api_route(_path, _handler, methods=["GET"])


@router.get("/v1/media/{video_id}/preview")
def image_preview(video_id: str, app: Annotated[Services, Depends(services)],
                  _: Annotated[dict, Depends(require_media_auth)]):
    with app.db.read() as conn:
        row = conn.execute("SELECT media_type,available FROM videos WHERE id=?", (video_id,)).fetchone()
    if not row or not row["available"] or row["media_type"] != "image":
        raise HTTPException(404, "图片不存在")
    path = app.settings.thumbnails_dir / video_id / "image-preview.webp"
    if not path.is_file():
        raise HTTPException(409, "图片预览尚未就绪，请查看处理任务")
    return FileResponse(path, media_type="image/webp", headers={"Cache-Control": "private, no-cache"})


@router.get("/v1/videos/{video_id}")
def video_detail(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    current_user: Annotated[dict, Depends(require_auth)],
    media_type: Literal["all", "video", "image"] = "video",
):
    items = videos(app, current_user, video_id=video_id, limit=1, media_type=media_type)
    if not items:
        raise HTTPException(404, "视频不存在")
    result = items[0]
    with app.db.read() as conn:
        metadata = conn.execute("SELECT * FROM video_metadata WHERE video_id=?", (video_id,)).fetchone()
        memberships = conn.execute(
            "SELECT c.id,c.name,ci.parent_id FROM collection_videos cv JOIN collections c ON c.id=cv.collection_id "
            "LEFT JOIN collection_items ci ON ci.collection_id=c.id AND ci.video_id=cv.video_id "
            "AND ci.kind='video' WHERE cv.video_id=? ORDER BY c.name,c.id",
            (video_id,),
        ).fetchall()
    result["metadata"] = dict(metadata) if metadata else {}
    result["collections"] = [dict(row) for row in memberships]
    result["metadata_patch_mode"] = "partial"
    return result


COLLECTION_SELECT = (
    "SELECT c.id,c.name,c.description,c.cover_video_id,c.created_at,c.updated_at,"
    "(SELECT cc.version FROM collection_covers cc WHERE cc.target_id=c.id) AS node_cover_version,"
    "(SELECT '/api/v1/videos/' || vc.video_id || '/cover?v=' || vc.version FROM "
    "video_covers vc WHERE vc.video_id=coalesce(c.cover_video_id,(SELECT "
    "ordered.video_id FROM collection_videos ordered WHERE "
    "ordered.collection_id=c.id ORDER BY ordered.position,ordered.added_at LIMIT "
    "1))) AS custom_cover_url,"
    "count(cv.video_id) AS video_count,coalesce(sum(CASE WHEN v.available=1 THEN v.duration_ms ELSE 0 END),0) "
    "AS duration_ms,(SELECT f.id FROM frames f WHERE f.video_id=coalesce(c.cover_video_id,"
    "(SELECT ordered.video_id FROM collection_videos ordered WHERE ordered.collection_id=c.id "
    "ORDER BY ordered.position,ordered.added_at LIMIT 1)) ORDER BY (f.id=(SELECT "
    "av.auto_cover_frame_id FROM videos av WHERE av.id=f.video_id)) DESC NULLS "
    "LAST,f.timestamp_ms LIMIT 1) AS frame_id "
    "FROM collections c LEFT JOIN collection_videos cv ON cv.collection_id=c.id "
    "LEFT JOIN videos v ON v.id=cv.video_id "
)


def _collection_payload(row: sqlite3.Row) -> dict:
    return {
        "id": row["id"],
        "name": row["name"],
        "description": row["description"] or "",
        "cover_video_id": row["cover_video_id"],
        "video_count": int(row["video_count"] or 0),
        "duration_ms": int(row["duration_ms"] or 0),
        "thumbnail_url": (f"/api/v1/collections/{row['id']}/cover?v={row['node_cover_version']}"
                          if row['node_cover_version'] else None) or row["custom_cover_url"]
        or (f"/api/v1/frames/{row['frame_id']}/thumbnail" if row["frame_id"] else None),
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


def _read_collection(conn: sqlite3.Connection, collection_id: str) -> sqlite3.Row | None:
    return conn.execute(
        COLLECTION_SELECT + "WHERE c.id=? GROUP BY c.id",
        (collection_id,),
    ).fetchone()


@router.get("/v1/media/{video_id}")
def media_detail(video_id: str, app: Annotated[Services, Depends(services)],
                 current_user: Annotated[dict, Depends(require_auth)]):
    return video_detail(video_id, app, current_user, media_type="all")


@router.get("/v1/collections")
def list_collections(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        rows = conn.execute(COLLECTION_SELECT + "GROUP BY c.id ORDER BY c.updated_at DESC,c.name").fetchall()
    return [_collection_payload(row) for row in rows]


@router.get("/v1/home")
def home_feed(
    app: Annotated[Services, Depends(services)],
    current_user: Annotated[dict, Depends(require_auth)],
    item_limit: int = 10,
    tag_limit: int = 3,
):
    """Return a bounded, deterministic home feed instead of a flat library dump."""

    item_limit = min(max(item_limit, 4), 20)
    tag_limit = min(max(tag_limit, 0), 6)
    with app.db.read() as conn:
        summary = conn.execute(
            "SELECT count(*) AS video_count,max(updated_at) AS updated_at FROM videos WHERE available=1 AND COALESCE(media_type,'video')='video'"
        ).fetchone()
        unorganized_count = int(
            conn.execute(
                "SELECT count(*) AS total FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                "WHERE v.available=1 AND COALESCE(v.media_type,'video')='video' AND NOT (vm.video_id IS NOT NULL "
                "OR EXISTS(SELECT 1 FROM video_tags vt WHERE vt.video_id=v.id) "
                "OR EXISTS(SELECT 1 FROM video_actors va WHERE va.video_id=v.id))"
            ).fetchone()["total"]
        )
        tag_rows = conn.execute(
            "SELECT t.id,t.name,t.group_id,g.name AS group_name,g.sort_order,"
            "count(DISTINCT vt.video_id) AS video_count "
            "FROM tags t JOIN tag_groups g ON g.id=t.group_id "
            "JOIN video_tags vt ON vt.tag_id=t.id JOIN videos v ON v.id=vt.video_id "
            "WHERE v.available=1 AND COALESCE(v.media_type,'video')='video' GROUP BY t.id,t.name,t.group_id,g.name,g.sort_order "
            "HAVING count(DISTINCT vt.video_id)>=2 "
            "ORDER BY video_count DESC,g.sort_order,g.name,t.name LIMIT ?",
            (tag_limit,),
        ).fetchall()

    recent = videos(app, current_user, sort="added", limit=item_limit)
    collection_items = [item for item in list_collections(app, current_user) if item["video_count"] > 0]
    categories = [
        {
            "id": f"tag:{row['id']}",
            "tag_id": row["id"],
            "title": row["name"],
            "group_name": row["group_name"],
            "total": int(row["video_count"]),
            "items": videos(app, current_user, tag_ids=row["id"], limit=item_limit),
        }
        for row in tag_rows
    ]
    unorganized_items = (
        videos(app, current_user, organized=False, sort="added", limit=item_limit) if unorganized_count else []
    )
    hide_unorganized = unorganized_count <= item_limit and {item["id"] for item in unorganized_items} == {
        item["id"] for item in recent
    }
    actor_items = sorted(
        (item for item in list_actors(app, current_user) if int(item["video_count"] or 0) > 0),
        key=lambda item: (-int(item["video_count"] or 0), str(item["name"]).casefold()),
    )[:item_limit]
    return {
        "video_count": int(summary["video_count"] or 0),
        "updated_at": summary["updated_at"],
        "recent": {"id": "recent", "title": "最近新增", "total": int(summary["video_count"] or 0), "items": recent},
        "collections": {"total": len(collection_items), "items": collection_items[:item_limit]},
        "categories": categories,
        "people": actor_items,
        "unorganized": None
        if not unorganized_count or hide_unorganized
        else {"id": "unorganized", "title": "待整理", "total": unorganized_count, "items": unorganized_items},
    }


@router.post("/v1/collections", status_code=201)
def add_collection(
    body: CollectionCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    name = body.name.strip()
    if not name:
        raise HTTPException(400, "合集名称不能为空")
    try:
        with app.db.transaction() as conn:
            identity, previous = receipt(conn, _, idempotency_key, "collection:create", body.model_dump())
            if previous is not None:
                return previous
            if collection_by_name(conn, name):
                raise HTTPException(409, "已存在同名合集")
            collection_id = create_collection(conn, name, body.description)
            if body.video_ids:
                assign_videos(conn, collection_id, body.video_ids)
            row = _read_collection(conn, collection_id)
            result = _collection_payload(row)
            save_receipt(conn, identity, result)
    except KeyError as exc:
        raise HTTPException(404, {"message": "部分视频不存在", "video_ids": exc.args[0]}) from exc
    return result


@router.get("/v1/collections/{collection_id}")
def get_collection(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
    summary_only: bool = False,
    media_type: Literal["all", "video", "image"] = "video",
):
    with app.db.read() as conn:
        row = _read_collection(conn, collection_id)
        items = collection_tree(conn, collection_id) if row and not summary_only else []
        item_metadata = video_item_metadata(conn, collection_id) if row and not summary_only else {}
    if not row:
        raise HTTPException(404, "合集不存在")
    result = _collection_payload(row)
    if summary_only:
        return result
    result["videos"] = videos(
        app,
        auth,
        collection_id=collection_id,
        sort="collection",
        limit=500,
        media_type=media_type,
    )
    for video in result["videos"]:
        video.update(item_metadata.get(str(video["id"]), {}))

    by_video = {str(video["id"]): video for video in result["videos"]}

    def attach(nodes: list[dict]) -> None:
        for node in nodes:
            if node["kind"] == "group":
                attach(node["children"])
            else:
                node["video"] = by_video.get(str(node["video_id"]))

    attach(items)
    result["items"] = items
    return result


@router.get('/v1/collections/{collection_id}/directory')
def collection_directory(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
    parent_id: str | None = None,
    sort: Literal['default', 'name', 'added', 'updated'] = 'default',
    descending: bool = False,
    media_type: Literal['all', 'video', 'image'] = 'all',
    cursor: str | None = None,
    limit: int = Query(default=60, ge=1, le=100),
):
    from .collection_directory import directory
    try:
        with app.db.read() as conn:
            result = directory(conn, collection_id, parent_id, sort, descending, media_type, cursor, limit)
            result['collection'] = _collection_payload(_read_collection(conn, collection_id))
        ids = [item['video_id'] for item in result['items'] if item['kind'] == 'video']
        records = {
            row['id']: row for row in videos(app, auth, video_ids=','.join(ids), limit=100, media_type='all')
        } if ids else {}
        for item in result['items']:
            if item['kind'] == 'video':
                item['video'] = records.get(item['video_id'])
        return result
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get('/v1/collections/{collection_id}/cover/candidates')
def collection_cover_candidates(
    collection_id: str, app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)], group_id: str | None = None,
    cursor: str | None = None, limit: int = Query(default=24, ge=1, le=48),
):
    from .collection_covers import CollectionCovers
    try:
        return CollectionCovers(app.covers).candidates(collection_id, group_id, cursor, limit)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get('/v1/collections/{collection_id}/cover/pending')
def collection_cover_pending(
    collection_id: str, app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)], group_id: str | None = None,
):
    from .collection_covers import CollectionCovers
    with app.db.read() as conn:
        try:
            CollectionCovers.validate(conn, collection_id, group_id)
        except LookupError as exc:
            raise HTTPException(404, str(exc)) from exc
        row = conn.execute(
            "SELECT j.id AS job_id,j.status,j.message,j.pause_reason FROM jobs j JOIN collection_covers c "
            "ON c.pending_version=j.payload_json::jsonb->>'version' WHERE c.target_id=? "
            "AND j.kind='set_video_cover' AND j.status IN ('queued','running') ORDER BY j.created_at DESC LIMIT 1",
            (group_id or collection_id,),
        ).fetchone()
    return dict(row) if row else {}


@router.post('/v1/collections/{collection_id}/cover', status_code=202)
async def set_collection_cover(
    collection_id: str, app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
    group_id: str | None = None,
    file: Annotated[UploadFile | None, File()] = None,
    frame_id: Annotated[str | None, Form()] = None,
):
    from .collection_covers import CollectionCovers
    from .covers import MAX_COVER_BYTES
    try:
        data = await file.read(MAX_COVER_BYTES + 1) if file else None
        return await asyncio.to_thread(CollectionCovers(app.covers).submit, collection_id, group_id, data, frame_id)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.delete('/v1/collections/{collection_id}/cover', status_code=204)
def restore_collection_cover(
    collection_id: str, app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)], group_id: str | None = None,
):
    from .collection_covers import CollectionCovers
    try:
        CollectionCovers(app.covers).restore(collection_id, group_id)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc


@router.get('/v1/collections/{collection_id}/cover')
def collection_cover_image(
    collection_id: str, app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_media_auth)], group_id: str | None = None,
):
    from .collection_covers import CollectionCovers
    try:
        path = CollectionCovers(app.covers).read(collection_id, group_id)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    if not path or not path.is_file():
        raise HTTPException(404, '自定义封面不存在')
    return Response(content=path.read_bytes(), media_type='image/webp',
                    headers={'Cache-Control': 'private, max-age=0, must-revalidate'})


@router.patch("/v1/collections/{collection_id}")
def update_collection(
    collection_id: str,
    body: CollectionUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            existing = conn.execute("SELECT * FROM collections WHERE id=?", (collection_id,)).fetchone()
            if not existing:
                raise HTTPException(404, "合集不存在")
            updates: list[str] = []
            args: list[object] = []
            if "name" in body.model_fields_set:
                name = (body.name or "").strip()
                if not name:
                    raise HTTPException(400, "合集名称不能为空")
                duplicate = collection_by_name(conn, name)
                if duplicate and duplicate["id"] != collection_id:
                    raise HTTPException(409, "已存在同名合集，可使用合并功能")
                updates.append("name=?")
                args.append(name)
                conn.execute(
                    "UPDATE video_metadata SET series=?,updated_at=? WHERE video_id IN "
                    "(SELECT video_id FROM collection_videos WHERE collection_id=?)",
                    (name, utcnow(), collection_id),
                )
            if "description" in body.model_fields_set:
                updates.append("description=?")
                args.append((body.description or "").strip())
            if "cover_video_id" in body.model_fields_set:
                if (
                    body.cover_video_id
                    and not conn.execute(
                        "SELECT 1 FROM collection_videos WHERE collection_id=? AND video_id=?",
                        (collection_id, body.cover_video_id),
                    ).fetchone()
                ):
                    raise HTTPException(400, "代表视频必须属于当前合集")
                updates.append("cover_video_id=?")
                args.append(body.cover_video_id)
            if updates:
                updates.append("updated_at=?")
                args.append(utcnow())
                args.append(collection_id)
                conn.execute(f"UPDATE collections SET {','.join(updates)} WHERE id=?", args)
            row = _read_collection(conn, collection_id)
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "已存在同名合集") from exc
    assert row is not None
    return _collection_payload(row)


@router.delete("/v1/collections/{collection_id}")
def delete_collection(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            detached = dissolve_collection(conn, collection_id)
    except LookupError as exc:
        raise HTTPException(404, "合集不存在") from exc
    return {"id": collection_id, "detached_videos": detached}


class CollectionOperationBody(BaseModel):
    action: Literal["copy", "move"]
    source_collection_id: str | None = None
    request_id: str | None = Field(default=None, min_length=8, max_length=128, pattern=r"^[A-Za-z0-9_-]+$")
    item_ids: list[str] = Field(min_length=1, max_length=500)
    target_collection_id: str | None = None
    target_parent_id: str | None = None


@router.post("/v1/collections/operations")
def collection_operation(
    body: CollectionOperationBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    from .collection_operations import operate
    try:
        with app.db.transaction() as conn:
            identity, replay = receipt(conn, _, idempotency_key, "collection:operate", body.model_dump())
            if replay is not None:
                return replay
            conn.execute("SELECT pg_advisory_xact_lock(hashtext(?))", ("collection-operations",))
            payload = body.model_dump(exclude={"request_id"})
            fingerprint = hashlib.sha256(json.dumps(payload, sort_keys=True).encode()).hexdigest()
            request_id = body.request_id
            if request_id and _.get("scoped"):
                request_id = hashlib.sha256(f"{search_owner(_)}:{request_id}".encode()).hexdigest()
            if request_id:
                previous = conn.execute(
                    "SELECT fingerprint,result_json FROM collection_operation_receipts WHERE id=?", (request_id,)
                ).fetchone()
                if previous:
                    if previous["fingerprint"] != fingerprint:
                        raise HTTPException(409, "操作编号已用于不同请求")
                    result = json.loads(previous["result_json"])
                    save_receipt(conn, identity, result)
                    return result
            result = operate(conn, **payload)
            if request_id:
                conn.execute(
                    "INSERT INTO collection_operation_receipts(id,fingerprint,result_json,created_at) VALUES(?,?,?,?)",
                    (request_id, fingerprint, json.dumps(result), utcnow()),
                )
            save_receipt(conn, identity, result)
            return result
    except KeyError as exc:
        raise HTTPException(404, "部分视频已不存在，请刷新") from exc
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "合集内容已变化，请刷新后重试") from exc


@router.post("/v1/collections/{collection_id}/videos")
def add_collection_videos(
    collection_id: str,
    body: CollectionVideosBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    try:
        with app.db.transaction() as conn:
            identity, previous = receipt(
                conn, _, idempotency_key, f"collection:{collection_id}:add", body.model_dump(),
            )
            if previous is not None:
                return previous
            if body.unassigned_only:
                ids = sorted(set(body.video_ids))
                placeholders = ",".join("?" for _ in ids)
                conn.execute(
                    f"SELECT id FROM videos WHERE id IN ({placeholders}) ORDER BY id FOR UPDATE", ids
                ).fetchall()
                conflicts = conn.execute(
                    "SELECT v.id FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                    f"WHERE v.id IN ({placeholders}) "
                    "AND EXISTS(SELECT 1 FROM collection_videos cv WHERE cv.video_id=v.id)",
                    ids,
                ).fetchall()
                if conflicts:
                    raise HTTPException(
                        409, {"message": "部分视频已加入合集，请刷新选择", "video_ids": [r["id"] for r in conflicts]}
                    )
            updated = assign_videos(
                conn,
                collection_id,
                body.video_ids,
                body.position,
                body.parent_id,
                append=True,
                move_existing=True,
            )
            result = {"collection_id": collection_id, "updated": updated}
            save_receipt(conn, identity, result)
    except LookupError as exc:
        raise HTTPException(404, "合集不存在") from exc
    except KeyError as exc:
        raise HTTPException(404, {"message": "部分视频不存在", "video_ids": exc.args[0]}) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return result


@router.post("/v1/collections/{collection_id}/groups", status_code=201)
def add_collection_group(
    collection_id: str,
    body: CollectionGroupCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            group_id = create_group(conn, collection_id, body.name, body.parent_id, body.position)
            items = collection_tree(conn, collection_id)
    except LookupError as exc:
        raise HTTPException(404, "合集不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "同一层级已存在同名分组") from exc

    def find(nodes: list[dict]) -> dict | None:
        for node in nodes:
            if node["id"] == group_id:
                return node
            if node["kind"] == "group" and (found := find(node["children"])):
                return found
        return None

    return find(items)


@router.patch("/v1/collections/{collection_id}/groups/{group_id}")
def update_collection_group(
    collection_id: str,
    group_id: str,
    body: CollectionGroupUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            rename_group(conn, collection_id, group_id, body.name)
    except LookupError as exc:
        raise HTTPException(404, "分组不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "同一层级已存在同名分组") from exc
    return {"id": group_id, "name": body.name.strip()}


@router.delete("/v1/collections/{collection_id}/groups/{group_id}")
def remove_collection_group(
    collection_id: str,
    group_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            promoted = delete_group(conn, collection_id, group_id)
    except LookupError as exc:
        raise HTTPException(404, "分组不存在") from exc
    return {"id": group_id, "promoted_items": promoted}


@router.patch("/v1/collections/{collection_id}/items/{item_id}/move")
def move_collection_item(
    collection_id: str,
    item_id: str,
    body: CollectionItemMoveBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            move_item(conn, collection_id, item_id, body.parent_id, body.position)
    except LookupError as exc:
        raise HTTPException(404, "合集节点不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "目标层级已存在同名分组") from exc
    return {"id": item_id, "parent_id": body.parent_id, "position": body.position}


@router.delete("/v1/collections/{collection_id}/videos/{video_id}")
def remove_collection_video(
    collection_id: str,
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.transaction() as conn:
        if not conn.execute(
            "SELECT 1 FROM collection_videos WHERE collection_id=? AND video_id=?",
            (collection_id, video_id),
        ).fetchone():
            raise HTTPException(404, "视频不在当前合集中")
        from .collection_operations import detach_videos
        detach_videos(conn, collection_id, [video_id])
    return {"collection_id": collection_id, "video_id": video_id}


@router.patch("/v1/collections/{collection_id}/videos/order")
def update_collection_order(
    collection_id: str,
    body: CollectionOrderBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
                raise HTTPException(404, "合集不存在")
            updated = reorder_videos(conn, collection_id, body.video_ids)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"collection_id": collection_id, "updated": updated}


@router.get("/v1/collections/{collection_id}/tags")
def get_collection_tags(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM collections WHERE id=?", (collection_id,)).fetchone():
            raise HTTPException(404, "合集不存在")
        rows = conn.execute(
            "SELECT t.id,t.name,t.group_id,g.name AS group_name,g.selection_mode "
            "FROM collection_tags ct JOIN tags t ON t.id=ct.tag_id "
            "JOIN tag_groups g ON g.id=t.group_id WHERE ct.collection_id=? "
            "ORDER BY g.sort_order,g.name,t.name",
            (collection_id,),
        ).fetchall()
    return [dict(row) for row in rows]


@router.put("/v1/collections/{collection_id}/tags")
def update_collection_tags(
    collection_id: str,
    body: CollectionTagsBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            applied = set_collection_tags(conn, collection_id, body.tag_ids)
    except KeyError as exc:
        raise HTTPException(400, {"message": "包含不存在的标签", "tag_ids": exc.args[0]}) from exc
    except LookupError as exc:
        raise HTTPException(404, "合集不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"collection_id": collection_id, "tag_ids": list(dict.fromkeys(body.tag_ids)), "applied": applied}


@router.get("/v1/series")
def list_series(
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
):
    """Compatibility alias for clients released before collections."""
    with app.db.transaction() as conn:
        app.db._migrate_collections_v8(conn)
    return list_collections(app, auth)


@router.patch("/v1/series")
def update_series(
    body: SeriesUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    name = body.name.strip()
    new_name = body.new_name.strip()
    if not name or not new_name:
        raise HTTPException(400, "合集名称不能为空")
    with app.db.transaction() as conn:
        source = collection_by_name(conn, name)
        if not source:
            raise HTTPException(404, "合集不存在")
        target = collection_by_name(conn, new_name)
        if target and target["id"] != source["id"]:
            updated = merge_collections(conn, source["id"], target["id"])
        else:
            updated = conn.execute(
                "SELECT count(*) FROM collection_videos WHERE collection_id=?", (source["id"],)
            ).fetchone()[0]
            conn.execute("UPDATE collections SET name=?,updated_at=? WHERE id=?", (new_name, utcnow(), source["id"]))
            conn.execute(
                "UPDATE video_metadata SET series=?,updated_at=? WHERE video_id IN "
                "(SELECT video_id FROM collection_videos WHERE collection_id=?)",
                (new_name, utcnow(), source["id"]),
            )
    return {"name": name, "new_name": new_name, "updated": int(updated)}


@router.post("/v1/videos/series/bulk")
def bulk_video_series(
    body: BulkSeriesBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    series = body.series.strip() if isinstance(body.series, str) else None
    series = series or None
    try:
        with app.db.transaction() as conn:
            collection_id = get_or_create_collection(conn, series) if series else None
            updated = assign_videos(conn, collection_id, body.video_ids)
    except KeyError as exc:
        raise HTTPException(404, {"message": "部分视频不存在", "video_ids": exc.args[0]}) from exc
    return {"updated": updated, "series": series, "collection_id": collection_id}


_TTL_STATUS_LOCK = threading.Lock()
_TTL_STATUS_CACHE: dict[str, tuple[float, object]] = {}


def _ttl_status(app, key: str, ttl: float, producer):
    """昂贵的只读状态端点的极短 TTL 缓存（空 key = 强制刷新，不进缓存）。

    缓存按 app 实例分键：同一个进程里可能存在多个 Services（测试、多配置实例），
    用同一个键会把上一个实例的快照喂给下一个实例。
    """

    if not key:
        return producer()
    cache_key = f"{id(app)}:{key}"
    now = time.monotonic()
    with _TTL_STATUS_LOCK:
        hit = _TTL_STATUS_CACHE.get(cache_key)
        if hit is not None and now - hit[0] < ttl:
            return hit[1]
    value = producer()
    with _TTL_STATUS_LOCK:
        _TTL_STATUS_CACHE[cache_key] = (now, value)
        while len(_TTL_STATUS_CACHE) > 16:
            _TTL_STATUS_CACHE.pop(next(iter(_TTL_STATUS_CACHE)))
    return value


_JOB_LANES = ("ai", "transfer", "download", "scan", "cover")


def _parse_csv(value: str | None, allowed: tuple[str, ...], label: str) -> tuple[str, ...]:
    """把逗号分隔的查询参数解析成去重元组；未知取值直接 422。"""

    if not value:
        return ()
    names = tuple(dict.fromkeys(name.strip() for name in value.split(",") if name.strip()))
    unknown = [name for name in names if name not in allowed]
    if unknown:
        raise HTTPException(422, f"未知的{label}：{'、'.join(unknown)}")
    return names


_JOB_STATUSES = ("queued", "running", "completed", "failed", "cancelled")


def _parse_job_statuses(value: str | None) -> tuple[str, ...]:
    return _parse_csv(value, _JOB_STATUSES, "任务状态")


def _parse_job_lanes(value: str | None) -> tuple[str, ...]:
    """把 ``lanes=ai,scan`` 解析成通道元组；未知通道直接 422。

    任务中心只拥有部分通道（上传与下载归上传中心），所以它按多通道取数，
    这样 total 与 retryable_failed_count 天然只覆盖页面上真正拥有的行。
    """

    return _parse_csv(value, _JOB_LANES, "任务通道")


def _job_visible(kind: str, auth: dict) -> bool:
    return kind != "search_request" and (not auth.get("scoped") or kind in BUSINESS_JOB_KINDS)


def _assert_job_visible(app: Services, job_id: str, auth: dict) -> None:
    with app.db.read() as conn:
        row = conn.execute("SELECT kind FROM jobs WHERE id=?", (job_id,)).fetchone()
    if not row or not _job_visible(row["kind"], auth):
        raise KeyError("后台任务不存在")


@router.get("/v1/jobs")
async def jobs(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 100,
    view: Literal["history", "worklist"] = "history",
    page: int | None = None,
    page_size: int = 10,
    lane: Literal["ai", "transfer", "download", "scan"] | None = None,
    lanes: str | None = None,
    status: Literal["queued", "running", "completed", "failed", "cancelled"] | None = None,
    statuses: str | None = None,
    q: str | None = None,
    sort: Literal["recent", "oldest", "failed_first"] | None = None,
):
    selected = _parse_job_lanes(lanes)
    selected_statuses = _parse_job_statuses(statuses)
    if page is not None:
        if page < 1 or page_size < 1 or page_size > 50:
            raise HTTPException(422, "page 必须大于 0，page_size 必须在 1–50 之间")
        return await _background_api(
            app.jobs.paginate,
            page,
            page_size,
            lane=lane,
            lanes=selected,
            status=status,
            statuses=selected_statuses,
            query=q,
            worklist=view == "worklist",
            sort=sort,
            allowed_kinds=BUSINESS_JOB_KINDS if _.get("scoped") else None,
        )
    return await _background_api(
        app.jobs.list,
        limit,
        lane=lane,
        lanes=selected,
        status=status,
        statuses=selected_statuses,
        query=q,
        worklist=view == "worklist",
        sort=sort,
        allowed_kinds=BUSINESS_JOB_KINDS if _.get("scoped") else None,
    )


@router.get("/v1/jobs/queue/summary")
async def queue_summary(
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
):
    if auth.get("scoped"):
        raise HTTPException(403, "需要管理员权限")
    def read():
        return {
            "queues": app.jobs.queue_counts(),
            **app.models.pending_index_summary(),
        }
    return await _background_api(read)


@router.post("/v1/jobs/queue/{lane}/clear-failed")
def clear_queue_failures(
    lane: Literal["ai", "scan"],
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
):
    if auth.get("scoped"):
        raise HTTPException(403, "需要管理员权限")
    return {"removed": app.jobs.clear_queue_failures(lane)}


@router.get("/v1/jobs/{job_id}")
def job_status(job_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    with app.db.read() as conn:
        row = conn.execute("SELECT * FROM jobs WHERE id=?", (job_id,)).fetchone()
        if not row or not _job_visible(row["kind"], _):
            raise HTTPException(404, "任务不存在")
        return app.jobs._public(row)


@router.post("/v1/jobs/purge")
def purge_jobs(
    body: JobsPurgeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """按范围清理终态后台任务；dry_run=true 时只预览（job_ids 最多 50 条）。"""

    try:
        return app.jobs.purge(
            scope=body.scope,
            older_than_days=body.older_than_days,
            dry_run=body.dry_run,
            allowed_kinds=BUSINESS_JOB_KINDS if _.get("scoped") else None,
        )
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/jobs/bulk-actions")
def bulk_job_actions(
    body: JobsBulkActionBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """批量取消/重试后台任务：单条失败不影响其余（与上传批量动作同形状）。"""

    results = []
    for job_id in dict.fromkeys(body.job_ids):
        try:
            _assert_job_visible(app, job_id, _)
            if body.action == "cancel":
                app.jobs.request_cancel(job_id)
            else:
                app.jobs.retry(job_id)
            results.append({"id": job_id, "ok": True})
        except (KeyError, ValueError) as exc:
            results.append({"id": job_id, "ok": False, "error": str(exc) or "后台任务不存在"})
    return {"results": results}


@router.delete("/v1/jobs/{job_id}", status_code=204)
def delete_job(
    job_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """删除一条终态任务；未结束的任务必须先取消（409）。"""

    try:
        _assert_job_visible(app, job_id, _)
        app.jobs.delete(job_id)
    except KeyError as exc:
        raise HTTPException(404, "后台任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc


@router.post("/v1/jobs/retry-failed", status_code=202)
async def retry_failed_jobs(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    lane: Literal["ai", "transfer", "download", "scan"] | None = None,
    lanes: str | None = None,
):
    selected = _parse_job_lanes(lanes)
    return await _background_api(
        app.jobs.retry_failed, lane=lane, lanes=selected,
        allowed_kinds=BUSINESS_JOB_KINDS if _.get("scoped") else None,
    )


@router.post("/v1/jobs/{job_id}/retry", status_code=202)
def retry_job(
    job_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        _assert_job_visible(app, job_id, _)
        retried_job_id = app.jobs.retry(job_id)
    except KeyError as exc:
        raise HTTPException(404, "后台任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    return {"job_id": retried_job_id, "retried_from": job_id}


@router.post("/v1/jobs/{job_id}/cancel", status_code=202)
def cancel_job(
    job_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        _assert_job_visible(app, job_id, _)
        app.jobs.request_cancel(job_id)
    except KeyError as exc:
        raise HTTPException(404, "后台任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    return {"job_id": job_id, "cancel_requested": True}


def _validate_query_image(path: Path, content_type: str) -> None:
    from PIL import Image

    try:
        formats = {
            "JPEG": "image/jpeg",
            "PNG": "image/png",
            "WEBP": "image/webp",
            "GIF": "image/gif",
            "BMP": "image/bmp",
        }
        with Image.open(path) as image:
            if formats.get(image.format) != content_type:
                raise HTTPException(415, "图片实际格式与声明不符，或不支持此格式")
            if Image.MAX_IMAGE_PIXELS and image.width * image.height > Image.MAX_IMAGE_PIXELS:
                raise HTTPException(413, "图片像素过多")
            image.verify()
        # Verify decoding of the first frame, including truncated compressed data.
        # Search uses one still image even when the input is animated.
        with Image.open(path) as image:
            image.seek(0)
            image.load()
    except Image.DecompressionBombError as exc:
        raise HTTPException(413, "图片像素过多") from exc


@router.post("/v1/query-images", status_code=201)
async def upload_query_image(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    file: Annotated[UploadFile, File()],
):
    if file.content_type not in {"image/jpeg", "image/png", "image/webp", "image/gif", "image/bmp"}:
        raise HTTPException(415, "只支持 JPEG、PNG、WebP、GIF 或 BMP 图片")
    image_id = str(uuid.uuid4())
    extension = {
        "image/jpeg": ".jpg",
        "image/png": ".png",
        "image/webp": ".webp",
        "image/gif": ".gif",
        "image/bmp": ".bmp",
    }[file.content_type]
    path = app.settings.uploads_dir / f"{image_id}{extension}"
    total = 0
    try:
        with path.open("wb") as output:
            while chunk := await file.read(1024 * 1024):
                total += len(chunk)
                if total > app.settings.max_upload_mb * 1024 * 1024:
                    raise HTTPException(413, "图片过大")
                output.write(chunk)
        await _background_api(_validate_query_image, path, file.content_type)
    except BaseException as exc:
        path.unlink(missing_ok=True)
        if isinstance(exc, (HTTPException, asyncio.CancelledError)):
            raise
        if isinstance(exc, Exception):
            raise HTTPException(400, "图片文件无效") from exc
        raise
    expires = datetime.now(UTC) + timedelta(hours=1)
    try:
        with app.db.transaction() as conn:
            conn.execute(
                "INSERT INTO query_images(id,path,content_type,expires_at,created_at,owner) VALUES(?,?,?,?,?,?)",
                (image_id, str(path), file.content_type, expires.isoformat(), utcnow(), search_owner(_)),
            )
    except BaseException:
        path.unlink(missing_ok=True)
        raise
    return {"id": image_id, "expires_at": expires.isoformat()}


@router.get("/v1/events")
async def events(
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    async def stream():
        async for event in app.events.subscribe():
            if await request.is_disconnected():
                break
            if event is None:
                yield ": keep-alive\n\n"
            else:
                yield f"data: {json.dumps(event, ensure_ascii=False, separators=(',', ':'))}\n\n"

    return StreamingResponse(
        stream(),
        media_type="text/event-stream",
        headers={"Cache-Control": "no-cache, no-transform", "X-Accel-Buffering": "no"},
    )


@router.post(
    "/v1/search-tasks",
    status_code=202,
    response_model=SearchTaskAccepted,
    responses={
        409: {"description": "模型不可用或幂等键冲突"},
        429: {"description": "已有五个待执行任务，请按 Retry-After 重试"},
    },
)
def submit_search_task(
    body: SearchBody,
    response: Response,
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    """Queue a durable search and return the address to poll for status."""
    start = time.perf_counter()
    result = app.search_tasks.submit(auth, body.model_dump(), idempotency_key)
    logging.getLogger(__name__).info("search_task_submit_ms=%.2f", (time.perf_counter() - start) * 1000)
    response.headers["Location"] = result["status_url"]
    return result


@router.get("/v1/search-tasks", response_model=list[SearchTaskStatus])
def list_search_tasks(app: Annotated[Services, Depends(services)], auth: Annotated[dict, Depends(require_auth)]):
    return app.search_tasks.list(auth)


@router.get("/v1/search-tasks/{task_id}", response_model=SearchTaskStatus)
def search_task_status(
    task_id: str, app: Annotated[Services, Depends(services)], auth: Annotated[dict, Depends(require_auth)],
):
    return app.search_tasks.status(auth, task_id)


@router.get("/v1/search-tasks/{task_id}/results", response_model=SearchTaskResults)
def search_task_results(
    task_id: str,
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
    cursor: Annotated[int, Query(ge=0)] = 0,
    limit: Annotated[int, Query(ge=1, le=100)] = 24,
):
    return app.search_tasks.results(auth, task_id, cursor, limit)


@router.post("/v1/search-tasks/{task_id}/cancel", response_model=SearchTaskStatus)
def cancel_search_task(
    task_id: str, app: Annotated[Services, Depends(services)], auth: Annotated[dict, Depends(require_auth)],
):
    return app.search_tasks.cancel(auth, task_id)


@router.post("/v1/search")
async def search(
    body: SearchBody,
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    request_started = time.perf_counter()
    image_path = None
    if body.image_id:
        if not app.embeddings.status()["visual_ready"]:
            raise HTTPException(409, "以图搜图需要画面语义模型，请先在设置中安装模型包")
        with app.db.read() as conn:
            row = conn.execute(
                "SELECT path FROM query_images WHERE id=? AND owner=? AND expires_at>?",
                (body.image_id, search_owner(_), utcnow()),
            ).fetchone()
        if not row:
            raise HTTPException(400, "查询图片不存在或已过期")
        image_path = Path(row["path"])
    from .inference import InferenceBusy, InferenceCancelled
    from .search_timing import cancellation

    cancelled = threading.Event()
    token = cancellation.set(cancelled)

    async def watch_disconnect():
        while not cancelled.is_set():
            if await request.is_disconnected():
                cancelled.set()
                return
            await asyncio.sleep(0.2)

    watcher = asyncio.create_task(watch_disconnect())
    try:
        kwargs = {
            "owner": search_owner(_),
            "text": body.text,
            "image_path": image_path,
            "source_ids": body.source_ids,
            "min_duration_ms": body.min_duration_ms,
            "max_duration_ms": body.max_duration_ms,
            "min_width": body.min_width,
            "has_people": body.has_people,
            "tag_ids": body.tag_ids,
            "sort": body.sort,
            "limit": body.limit,
            "cursor": body.cursor,
            "recognition_types": body.recognition_types,
            "media_type": body.media_type,
        }
        # The deterministic hash encoder is a lightweight development/test backend.
        # Keeping its SQLite work on the request thread also supports sandboxes that
        # prohibit SQLite file locking from worker threads.
        if app.settings.embedding_backend == "hash":
            result = app.search.search(**kwargs)
        else:
            result = await asyncio.to_thread(
                app.search.search,
                **kwargs,
            )
        return result
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except ModelUnavailable as exc:
        raise HTTPException(409, "以图搜图需要画面语义模型，请先在设置中安装模型包") from exc
    except TimeoutError as exc:
        raise HTTPException(504, str(exc)) from exc
    except (InferenceBusy, InferenceCancelled) as exc:
        raise HTTPException(503, str(exc)) from exc
    finally:
        cancelled.set()
        watcher.cancel()
        cancellation.reset(token)
        logging.getLogger(__name__).info("search_request total_ms=%.2f", (time.perf_counter() - request_started) * 1000)


@router.get("/v1/videos/{video_id}/cover/candidates")
def cover_candidates(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    after_ms: int = -1,
    limit: int = Query(default=24, ge=1, le=48),
):
    try:
        return app.covers.candidates(video_id, after_ms, limit)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc


@router.get("/v1/videos/{video_id}/cover/pending")
def pending_cover(
    video_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        app.covers.video(video_id)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    with app.db.read() as conn:
        row = conn.execute(
            "SELECT j.id AS job_id,j.status,j.message,j.pause_reason FROM jobs j JOIN "
            "video_covers c ON c.pending_version=j.payload_json::jsonb->>'version' WHERE "
            "c.video_id=? AND j.kind='set_video_cover' AND j.status IN ('queued',"
            "'running') ORDER BY j.created_at DESC LIMIT 1",
            (video_id,),
        ).fetchone()
    return dict(row) if row else {}


@router.post("/v1/videos/{video_id}/cover", status_code=202)
async def set_video_cover(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    file: Annotated[UploadFile | None, File()] = None,
    timestamp_ms: Annotated[int | None, Form()] = None,
    frame_id: Annotated[str | None, Form()] = None,
):
    from .covers import MAX_COVER_BYTES

    try:
        data = await file.read(MAX_COVER_BYTES + 1) if file else None
        return await asyncio.to_thread(app.covers.submit, video_id, data, timestamp_ms, frame_id)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.post("/v1/videos/{video_id}/cover/preview")
async def preview_video_cover(
    video_id: str,
    timestamp_ms: Annotated[int, Form()],
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        data = await asyncio.to_thread(app.covers.preview, video_id, timestamp_ms)
        return Response(content=data, media_type="image/webp", headers={"Cache-Control": "no-store"})
    except KeyError as exc:
        raise HTTPException(404, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    except Exception as exc:
        raise HTTPException(502, "无法截取当前画面，请重试或上传图片") from exc


@router.delete("/v1/videos/{video_id}/cover", status_code=204)
def restore_video_cover(
    video_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        app.covers.restore(video_id)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc


@router.get("/v1/videos/{video_id}/cover")
def video_cover(
    video_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_media_auth)]
):
    path = app.covers.read(video_id)
    if path is None or not path.is_file():
        raise HTTPException(404, "自定义封面不存在")
    return Response(
        content=path.read_bytes(),
        media_type="image/webp",
        headers={"Cache-Control": "private, max-age=0, must-revalidate"},
    )


@router.get("/v1/frames/{frame_id}/thumbnail")
def thumbnail(
    frame_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_media_auth)],
):
    with app.db.read() as conn:
        row = conn.execute("SELECT id,video_id,timestamp_ms,thumbnail_path FROM frames WHERE id=?", (frame_id,)).fetchone()
    if row and not Path(row["thumbnail_path"]).is_file():
        app.thumbnail_repair.request(row)
        raise HTTPException(503, "Thumbnail pending", headers={"Retry-After": "2", "Cache-Control": "no-store"})
    if not row:
        raise HTTPException(404, "缩略图不存在")
    content = Path(row["thumbnail_path"]).read_bytes()
    return Response(content=content, media_type="image/webp")


@router.get("/v1/faces/{face_id}/thumbnail")
def face_thumbnail(
    face_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_media_auth)],
):
    with app.db.read() as conn:
        row = conn.execute(
            "SELECT f.bbox_json,fr.thumbnail_path,v.width,v.height FROM faces f "
            "JOIN frames fr ON fr.id=f.frame_id JOIN videos v ON v.id=f.video_id WHERE f.id=?",
            (face_id,),
        ).fetchone()
    if not row or not Path(row["thumbnail_path"]).is_file():
        raise HTTPException(404, "人脸缩略图不存在")
    from io import BytesIO

    from PIL import Image

    with Image.open(row["thumbnail_path"]) as image:
        width, height = image.size
        source_width = max(1, row["width"] or width)
        source_height = max(1, row["height"] or height)
        x1, y1, x2, y2 = json.loads(row["bbox_json"])
        scale_x, scale_y = width / source_width, height / source_height
        box = [x1 * scale_x, y1 * scale_y, x2 * scale_x, y2 * scale_y]
        padding = max(box[2] - box[0], box[3] - box[1]) * 0.2
        crop = image.convert("RGB").crop(
            (
                max(0, int(box[0] - padding)),
                max(0, int(box[1] - padding)),
                min(width, int(box[2] + padding)),
                min(height, int(box[3] + padding)),
            )
        )
        crop.thumbnail((240, 240))
        output = BytesIO()
        crop.save(output, "WEBP", quality=82)
    return Response(content=output.getvalue(), media_type="image/webp")


async def _remote_response(
    request: Request,
    app: Services,
    video_id: str,
    *,
    download_name: str | None = None,
) -> Response:
    def remote_record():
        with app.db.read() as conn:
            record = conn.execute(
                "SELECT v.source_id,v.source_key,v.size_bytes,v.available FROM videos v "
                "JOIN sources s ON s.id=v.source_id WHERE v.id=? AND s.kind='webdav'",
                (video_id,),
            ).fetchone()
        if not record or not record["available"]:
            return None
        access = app.sources.open_remote_access(record["source_id"], record["source_key"])
        return record, access

    try:
        resolved = await asyncio.to_thread(remote_record)
    except Exception as exc:
        raise HTTPException(502, f"无法打开远程媒体库：{exc}") from exc
    if not resolved:
        raise HTTPException(404, "远程视频不存在或当前离线")
    row, access = resolved
    url, username, password, verify_tls = access.as_tuple()
    await app.remote_semaphore.acquire()
    remote_http = app.remote_http if verify_tls else app.remote_http_insecure
    forwarded = {}
    for name in ("range", "if-range", "if-none-match", "if-modified-since"):
        if value := request.headers.get(name):
            forwarded[name] = value
    head_via_range_get = False
    try:
        upstream_method = "HEAD" if request.method == "HEAD" else "GET"
        upstream_request = remote_http.build_request(upstream_method, url, headers=forwarded)
        upstream = await remote_http.send(
            upstream_request,
            stream=True,
            auth=httpx.BasicAuth(username, password),
        )
        if request.method == "HEAD" and upstream.status_code >= 400:
            await upstream.aclose()
            fallback_headers = dict(forwarded)
            fallback_headers.setdefault("range", "bytes=0-0")
            upstream = await remote_http.send(
                remote_http.build_request("GET", url, headers=fallback_headers),
                stream=True,
                auth=httpx.BasicAuth(username, password),
            )
            head_via_range_get = True
    except Exception:
        access.close()
        app.remote_semaphore.release()
        raise
    token = request.headers.get("x-thumbnail-read")
    if token and not app.thumbnail_repair.allow_range(
        token, forwarded.get("range", ""), upstream.status_code, upstream.headers.get("content-range", "")
    ):
        await upstream.aclose()
        access.close()
        app.remote_semaphore.release()
        raise HTTPException(502, "Remote range unavailable")
    if upstream.status_code >= 400:
        await upstream.aclose()
        access.close()
        app.remote_semaphore.release()
        raise HTTPException(502, f"WebDAV 返回 HTTP {upstream.status_code}")
    headers = {
        name: value
        for name, value in upstream.headers.items()
        if name.lower() in {"content-length", "content-range", "accept-ranges", "content-type", "etag", "last-modified"}
    }
    upstream_type = headers.get("content-type", "").split(";", 1)[0].strip().lower()
    inferred_type = mimetypes.guess_type(str(row["source_key"]))[0]
    if inferred_type and upstream_type in {"", "application/octet-stream", "binary/octet-stream"}:
        # OpenList and several generic WebDAV servers expose every object as a
        # binary stream. Chromium then keeps <video> in a perpetual loading
        # state and never emits the media error used to start HLS fallback.
        # The indexed source key is trusted metadata and provides the correct
        # media MIME without changing upstream Range semantics.
        headers["content-type"] = inferred_type
    if download_name:
        headers["Content-Disposition"] = f"attachment; filename*=UTF-8''{quote(download_name)}"
    if request.method == "HEAD":
        status_code = upstream.status_code
        if head_via_range_get and "range" not in forwarded and status_code == 206:
            total = str(headers.get("content-range") or "").rsplit("/", 1)[-1]
            size = int(total) if total.isdigit() else int(row["size_bytes"] or 0)
            if size > 0:
                headers["content-length"] = str(size)
            else:
                headers.pop("content-length", None)
            headers.pop("content-range", None)
            status_code = 200
        await upstream.aclose()
        access.close()
        app.remote_semaphore.release()
        return Response(status_code=status_code, headers=headers)

    async def stream():
        try:
            async for chunk in upstream.aiter_bytes():
                if token and not app.thumbnail_repair.consume(token, len(chunk)):
                    break
                yield chunk
        finally:
            await upstream.aclose()
            access.close()
            app.remote_semaphore.release()

    return StreamingResponse(stream(), status_code=upstream.status_code, headers=headers)


@router.get("/internal/remote/{video_id}")
async def internal_remote(
    video_id: str,
    request: Request,
    app: Annotated[Services, Depends(services)],
    x_imagefind_internal: Annotated[str | None, Header()] = None,
):
    if not x_imagefind_internal or not secrets.compare_digest(x_imagefind_internal, app.settings.internal_token()):
        raise HTTPException(404)
    return await _remote_response(request, app, video_id)


@router.head("/v1/videos/{video_id}/stream", include_in_schema=False)
@router.get("/v1/videos/{video_id}/stream")
async def stream_video(
    video_id: str,
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_media_auth)],
    mode: Literal["auto", "proxy"] = "auto",
):
    def lookup():
        with app.db.read() as conn:
            return conn.execute(
                "SELECT v.location,v.source_id,v.source_key,v.available,s.kind,s.config_json FROM videos v "
                "JOIN sources s ON s.id=v.source_id WHERE v.id=?",
                (video_id,),
            ).fetchone()

    row = await asyncio.to_thread(lookup)
    if not row or not row["available"]:
        raise HTTPException(404, "视频不存在")
    if row["kind"] == "webdav":
        config = json.loads(row["config_json"])
        if mode == "auto" and config.get("driver") == "alist" and config.get("mode") == "direct":
            try:
                direct = await asyncio.to_thread(app.storage.direct_url, row["source_id"], row["source_key"])
                if direct:
                    return RedirectResponse(
                        direct,
                        status_code=302,
                        headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"},
                    )
            except Exception:
                pass
        return await _remote_response(request, app, video_id)
    path = Path(row["location"])
    if not path.is_file():
        raise HTTPException(404, "视频文件不存在")
    size = path.stat().st_size
    range_header = request.headers.get("range")
    if size == 0:
        if range_header:
            raise HTTPException(416, "空文件不支持 Range", headers={"Content-Range": "bytes */0"})
        return Response(
            headers={
                "Accept-Ranges": "bytes",
                "Content-Length": "0",
                "Content-Type": mimetypes.guess_type(path.name)[0] or "application/octet-stream",
            }
        )
    start, end, status_code = 0, max(0, size - 1), 200
    if range_header and range_header.startswith("bytes="):
        try:
            left, right = range_header[6:].split("-", 1)
            if left:
                start = int(left)
                end = min(int(right) if right else size - 1, size - 1)
            else:
                suffix = min(int(right), size)
                start = size - suffix
            if start < 0 or start > end:
                raise ValueError
            status_code = 206
        except ValueError as exc:
            raise HTTPException(
                416, "无效的 Range", headers={"Content-Range": f"bytes */{size}", "Accept-Ranges": "bytes"}
            ) from exc

    async def local_stream():
        with path.open("rb") as handle:
            handle.seek(start)
            remaining = end - start + 1
            while remaining:
                chunk = await asyncio.to_thread(handle.read, min(1024 * 1024, remaining))
                if not chunk:
                    break
                remaining -= len(chunk)
                yield chunk

    headers = {
        "Accept-Ranges": "bytes",
        "Content-Length": str(end - start + 1),
        "Content-Type": mimetypes.guess_type(path.name)[0] or "application/octet-stream",
    }
    if status_code == 206:
        headers["Content-Range"] = f"bytes {start}-{end}/{size}"
    if request.method == "HEAD":
        return Response(status_code=status_code, headers=headers)
    return StreamingResponse(local_stream(), status_code=status_code, headers=headers)


async def _direct_video_access(
    video_id: str,
    purpose: Literal["playback", "download"],
    response: Response,
    app: Services,
):
    try:
        result = await asyncio.to_thread(app.direct_access.resolve, video_id, purpose)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    except DirectAccessUnavailable as exc:
        raise HTTPException(
            409,
            {"code": "direct_access_unavailable", "message": str(exc)},
        ) from exc
    except (ValueError, RuntimeError, httpx.HTTPError) as exc:
        raise HTTPException(
            502,
            {"code": "direct_access_failed", "message": str(exc)},
        ) from exc
    response.headers["Cache-Control"] = "no-store"
    response.headers["Pragma"] = "no-cache"
    return result


@router.get("/v1/videos/{video_id}/direct-access")
async def get_direct_video_access(
    video_id: str,
    response: Response,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    purpose: Literal["playback", "download"],
):
    return await _direct_video_access(video_id, purpose, response, app)


@router.post("/v1/videos/{video_id}/direct-access")
async def post_direct_video_access(
    video_id: str,
    body: DirectAccessBody,
    response: Response,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return await _direct_video_access(video_id, body.purpose, response, app)


@router.head("/v1/media/{video_id}/download", response_class=Response)
@router.get("/v1/media/{video_id}/download", response_class=Response)
@router.head("/v1/videos/{video_id}/download", response_class=Response)
@router.get(
    "/v1/videos/{video_id}/download",
    response_class=Response,
    responses={
        200: {"description": "Video file", "content": {"application/octet-stream": {"schema": {"type": "string", "format": "binary"}}}},
        206: {"description": "Partial video file", "content": {"application/octet-stream": {"schema": {"type": "string", "format": "binary"}}}},
        401: {"description": "Authentication required"},
        403: {"description": "Download permission required"},
        404: {"description": "Video unavailable"},
        502: {"description": "Remote file unavailable"},
    },
)
async def download_video(
    video_id: str,
    request: Request,
    app: Annotated[Services, Depends(services)],
    principal: Annotated[dict, Depends(require_media_auth)],
    mode: Literal["auto", "proxy"] = "auto",
):
    def lookup():
        with app.db.read() as conn:
            return conn.execute(
                "SELECT v.location,v.source_id,v.source_key,v.display_name,v.available,s.kind,s.config_json "
                "FROM videos v JOIN sources s ON s.id=v.source_id WHERE v.id=?",
                (video_id,),
            ).fetchone()

    row = await asyncio.to_thread(lookup)
    if not row or not row["available"]:
        raise HTTPException(404, "视频不存在")
    download_only = principal.get("download_only", False)
    if row["kind"] == "webdav":
        config = json.loads(row["config_json"])
        if not download_only and mode == "auto" and config.get("driver") == "alist" and config.get("mode") == "direct":
            try:
                direct = await asyncio.to_thread(app.storage.direct_url, row["source_id"], row["source_key"])
                if direct:
                    return RedirectResponse(
                        direct,
                        status_code=302,
                        headers={"Cache-Control": "no-store", "Referrer-Policy": "no-referrer"},
                    )
            except Exception:
                pass
        if not download_only:
            return await _remote_response(request, app, video_id, download_name=row["display_name"])
        try:
            response = await _remote_response(request, app, video_id, download_name=row["display_name"])
        except HTTPException as exc:
            if exc.status_code == 404:
                raise
            raise HTTPException(502, "无法读取远程视频原件") from exc
        except httpx.HTTPError as exc:
            raise HTTPException(502, "无法读取远程视频原件") from exc
        response.headers["Cache-Control"] = "private, no-store"
        return response
    path = Path(row["location"])
    if not path.is_file():
        raise HTTPException(404, "视频文件不存在")
    if download_only:
        return FileResponse(path, filename=row["display_name"], headers={"Cache-Control": "private, no-store"})

    async def body():
        with path.open("rb") as handle:
            while chunk := await asyncio.to_thread(handle.read, 1024 * 1024):
                yield chunk

    return StreamingResponse(
        body(),
        headers={
            "Content-Length": str(path.stat().st_size),
            "Content-Type": mimetypes.guess_type(path.name)[0] or "application/octet-stream",
            "Content-Disposition": f"attachment; filename*=UTF-8''{quote(row['display_name'])}",
        },
    )


@router.get("/v1/videos/{video_id}/qualities")
def playback_qualities(
    video_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        return app.playback_quality.options(video_id)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc


@router.post("/v1/videos/{video_id}/playback-sessions")
def create_playback_session(
    video_id: str,
    body: PlaybackQualityBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.playback_quality.create(video_id, body.quality, body.start_ms)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc


@router.get("/v1/playback-sessions/{session_id}")
def playback_session_status(
    session_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        return app.playback_quality.status(session_id)
    except KeyError as exc:
        raise HTTPException(404, "播放会话已过期，请重试") from exc


@router.delete("/v1/playback-sessions/{session_id}")
def release_playback_session(
    session_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    app.playback_quality.release(session_id)
    return {"ok": True}


@router.post("/v1/videos/{video_id}/preview")
def prepare_preview(
    video_id: str,
    body: PreviewBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        result = app.playback_quality.create(video_id, "compatible", body.start_ms, legacy=body.wait_ready)
        if not body.wait_ready:
            return result
        # Older clients expect a playable URL from this endpoint immediately.
        deadline = time.monotonic() + 90
        try:
            while result["status"] != "ready":
                if result["status"] == "failed" or time.monotonic() >= deadline:
                    raise RuntimeError("播放加载失败，请重试")
                time.sleep(0.1)
                result = app.playback_quality.status(result["session_id"])
            return result
        except Exception:
            app.playback_quality.release(result["session_id"])
            raise
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    except (RuntimeError, ValueError) as exc:
        raise HTTPException(422, str(exc)) from exc


@router.get("/v1/previews/{cache_key}/{filename}")
def preview_file(
    cache_key: str,
    filename: str,
    app: Annotated[Services, Depends(services)],
    principal: Annotated[dict, Depends(require_media_auth)],
    media_token: str | None = None,
):
    if (
        not cache_key.isalnum()
        or filename not in {"index.m3u8"}
        and not (filename.startswith("segment-") and filename.endswith(".ts") and filename[8:-3].isdigit())
    ):
        raise HTTPException(404)
    app.playback_quality.touch_legacy(cache_key)
    path = (app.settings.preview_dir / cache_key / filename).resolve()
    root = app.settings.preview_dir.resolve()
    if root not in path.parents or not path.is_file():
        raise HTTPException(404)
    content = path.read_bytes()
    if filename.endswith(".m3u8") and principal.get("kind") == "gateway-media" and media_token:
        # Query parameters on a playlist URL are not inherited by its relative
        # segment requests. Keep every HLS segment within the same scoped token.
        suffix = f"media_token={quote(media_token, safe='')}"
        text = content.decode("utf-8").replace("\r\n", "\n")
        content = "\n".join(
            line if not line or line.startswith("#") else f"{line}{'&' if '?' in line else '?'}{suffix}"
            for line in text.split("\n")
        ).encode("utf-8")
    media_type = "application/vnd.apple.mpegurl" if filename.endswith(".m3u8") else "video/mp2t"
    return Response(content=content, media_type=media_type)


@router.get("/v1/uploads")
async def list_uploads(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 100,
    page: int | None = None,
    page_size: int = 10,
    status: str = "all",
    source_id: str | None = None,
    query: str = "",
):
    if page is not None:
        return await _background_api_with_fallback(
            app.uploads.paginate,
            app.uploads.cached_paginate,
            page,
            page_size,
            status,
            source_id,
            query,
        )
    return await _background_api_with_fallback(app.uploads.list, app.uploads.cached_list, limit)


@router.get("/v1/uploads/capabilities")
def upload_capabilities(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    runtime = app.upload_runtime
    feedback = runtime.feedback()
    return dict(
        protocol_version=2,
        stream_upload=True,
        deferred_sha256=True,
        persistent_chunk_ack=True,
        idempotent_chunks=True,
        chunk_size=runtime.chunk_size,
        max_file_size=200 * 1024**3,
        max_parallel_chunks=runtime.per_task,
        accepting_uploads=feedback["load_level"] != "overloaded",
        **feedback,
    )


@router.get("/v1/uploads/{upload_id}")
def get_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.uploads.get_public(upload_id)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc


@router.post("/v1/uploads", status_code=201)
def create_upload(
    body: UploadCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if body.collection_id or body.collection_parent_id:
        require_scopes(_, "collections:write")
    if body.tag_ids:
        require_scopes(_, "tags:write")
    try:
        if body.upload_mode == "stream":
            if not body.client_task_id or not body.client_task_id.strip():
                raise ValueError("流式上传需要 client_task_id")
            if app.upload_runtime.feedback()["load_level"] == "overloaded":
                app.upload_runtime.busy()
        return app.uploads.create(
            body.source_id,
            body.relative_path,
            body.filename,
            body.size_bytes,
            body.conflict,
            body.title,
            body.collection_id,
            body.collection_parent_id,
            body.tag_ids,
            origin="stream" if body.upload_mode == "stream" else "browser",
            content_sha256=body.sha256,
            client_task_id=body.client_task_id,
            preserve_structure=body.preserve_structure,
        )
    except KeyError as exc:
        raise HTTPException(404, "数据源不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.patch("/v1/uploads/{upload_id}")
def update_upload(
    upload_id: str,
    body: UploadUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if {"collection_id", "collection_parent_id"} & body.model_fields_set:
        require_scopes(_, "collections:write")
    if "tag_ids" in body.model_fields_set:
        require_scopes(_, "tags:write")
    try:
        return app.uploads.update_metadata(upload_id, body.model_dump(exclude_unset=True))
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.put("/v1/uploads/{upload_id}/chunks/{index}")
async def upload_chunk(
    upload_id: str,
    index: int,
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    x_chunk_sha256: Annotated[str | None, Header()] = None,
):
    try:
        runtime = app.upload_runtime
        with runtime.reserve(upload_id) as allocate:
            expected = await runtime.run(app.uploads.expected_chunk_size, upload_id, index)
            length = request.headers.get("content-length")
            if length is not None and int(length) != expected:
                raise ValueError(f"分块大小错误，应为 {expected} 字节")
            allocate(expected)
            data = bytearray(expected)
            offset = 0
            async for part in request.stream():
                end = offset + len(part)
                if end > expected:
                    raise HTTPException(413, "分块超出预期大小")
                data[offset:end] = part
                offset = end
            if offset != expected:
                raise ValueError(f"分块大小错误，应为 {expected} 字节")
            result = await runtime.run(app.uploads.receive_chunk, upload_id, index, data, x_chunk_sha256)
        return {**result, "flow_control": runtime.feedback()}
    except ChunkConflict as exc:
        raise HTTPException(409, str(exc)) from exc
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/uploads/{upload_id}/complete")
def complete_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    body: UploadCompleteBody | None = None,
):
    try:
        return app.uploads.complete(upload_id, body.sha256 if body else None)
    except ChunkConflict as exc:
        raise HTTPException(409, str(exc)) from exc
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.delete("/v1/uploads/{upload_id}")
def cancel_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    purge_staging: bool = False,
):
    """取消上传。

    旧客户端不传 ``purge_staging``，得到原来的 204 语义（恢复副本保留）；
    新版界面传 ``purge_staging=true``，返回可查询的清理状态。
    """

    try:
        result = app.uploads.cancel(upload_id, purge_staging=purge_staging)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    if purge_staging:
        return result
    return Response(status_code=204)


@router.post("/v1/uploads/{upload_id}/cleanup")
def cleanup_upload_staging(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """重试「取消并清理暂存」；失败时界面用它带着原因为用户提供重试入口。"""

    try:
        return app.uploads.cleanup_staging(upload_id)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc


@router.delete("/v1/uploads/{upload_id}/recovery", status_code=204)
def discard_upload_recovery(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.uploads.discard(upload_id)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc


@router.post("/v1/uploads/bulk-actions")
def bulk_upload_actions(
    body: UploadBulkActionBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    results = []
    for upload_id in dict.fromkeys(body.upload_ids):
        try:
            if body.action == "cancel":
                app.uploads.cancel(upload_id, purge_staging=body.purge_staging)
            elif body.action == "discard":
                app.uploads.discard(upload_id)
            else:
                app.uploads.retry(upload_id)
            results.append({"id": upload_id, "ok": True})
        except (KeyError, ValueError) as exc:
            results.append({"id": upload_id, "ok": False, "error": str(exc) or "上传任务不存在"})
    return {"results": results}


@router.get("/v1/uploads/server-directory/browse")
def browse_server_directories(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)], path: str = "",
):
    try:
        return app.server_uploads.browse(path)
    except (OSError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/uploads/server-directory/preview")
def preview_server_upload(
    body: ServerDirectoryBody, app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.server_uploads.preview(body.path)
    except (OSError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/uploads/server-directory", status_code=202)
def start_server_upload(
    body: ServerUploadBody, app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    try:
        return app.server_uploads.start(body.source_id, body.path, auth=_, key=idempotency_key)
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except (KeyError, OSError, ValueError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/uploads/server-directory/batches")
def server_upload_batches(
    app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)],
):
    return app.server_uploads.batches()


@router.get("/v1/uploads/server-directory/{batch_id}")
def server_upload_status(
    batch_id: str, app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.server_uploads.status(batch_id)
    except KeyError as exc:
        raise HTTPException(404, "上传批次不存在") from exc


@router.post("/v1/uploads/recovery/cleanup")
def clear_upload_recovery(
    body: RecoveryCleanupBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.uploads.clear_recovery(dry_run=body.dry_run)


@router.post("/v1/uploads/purge")
def purge_uploads(
    body: UploadPurgeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """按范围清理上传记录；include_recovery 时同时删除保留的恢复副本文件。"""

    try:
        return app.uploads.purge(
            scope=body.scope,
            older_than_days=body.older_than_days,
            include_recovery=body.include_recovery,
            dry_run=body.dry_run,
        )
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/downloads/proxy")
def download_proxy(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    return app.downloads.proxy.read()


@router.patch("/v1/downloads/proxy")
def save_download_proxy(
    body: DownloadProxyBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        return app.downloads.proxy.save(body.model_dump(exclude_unset=True))
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.patch("/v1/downloads/{download_id}/proxy")
def save_task_download_proxy(
    download_id: str,
    body: DownloadProxyBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.downloads.set_proxy(download_id, body.model_dump(exclude_unset=True))
    except KeyError as exc:
        raise HTTPException(404, "任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/downloads/runtime")
def download_runtime(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.downloads.runtime()


@router.get("/v1/downloads")
def list_downloads(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.downloads.list()


@router.post("/v1/downloads", status_code=202)
def create_download(
    body: DownloadCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        if not app.downloads.runtime()["available"]:
            raise Aria2Unavailable("未找到系统 aria2c，请先在飞牛中安装 aria2")
        return app.downloads.create(
            body.url, body.source_id, body.relative_path, body.proxy.model_dump() if body.proxy else None
        )
    except KeyError as exc:
        raise HTTPException(404, "目标数据源不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except Aria2Unavailable as exc:
        raise HTTPException(503, str(exc)) from exc
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/downloads/torrent", status_code=202)
async def create_torrent_download(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    file: Annotated[UploadFile, File()],
    source_id: Annotated[str, Form()],
    relative_path: Annotated[str, Form()] = "",
    proxy: Annotated[str, Form()] = "{}",
):
    try:
        proxy_body = DownloadProxyBody.model_validate_json(proxy)
        if not app.downloads.runtime()["available"]:
            raise Aria2Unavailable("未找到系统 aria2c，请先在飞牛中安装 aria2")
        content = await file.read(100 * 1024**2 + 1)
        return await asyncio.to_thread(
            app.downloads.create_torrent,
            content,
            file.filename or "download.torrent",
            source_id,
            relative_path,
            proxy_body.model_dump(),
        )
    except KeyError as exc:
        raise HTTPException(404, "目标数据源不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except Aria2Unavailable as exc:
        raise HTTPException(503, str(exc)) from exc
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc


def _download_action_error(exc: Exception) -> HTTPException:
    if isinstance(exc, KeyError):
        return HTTPException(404, "下载任务不存在")
    if isinstance(exc, Aria2Unavailable):
        return HTTPException(503, str(exc))
    return HTTPException(409, str(exc))


@router.post("/v1/downloads/{download_id}/pause")
def pause_download(
    download_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.downloads.pause(download_id)
    except (KeyError, ValueError, Aria2Unavailable) as exc:
        raise _download_action_error(exc) from exc


@router.post("/v1/downloads/{download_id}/resume")
def resume_download(
    download_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.downloads.resume(download_id)
    except (KeyError, ValueError, Aria2Unavailable) as exc:
        raise _download_action_error(exc) from exc


@router.post("/v1/downloads/{download_id}/retry", status_code=202)
def retry_download(
    download_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.downloads.retry(download_id)
    except (KeyError, ValueError, Aria2Unavailable) as exc:
        raise _download_action_error(exc) from exc


@router.post("/v1/downloads/{download_id}/clear-history")
def clear_download_history(
    download_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.downloads.clear_history(download_id)
        return {}
    except (KeyError, ValueError) as exc:
        raise _download_action_error(exc) from exc


@router.delete("/v1/downloads/{download_id}", status_code=204)
def delete_download(
    download_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.downloads.delete(download_id)
    except KeyError as exc:
        raise HTTPException(404, "下载任务不存在") from exc


@router.post("/v1/uploads/{upload_id}/retry", status_code=202)
def retry_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return {"job_id": app.uploads.retry(upload_id)}
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/files")
def list_files(
    source_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    path: str = "",
):
    try:
        return app.storage.list_dir(source_id, path)
    except KeyError as exc:
        raise HTTPException(404, "数据源或目录不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except (ValueError, OSError, RuntimeError, NotADirectoryError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/files/directories", status_code=201)
def create_directory(
    body: FileMkdirBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.storage.mkdir(body.source_id, body.path)
        return {"ok": True}
    except KeyError as exc:
        raise HTTPException(404, "数据源不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except (ValueError, OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/files/move")
def move_file(
    body: FileMoveBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.storage.move(
            body.source_id,
            body.source_key,
            body.destination_key,
            overwrite=body.overwrite,
        )
        job_id = app.jobs.enqueue(
            "scan_source", {"source_id": body.source_id}, dedupe_key=f"scan:{body.source_id}", delay_seconds=1
        )
        return {"ok": True, "scan_job_id": job_id}
    except KeyError as exc:
        raise HTTPException(404, "数据源或文件不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except FileExistsError as exc:
        raise HTTPException(409, "目标文件已存在") from exc
    except (ValueError, OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/files/trash")
def trash_files(
    body: FileTrashBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        ids = [app.storage.trash(body.source_id, key) for key in body.keys]
        return {"ids": ids}
    except KeyError as exc:
        raise HTTPException(404, "数据源或文件不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except (ValueError, OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/trash")
def list_trash(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    source_id: str | None = None,
):
    return app.storage.list_trash(source_id)


@router.post("/v1/trash/{trash_id}/restore")
def restore_trash(
    trash_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.read() as conn:
            item = conn.execute(
                "SELECT source_id,original_key,size_bytes,storage_backend,physical_original_path,"
                "physical_size_bytes FROM trash WHERE id=?",
                (trash_id,),
            ).fetchone()
            upload = (
                conn.execute(
                    "SELECT id FROM uploads WHERE source_id=? AND target_key=? AND status='completed' "
                    "AND storage_backend='openlist_native' AND external_target_path=? "
                    "ORDER BY updated_at DESC LIMIT 1",
                    (item["source_id"], item["original_key"], item["physical_original_path"]),
                ).fetchone()
                if item and item["storage_backend"] == "openlist_native" and item["physical_original_path"]
                else None
            )
        key = app.storage.restore(trash_id)
        payload = {"source_id": item["source_id"], "key": key} if item else None
        if payload is not None and upload:
            payload["upload_id"] = upload["id"]
        if payload is not None and item["storage_backend"] == "openlist_native":
            # Restoring removes the original videos row. Carry the durable
            # physical mapping into refresh_path so the recreated catalog row
            # does not silently fall back to WebDAV and fail on a second move.
            payload["restored_native"] = {
                "physical_path": item["physical_original_path"],
                "physical_size_bytes": int(item["physical_size_bytes"] or 0),
                "logical_size_bytes": int(item["size_bytes"] or 0),
            }
        job_id = (
            app.jobs.enqueue(
                "refresh_path",
                payload,
                dedupe_key=f"refresh:{item['source_id']}:{key}",
            )
            if payload is not None
            else None
        )
        return {"key": key, "job_id": job_id}
    except KeyError as exc:
        raise HTTPException(404, "回收站项目不存在") from exc
    except (PermissionError, ValueError, OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.delete("/v1/trash/{trash_id}", status_code=204)
def purge_trash(
    trash_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.storage.purge(trash_id)
    except KeyError as exc:
        raise HTTPException(404, "回收站项目不存在") from exc
    except (PermissionError, ValueError, OSError, RuntimeError) as exc:
        raise HTTPException(400, str(exc)) from exc


def _marker_payload(row: sqlite3.Row) -> dict:
    return {
        "id": row["id"],
        "video_id": row["video_id"],
        "position_ms": int(row["position_ms"]),
        "title": row["title"],
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


def _validate_marker_position(conn: sqlite3.Connection, video_id: str, position_ms: int) -> None:
    video = conn.execute("SELECT duration_ms,media_type FROM videos WHERE id=? FOR UPDATE", (video_id,)).fetchone()
    if not video:
        raise HTTPException(404, "视频不存在")
    duration = int(video["duration_ms"] or 0)
    if duration <= 0:
        raise HTTPException(409, "视频时长尚未解析，暂时不能添加时间点")
    if position_ms > duration:
        raise HTTPException(400, "时间点不能超过视频时长")


@router.get("/v1/videos/{video_id}/markers")
def list_video_markers(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM videos WHERE id=?", (video_id,)).fetchone():
            raise HTTPException(404, "视频不存在")
        rows = conn.execute(
            "SELECT * FROM video_markers WHERE video_id=? ORDER BY position_ms,id", (video_id,)
        ).fetchall()
    return [_marker_payload(row) for row in rows]


@router.post("/v1/videos/{video_id}/markers", status_code=201)
def create_video_marker(
    video_id: str,
    body: MarkerCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    marker_id = str(uuid.uuid4())
    title = (body.title or "").strip() or None
    now = utcnow()
    try:
        with app.db.transaction() as conn:
            identity, previous = receipt(conn, _, idempotency_key, f"video:{video_id}:marker", body.model_dump())
            if previous is not None:
                return previous
            _validate_marker_position(conn, video_id, body.position_ms)
            conn.execute(
                "INSERT INTO video_markers(id,video_id,position_ms,title,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                (marker_id, video_id, body.position_ms, title, now, now),
            )
            row = conn.execute("SELECT * FROM video_markers WHERE id=?", (marker_id,)).fetchone()
            result = _marker_payload(row)
            save_receipt(conn, identity, result)
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "该时间点已经存在") from exc
    return result


@router.patch("/v1/videos/{video_id}/markers/{marker_id}")
def update_video_marker(
    video_id: str,
    marker_id: str,
    body: MarkerUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            current = conn.execute(
                "SELECT * FROM video_markers WHERE id=? AND video_id=?", (marker_id, video_id)
            ).fetchone()
            if not current:
                raise HTTPException(404, "时间点不存在")
            position = body.position_ms if "position_ms" in body.model_fields_set else int(current["position_ms"])
            title = ((body.title or "").strip() or None) if "title" in body.model_fields_set else current["title"]
            _validate_marker_position(conn, video_id, position)
            conn.execute(
                "UPDATE video_markers SET position_ms=?,title=?,updated_at=? WHERE id=?",
                (position, title, utcnow(), marker_id),
            )
            row = conn.execute("SELECT * FROM video_markers WHERE id=?", (marker_id,)).fetchone()
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "该时间点已经存在") from exc
    assert row is not None
    return _marker_payload(row)


@router.delete("/v1/videos/{video_id}/markers/{marker_id}", status_code=204)
def delete_video_marker(
    video_id: str,
    marker_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.transaction() as conn:
        if not conn.execute("DELETE FROM video_markers WHERE id=? AND video_id=?", (marker_id, video_id)).rowcount:
            raise HTTPException(404, "时间点不存在")


class MediaDeletionTarget(BaseModel):
    kind: Literal['video', 'collection', 'group']
    id: str = Field(min_length=1, max_length=128)
    collection_id: str | None = Field(default=None, max_length=128)


class MediaDeletionBody(BaseModel):
    targets: list[MediaDeletionTarget] = Field(min_length=1, max_length=500)
    delete_videos: bool = False
    delete_source: bool = False
    revision: str | None = Field(default=None, max_length=64)
    request_id: str | None = Field(default=None, min_length=8, max_length=128, pattern=r'^[A-Za-z0-9_-]+$')


def _media_deletion_options(body: MediaDeletionBody):
    if any(item.kind == 'group' and not item.collection_id for item in body.targets):
        raise HTTPException(422, '分组必须指定所属合集')
    options = body.model_dump()
    options['targets'] = list({
        (item['kind'], item['id'], item['collection_id']): item for item in options['targets']
    }.values())
    return options


@router.post('/v1/media-deletions/preview')
def preview_media_deletions(body: MediaDeletionBody, app: Annotated[Services, Depends(services)],
                            _: Annotated[dict, Depends(require_auth)]):
    try:
        return app.media_deletions.preview(_media_deletion_options(body))
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc


@router.post('/v1/media-deletions', status_code=202)
def start_media_deletions(body: MediaDeletionBody, app: Annotated[Services, Depends(services)],
                          auth: Annotated[dict, Depends(require_auth)],
                          idempotency_key: Annotated[str | None, Header()] = None):
    try:
        return app.media_deletions.start(_media_deletion_options(body), auth, idempotency_key or body.request_id)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc


@router.get('/v1/media-deletions/{job_id}')
def media_deletion_status(job_id: str, app: Annotated[Services, Depends(services)],
                          _: Annotated[dict, Depends(require_auth)]):
    try:
        return app.media_deletions.status(job_id)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc


@router.delete("/v1/videos/{video_id}")
def delete_video(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    delete_source: bool = True,
    expected_fingerprint: Annotated[str | None, Query(max_length=1024)] = None,
):
    try:
        if expected_fingerprint is not None:
            return app.deletions.delete(
                video_id, delete_source=delete_source, expected_fingerprint=expected_fingerprint
            )
        return app.deletions.delete(video_id, delete_source=delete_source)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在或已经删除") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except RuntimeError as exc:
        raise HTTPException(409, str(exc)) from exc
    except OSError as exc:
        raise HTTPException(502, str(exc)) from exc


@router.patch("/v1/videos/{video_id}/metadata")
def update_video_metadata(
    video_id: str,
    body: VideoMetadataBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    supplied = body.model_fields_set
    if "series" in supplied:
        require_scopes(_, "collections:write")
    if "actors" in supplied:
        require_scopes(_, "people:write")
    if {"tag_ids", "tags"} & supplied:
        require_scopes(_, "tags:write")
    values = body.model_dump()
    actor_names = list(dict.fromkeys(name.strip() for name in values.pop("actors") if name.strip()))
    tag_names = list(dict.fromkeys(name.strip() for name in values.pop("tags") if name.strip()))
    tag_ids = values.pop("tag_ids")
    if tag_ids is not None and tag_names:
        raise HTTPException(400, "tag_ids 与旧版 tags 名称不能同时提交")
    for key, value in list(values.items()):
        values[key] = value.strip() or None if isinstance(value, str) else value
    with app.db.transaction() as conn:
        if not conn.execute("SELECT 1 FROM videos WHERE id=? FOR UPDATE", (video_id,)).fetchone():
            raise HTTPException(404, "视频不存在")
        previous = conn.execute("SELECT * FROM video_metadata WHERE video_id=?", (video_id,)).fetchone()
        for field in values:
            if field not in supplied:
                values[field] = previous[field] if previous else None
        conn.execute(
            "INSERT INTO video_metadata(video_id,title,catalog_code,studio,series,release_date,description,updated_at) "
            "VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(video_id) DO UPDATE SET title=excluded.title,"
            "catalog_code=excluded.catalog_code,studio=excluded.studio,series=excluded.series,"
            "release_date=excluded.release_date,description=excluded.description,updated_at=excluded.updated_at",
            (
                video_id,
                values["title"],
                values["catalog_code"],
                values["studio"],
                values["series"],
                values["release_date"],
                values["description"],
                utcnow(),
            ),
        )
        if "series" in supplied:
            collection_id = get_or_create_collection(conn, values["series"]) if values["series"] else None
            assign_videos(conn, collection_id, [video_id], preserve_tags=True)
        if "actors" in supplied:
            conn.execute("DELETE FROM video_actors WHERE video_id=?", (video_id,))
            for name in actor_names:
                row = conn.execute("SELECT id FROM actors WHERE lower(name)=lower(?)", (name,)).fetchone()
                actor_id = row["id"] if row else str(uuid.uuid4())
                if not row:
                    now = utcnow()
                    conn.execute(
                        "INSERT INTO actors(id,name,created_at,updated_at) VALUES(?,?,?,?)",
                        (actor_id, name, now, now),
                    )
                conn.execute("INSERT INTO video_actors(video_id,actor_id) VALUES(?,?)", (video_id, actor_id))
        if "tag_ids" in supplied or "tags" in supplied:
            conn.execute("DELETE FROM video_tags WHERE video_id=?", (video_id,))
            if "tag_ids" in supplied and "tags" not in supplied:
                tag_ids = tag_ids or []
            if tag_ids is not None:
                selected = list(dict.fromkeys(tag_ids))
                if selected:
                    placeholders = ",".join("?" for _ in selected)
                    rows = conn.execute(
                        f"SELECT t.id,t.group_id,g.selection_mode FROM tags t JOIN tag_groups g ON g.id=t.group_id "
                        f"WHERE t.id IN ({placeholders})",
                        selected,
                    ).fetchall()
                    if len(rows) != len(selected):
                        raise HTTPException(400, "包含不存在的标签")
                    singles: set[str] = set()
                    for row in rows:
                        if row["selection_mode"] == "single" and row["group_id"] in singles:
                            raise HTTPException(400, "单选分类组只能选择一个标签")
                        singles.add(row["group_id"])
                    for tag_id in selected:
                        conn.execute("INSERT INTO video_tags(video_id,tag_id) VALUES(?,?)", (video_id, tag_id))
            else:
                for name in tag_names:
                    row = conn.execute(
                        "SELECT id FROM tags WHERE group_id=? AND lower(name)=lower(?)",
                        (DEFAULT_TAG_GROUP_ID, name),
                    ).fetchone()
                    tag_id = row["id"] if row else str(uuid.uuid4())
                    if not row:
                        now = utcnow()
                        conn.execute(
                            "INSERT INTO tags(id,group_id,name,created_at,updated_at) VALUES(?,?,?,?,?)",
                            (tag_id, DEFAULT_TAG_GROUP_ID, name, now, now),
                        )
                    conn.execute("INSERT INTO video_tags(video_id,tag_id) VALUES(?,?)", (video_id, tag_id))
    return {"ok": True}


@router.get("/v1/actors/page")
def actors_page(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    cursor: str | None = None,
    limit: int = 30,
    q: str | None = None,
):
    limit = min(max(limit, 1), 60)
    filters, args = [], []
    if cursor:
        try:
            name, actor_id = decode_cursor(cursor, "actors", 2)
            if not isinstance(name, str) or not isinstance(actor_id, str):
                raise ValueError("分页游标无效，请刷新")
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
        filters.append("(a.name>? OR (a.name=? AND a.id>?))")
        args.extend([name, name, actor_id])
    if q and q.strip():
        filters.append("a.name ILIKE ?")
        args.append("%" + q.strip() + "%")
    where = "WHERE " + " AND ".join(filters) if filters else ""
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT a.id,a.name,a.aliases_json,a.person_id,"
            "(SELECT count(*) FROM video_actors va WHERE va.actor_id=a.id) AS video_count,"
            "(SELECT f.id FROM faces f WHERE f.person_id=a.person_id ORDER BY f.id LIMIT 1) AS face_id "
            "FROM actors a " + where + " ORDER BY a.name,a.id LIMIT ?",
            [*args, limit + 1],
        ).fetchall()
    items = []
    for row in rows[:limit]:
        item = dict(row)
        item["aliases"] = json.loads(item.pop("aliases_json"))
        face = item.pop("face_id")
        item["thumbnail_url"] = f"/api/v1/faces/{face}/thumbnail" if face else None
        items.append(item)
    last = items[-1] if items else None
    return {
        "items": items,
        "next_cursor": encode_cursor("actors", [last["name"], last["id"]]) if len(rows) > limit else None,
    }


@router.get("/v1/actors")
def list_actors(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT a.id,a.name,a.aliases_json,a.person_id,count(va.video_id) AS video_count,"
            "(SELECT f.frame_id FROM faces f WHERE f.person_id=a.person_id LIMIT 1) AS frame_id "
            "FROM actors a LEFT JOIN video_actors va ON va.actor_id=a.id GROUP BY a.id ORDER BY a.name"
        ).fetchall()
    return [
        {
            **dict(row),
            "aliases": json.loads(row["aliases_json"]),
            "thumbnail_url": f"/api/v1/frames/{row['frame_id']}/thumbnail" if row["frame_id"] else None,
        }
        for row in rows
    ]


@router.post("/v1/actors", status_code=201)
def create_actor(
    body: ActorBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    actor_id = str(uuid.uuid4())
    now = utcnow()
    aliases = list(dict.fromkeys(value.strip() for value in body.aliases if value.strip()))
    try:
        with app.db.transaction() as conn:
            if body.person_id and not conn.execute("SELECT 1 FROM people WHERE id=?", (body.person_id,)).fetchone():
                raise HTTPException(404, "人物不存在")
            if body.person_id and conn.execute("SELECT 1 FROM actors WHERE person_id=?", (body.person_id,)).fetchone():
                raise HTTPException(409, "该人物已关联其他演员")
            conn.execute(
                "INSERT INTO actors(id,name,aliases_json,person_id,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                (actor_id, body.name.strip(), json.dumps(aliases, ensure_ascii=False), body.person_id, now, now),
            )
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "演员名称已存在") from exc
    return {"id": actor_id}


@router.patch("/v1/actors/{actor_id}")
def update_actor(
    actor_id: str,
    body: ActorBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    aliases = list(dict.fromkeys(value.strip() for value in body.aliases if value.strip()))
    try:
        with app.db.transaction() as conn:
            if not conn.execute("SELECT 1 FROM actors WHERE id=?", (actor_id,)).fetchone():
                raise HTTPException(404, "演员不存在")
            if body.person_id and not conn.execute("SELECT 1 FROM people WHERE id=?", (body.person_id,)).fetchone():
                raise HTTPException(404, "人物不存在")
            if (
                body.person_id
                and conn.execute(
                    "SELECT 1 FROM actors WHERE person_id=? AND id<>?", (body.person_id, actor_id)
                ).fetchone()
            ):
                raise HTTPException(409, "该人物已关联其他演员")
            conn.execute(
                "UPDATE actors SET name=?,aliases_json=?,person_id=?,updated_at=? WHERE id=?",
                (
                    body.name.strip(),
                    json.dumps(aliases, ensure_ascii=False),
                    body.person_id,
                    utcnow(),
                    actor_id,
                ),
            )
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "演员名称已存在") from exc
    return {"ok": True}


@router.delete("/v1/actors/{actor_id}", status_code=204)
def delete_actor(
    actor_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.transaction() as conn:
        if not conn.execute("DELETE FROM actors WHERE id=?", (actor_id,)).rowcount:
            raise HTTPException(404, "演员不存在")


@router.post("/v1/actors/{target_id}/merge")
def merge_actors(
    target_id: str,
    body: ActorMergeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    sources = list(dict.fromkeys(value for value in body.source_ids if value != target_id))
    with app.db.transaction() as conn:
        if not conn.execute("SELECT 1 FROM actors WHERE id=?", (target_id,)).fetchone():
            raise HTTPException(404, "目标演员不存在")
        for source_id in sources:
            source = conn.execute("SELECT 1 FROM actors WHERE id=?", (source_id,)).fetchone()
            if not source:
                raise HTTPException(404, "包含不存在的源演员")
            videos = conn.execute("SELECT video_id FROM video_actors WHERE actor_id=?", (source_id,)).fetchall()
            conn.execute("DELETE FROM video_actors WHERE actor_id=?", (source_id,))
            for video in videos:
                conn.execute(
                    "INSERT OR IGNORE INTO video_actors(video_id,actor_id) VALUES(?,?)",
                    (video["video_id"], target_id),
                )
            conn.execute("DELETE FROM actors WHERE id=?", (source_id,))
    return {"ok": True}


def _tag_result(row) -> dict:
    item = dict(row)
    item["ai_enabled"] = bool(item.get("ai_enabled"))
    item["match_terms"] = json.loads(item.pop("match_terms_json", "[]") or "[]")
    return item


@router.get("/v1/tag-groups")
def list_tag_groups(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        groups = conn.execute(
            "SELECT g.*,count(DISTINCT t.id) AS tag_count,count(DISTINCT vt.video_id) AS video_count "
            "FROM tag_groups g LEFT JOIN tags t ON t.group_id=g.id "
            "LEFT JOIN video_tags vt ON vt.tag_id=t.id GROUP BY g.id ORDER BY g.sort_order,g.name"
        ).fetchall()
        result = []
        for group in groups:
            tags = conn.execute(
                "SELECT t.*,count(vt.video_id) AS video_count FROM tags t LEFT JOIN video_tags vt "
                "ON vt.tag_id=t.id WHERE t.group_id=? GROUP BY t.id ORDER BY video_count DESC,t.name",
                (group["id"],),
            ).fetchall()
            result.append({**dict(group), "tags": [_tag_result(tag) for tag in tags]})
    return result


@router.post("/v1/tag-groups", status_code=201)
def create_tag_group(
    body: TagGroupCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    group_id = str(uuid.uuid4())
    now = utcnow()
    try:
        with app.db.transaction() as conn:
            conn.execute(
                "INSERT INTO tag_groups(id,name,selection_mode,sort_order,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                (group_id, body.name.strip(), body.selection_mode, body.sort_order, now, now),
            )
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "分类组名称已存在") from exc
    return {"id": group_id}


@router.patch("/v1/tag-groups/{group_id}")
def update_tag_group(
    group_id: str,
    body: TagGroupUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    values = body.model_dump(exclude_unset=True)
    if "name" in values:
        values["name"] = values["name"].strip()
    with app.db.transaction() as conn:
        current = conn.execute("SELECT * FROM tag_groups WHERE id=?", (group_id,)).fetchone()
        if not current:
            raise HTTPException(404, "分类组不存在")
        if values.get("selection_mode") == "single" and current["selection_mode"] != "single":
            conflict = conn.execute(
                "SELECT vt.video_id FROM video_tags vt JOIN tags t ON t.id=vt.tag_id "
                "WHERE t.group_id=? GROUP BY vt.video_id HAVING count(*)>1 LIMIT 1",
                (group_id,),
            ).fetchone()
            if conflict:
                raise HTTPException(409, "已有影片在该组选择了多个标签，请先处理冲突")
        if values:
            fields = [f"{key}=?" for key in values]
            try:
                conn.execute(
                    f"UPDATE tag_groups SET {','.join(fields)},updated_at=? WHERE id=?",
                    [*values.values(), utcnow(), group_id],
                )
            except sqlite3.IntegrityError as exc:
                raise HTTPException(409, "分类组名称已存在") from exc
    return {"ok": True}


@router.delete("/v1/tag-groups/{group_id}", status_code=204)
def delete_tag_group(
    group_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if group_id == DEFAULT_TAG_GROUP_ID:
        raise HTTPException(409, "默认的“未分组”不能删除")
    with app.db.transaction() as conn:
        if conn.execute("SELECT 1 FROM tags WHERE group_id=? LIMIT 1", (group_id,)).fetchone():
            raise HTTPException(409, "请先移动或删除组内标签")
        if not conn.execute("DELETE FROM tag_groups WHERE id=?", (group_id,)).rowcount:
            raise HTTPException(404, "分类组不存在")


@router.get("/v1/tags")
def list_tags(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    group_id: str | None = None,
):
    args: list[object] = []
    where = ""
    if group_id:
        where = "WHERE t.group_id=?"
        args.append(group_id)
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT t.*,g.name AS group_name,g.selection_mode,count(vt.video_id) AS video_count "
            "FROM tags t JOIN tag_groups g ON g.id=t.group_id LEFT JOIN video_tags vt ON vt.tag_id=t.id "
            f"{where} GROUP BY t.id,g.id ORDER BY g.sort_order,g.name,video_count DESC,t.name",
            args,
        ).fetchall()
    return [_tag_result(row) for row in rows]


@router.post("/v1/tags", status_code=201)
def create_tag(
    body: TagCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    tag_id = str(uuid.uuid4())
    now = utcnow()
    terms = list(dict.fromkeys(value.strip() for value in body.match_terms if value.strip()))
    try:
        with app.db.transaction() as conn:
            if not conn.execute("SELECT 1 FROM tag_groups WHERE id=?", (body.group_id,)).fetchone():
                raise HTTPException(404, "分类组不存在")
            conn.execute(
                "INSERT INTO tags(id,group_id,name,ai_enabled,ai_method,ai_description,ai_threshold,"
                "match_terms_json,created_at,updated_at,example_threshold) VALUES(?,?,?,?,?,?,?,?,?,?,?)",
                (
                    tag_id,
                    body.group_id,
                    body.name.strip(),
                    int(body.ai_enabled),
                    body.ai_method,
                    body.ai_description.strip(),
                    body.ai_threshold,
                    json.dumps(terms, ensure_ascii=False),
                    now,
                    now,
                    body.example_threshold,
                ),
            )
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "该分类组中已存在同名标签") from exc
    return {"id": tag_id}


@router.patch("/v1/tags/{tag_id}")
def update_tag(
    tag_id: str,
    body: TagUpdateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    values = body.model_dump(exclude_unset=True)
    if "name" in values:
        values["name"] = values["name"].strip()
    if "ai_description" in values:
        values["ai_description"] = values["ai_description"].strip()
    if "ai_enabled" in values:
        values["ai_enabled"] = int(values["ai_enabled"])
    if "match_terms" in values:
        terms = list(dict.fromkeys(value.strip() for value in values.pop("match_terms") if value.strip()))
        values["match_terms_json"] = json.dumps(terms, ensure_ascii=False)
    with app.db.transaction() as conn:
        current = conn.execute("SELECT * FROM tags WHERE id=?", (tag_id,)).fetchone()
        if not current:
            raise HTTPException(404, "标签不存在")
        target_group = values.get("group_id", current["group_id"])
        group = conn.execute("SELECT selection_mode FROM tag_groups WHERE id=?", (target_group,)).fetchone()
        if not group:
            raise HTTPException(404, "分类组不存在")
        if target_group != current["group_id"] and group["selection_mode"] == "single":
            conflict = conn.execute(
                "SELECT 1 FROM video_tags moving JOIN video_tags existing ON existing.video_id=moving.video_id "
                "JOIN tags other ON other.id=existing.tag_id WHERE moving.tag_id=? AND other.group_id=? "
                "AND other.id<>? LIMIT 1",
                (tag_id, target_group, tag_id),
            ).fetchone()
            if conflict:
                raise HTTPException(409, "部分影片在目标单选组已有标签")
        values = {key: value for key, value in values.items() if value != current[key]}
        if values:
            fields = [f"{key}=?" for key in values]
            try:
                conn.execute(
                    f"UPDATE tags SET {','.join(fields)},updated_at=? WHERE id=?",
                    [*values.values(), utcnow(), tag_id],
                )
            except sqlite3.IntegrityError as exc:
                raise HTTPException(409, "该分类组中已存在同名标签") from exc
    return {"ok": True}


@router.delete("/v1/tags/{tag_id}", status_code=204)
def delete_tag(
    tag_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.transaction() as conn:
        if not conn.execute("DELETE FROM tags WHERE id=?", (tag_id,)).rowcount:
            raise HTTPException(404, "标签不存在")


@router.post("/v1/tags/{target_id}/merge")
def merge_tags(
    target_id: str,
    body: TagMergeBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    source_ids = list(dict.fromkeys(value for value in body.source_ids if value != target_id))
    with app.db.transaction() as conn:
        target = conn.execute("SELECT group_id FROM tags WHERE id=?", (target_id,)).fetchone()
        if not target:
            raise HTTPException(404, "目标标签不存在")
        if source_ids:
            placeholders = ",".join("?" for _ in source_ids)
            sources = conn.execute(f"SELECT id,group_id FROM tags WHERE id IN ({placeholders})", source_ids).fetchall()
            if len(sources) != len(source_ids):
                raise HTTPException(404, "包含不存在的源标签")
            if any(row["group_id"] != target["group_id"] for row in sources):
                raise HTTPException(400, "只能合并同一分类组内的标签")
            videos = conn.execute(
                f"SELECT DISTINCT video_id FROM video_tags WHERE tag_id IN ({placeholders})", source_ids
            ).fetchall()
            conn.execute(f"DELETE FROM video_tags WHERE tag_id IN ({placeholders})", source_ids)
            for video in videos:
                conn.execute(
                    "INSERT OR IGNORE INTO video_tags(video_id,tag_id) VALUES(?,?)",
                    (video["video_id"], target_id),
                )
            conn.execute(f"DELETE FROM tag_suggestions WHERE tag_id IN ({placeholders})", source_ids)
            conn.execute(f"DELETE FROM tags WHERE id IN ({placeholders})", source_ids)
    return {"ok": True}


@router.post("/v1/videos/tags/bulk")
def bulk_video_tags(
    body: BulkTagsBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    video_ids = list(dict.fromkeys(body.video_ids))
    tag_ids = list(dict.fromkeys(body.tag_ids))
    with app.db.transaction() as conn:
        tag_placeholders = ",".join("?" for _ in tag_ids)
        tags = conn.execute(
            f"SELECT t.id,t.group_id,g.selection_mode FROM tags t JOIN tag_groups g ON g.id=t.group_id "
            f"WHERE t.id IN ({tag_placeholders})",
            tag_ids,
        ).fetchall()
        if len(tags) != len(tag_ids):
            raise HTTPException(400, "包含不存在的标签")
        single_groups: dict[str, int] = {}
        for tag in tags:
            if tag["selection_mode"] == "single":
                single_groups[tag["group_id"]] = single_groups.get(tag["group_id"], 0) + 1
        if any(count > 1 for count in single_groups.values()):
            raise HTTPException(400, "单选分类组只能批量选择一个标签")
        for video_id in video_ids:
            if not conn.execute("SELECT 1 FROM videos WHERE id=?", (video_id,)).fetchone():
                raise HTTPException(404, "包含不存在的影片")
            if body.action == "replace":
                conn.execute("DELETE FROM video_tags WHERE video_id=?", (video_id,))
            elif body.action == "remove":
                conn.execute(
                    f"DELETE FROM video_tags WHERE video_id=? AND tag_id IN ({tag_placeholders})",
                    [video_id, *tag_ids],
                )
                continue
            for group_id in single_groups:
                conn.execute(
                    "DELETE FROM video_tags WHERE video_id=? AND tag_id IN (SELECT id FROM tags WHERE group_id=?)",
                    (video_id, group_id),
                )
            for tag_id in tag_ids:
                conn.execute("INSERT OR IGNORE INTO video_tags(video_id,tag_id) VALUES(?,?)", (video_id, tag_id))
    return {"ok": True, "video_count": len(video_ids)}


@router.post("/v1/tag-suggestions/analyze", status_code=202)
def analyze_tag_suggestions(
    body: AnalyzeTagsBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    idempotency_key: Annotated[str | None, Header()] = None,
):
    try:
        with app.db.transaction() as conn:
            identity, previous = receipt(conn, _, idempotency_key, "tag-analysis", body.model_dump())
            if previous is not None:
                return previous
            job_id = app.tag_suggestions.enqueue(
                body.video_ids, force=body.force, tag_ids=body.tag_ids, connection=conn,
            )
            result = {"job_id": job_id}
            save_receipt(conn, identity, result)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return result


@router.get("/v1/tag-suggestions")
def list_tag_suggestions(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    status: Literal["pending", "accepted", "rejected", "all"] = "pending",
    limit: int = 200,
    tag_id: str | None = None,
):
    args: list[object] = []
    where = ""
    if status != "all":
        where = "WHERE s.status=?"
        args.append(status)
    if tag_id:
        where += (" AND " if where else "WHERE ") + "s.tag_id=?"
        args.append(tag_id)
    args.append(min(max(limit, 1), 500))
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT s.*,t.name AS tag_name,t.group_id,g.name AS group_name,g.selection_mode,"
            "coalesce(vm.title,v.display_name) AS video_title FROM tag_suggestions s "
            "JOIN tags t ON t.id=s.tag_id JOIN tag_groups g ON g.id=t.group_id "
            "JOIN videos v ON v.id=s.video_id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            f"{where} ORDER BY s.confidence DESC,s.updated_at DESC LIMIT ?",
            args,
        ).fetchall()
    result = []
    for row in rows:
        item = dict(row)
        evidence = json.loads(item.pop("evidence_json") or "[]")
        for value in evidence:
            if value.get("frame_id"):
                value["thumbnail_url"] = f"/api/v1/frames/{value['frame_id']}/thumbnail"
            if value.get("reference_frame_id"):
                value["reference_thumbnail_url"] = f"/api/v1/frames/{value['reference_frame_id']}/thumbnail"
        item["evidence"] = evidence
        result.append(item)
    return result


@router.get("/v1/videos/{video_id}/tag-suggestions")
def video_tag_suggestions(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    status: Literal["pending", "accepted", "rejected", "all"] = "pending",
):
    args: list[object] = [video_id]
    where = "s.video_id=?"
    if status != "all":
        where += " AND s.status=?"
        args.append(status)
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT s.*,t.name AS tag_name,t.group_id,g.name AS group_name,g.selection_mode "
            "FROM tag_suggestions s JOIN tags t ON t.id=s.tag_id JOIN tag_groups g ON g.id=t.group_id "
            f"WHERE {where} ORDER BY s.confidence DESC",
            args,
        ).fetchall()
    result = []
    for row in rows:
        item = dict(row)
        evidence = json.loads(item.pop("evidence_json") or "[]")
        for value in evidence:
            if value.get("frame_id"):
                value["thumbnail_url"] = f"/api/v1/frames/{value['frame_id']}/thumbnail"
            if value.get("reference_frame_id"):
                value["reference_thumbnail_url"] = f"/api/v1/frames/{value['reference_frame_id']}/thumbnail"
        item["evidence"] = evidence
        result.append(item)
    return result


@router.post("/v1/tag-suggestions/decide")
def decide_tag_suggestions(
    body: SuggestionDecisionBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    ids = list(dict.fromkeys(body.suggestion_ids))
    placeholders = ",".join("?" for _ in ids)
    with app.db.transaction() as conn:
        rows = conn.execute(
            "SELECT s.id,s.video_id,s.tag_id,s.video_fingerprint,s.tag_revision,s.evidence_json,t.group_id,"
            "t.ai_method,t.updated_at AS current_revision,g.selection_mode,v.fingerprint AS current_fingerprint "
            "FROM tag_suggestions s JOIN tags t ON t.id=s.tag_id "
            "JOIN tag_groups g ON g.id=t.group_id JOIN videos v ON v.id=s.video_id "
            f"WHERE s.id IN ({placeholders})",
            ids,
        ).fetchall()
        if len(rows) != len(ids):
            raise HTTPException(404, "包含不存在的标签建议")
        if body.action == "reject":
            conn.execute(
                f"UPDATE tag_suggestions SET status='rejected',updated_at=? WHERE id IN ({placeholders})",
                [utcnow(), *ids],
            )
        else:
            for row in rows:
                if row["ai_method"] == "examples" and (
                    row["video_fingerprint"] != row["current_fingerprint"]
                    or row["tag_revision"] != row["current_revision"]
                ):
                    raise HTTPException(409, "建议已过期，请重新分析")
                if row["ai_method"] == "examples":
                    evidence = json.loads(row["evidence_json"] or "[]")
                    reference_id = evidence[0].get("reference_frame_id") if evidence else None
                    valid = conn.execute(
                        "SELECT 1 FROM tag_reference_frames r JOIN frames f ON f.id=r.frame_id AND "
                        "f.video_id=r.video_id "
                        "JOIN videos v ON v.id=r.video_id WHERE r.tag_id=? AND r.frame_id=? "
                        "AND v.available=1 AND v.fingerprint=r.video_fingerprint AND "
                        "v.indexed_fingerprint=v.fingerprint "
                        "AND v.visual_model_version=r.model_version AND r.model_version=? AND f.embedding IS NOT NULL",
                        (row["tag_id"], reference_id, app.models.component_versions().get("visual") or ""),
                    ).fetchone()
                    if not valid:
                        raise HTTPException(409, "示例画面或模型已变化，请更新示例并重新分析")
                if row["selection_mode"] == "single":
                    conflict = conn.execute(
                        "SELECT vt.tag_id FROM video_tags vt JOIN tags t ON t.id=vt.tag_id "
                        "WHERE vt.video_id=? AND t.group_id=? AND vt.tag_id<>? LIMIT 1",
                        (row["video_id"], row["group_id"], row["tag_id"]),
                    ).fetchone()
                    if conflict and not body.replace_single:
                        raise HTTPException(409, "单选组已有正式标签，请确认替换")
                    if conflict:
                        conn.execute(
                            "DELETE FROM video_tags WHERE video_id=? "
                            "AND tag_id IN (SELECT id FROM tags WHERE group_id=?)",
                            (row["video_id"], row["group_id"]),
                        )
                conn.execute(
                    "INSERT OR IGNORE INTO video_tags(video_id,tag_id) VALUES(?,?)",
                    (row["video_id"], row["tag_id"]),
                )
                conn.execute(
                    "UPDATE tag_suggestions SET status='accepted',updated_at=? WHERE id=?",
                    (utcnow(), row["id"]),
                )
    return {"ok": True}


@router.patch("/v1/videos/{video_id}/state")
def update_video_state(
    video_id: str,
    body: VideoStateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    values = body.model_dump(exclude_unset=True)
    event_id = values.pop("progress_event_id", None)
    compare_base = "base_last_played_at" in values
    baseline = values.pop("base_last_played_at", None)
    if event_id and ("progress_ms" not in values or not compare_base or "favorited" in values or "liked" in values):
        raise HTTPException(422, "进度同步需要进度和基准时间，不得混合收藏操作")
    with app.db.transaction() as conn:
        video = conn.execute("SELECT duration_ms,media_type FROM videos WHERE id=? FOR UPDATE", (video_id,)).fetchone()
        if not video:
            raise HTTPException(404, "视频不存在")
        if video["media_type"] == "image" and any(
            key in values for key in ("progress_ms", "completed", "last_played_at")
        ):
            raise HTTPException(422, "图片不支持播放进度")
        current = conn.execute("SELECT * FROM video_state WHERE video_id=?", (video_id,)).fetchone()
        if event_id:
            receipt = conn.execute(
                "SELECT result_json FROM playback_event_receipts WHERE video_id=? AND event_id=?", (video_id, event_id)
            ).fetchone()
            if receipt:
                return json.loads(receipt["result_json"])
        if compare_base and (current["last_played_at"] if current else None) != baseline:
            raise HTTPException(409, "服务器已有更新的观看记录，未覆盖现有进度")
        state = {
            "liked": bool(current["liked"]) if current else False,
            "favorited": bool(current["favorited"]) if current else False,
            "favorited_at": current["favorited_at"] if current else None,
            "progress_ms": current["progress_ms"] if current else 0,
            "completed": bool(current["completed"]) if current else False,
            "last_played_at": current["last_played_at"] if current else None,
        }
        was_favorited = state["favorited"]
        state.update(values)
        if "favorited" in values:
            if not state["favorited"]:
                state["favorited_at"] = None
            elif not was_favorited:
                state["favorited_at"] = utcnow()
        if "progress_ms" in values:
            duration = video["duration_ms"] or values["progress_ms"]
            state["progress_ms"] = min(values["progress_ms"], max(duration, 0))
            state["last_played_at"] = utcnow()
            if "completed" not in values and duration:
                state["completed"] = state["progress_ms"] >= duration * 0.9
        now = utcnow()
        conn.execute(
            "INSERT INTO video_state(video_id,liked,favorited,progress_ms,completed,"
            "last_played_at,updated_at,favorited_at) "
            "VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(video_id) DO UPDATE SET liked=excluded.liked,"
            "favorited=excluded.favorited,favorited_at=excluded.favorited_at,progress_ms=excluded.progress_ms,completed=excluded.completed,"
            "last_played_at=excluded.last_played_at,updated_at=excluded.updated_at",
            (
                video_id,
                int(state["liked"]),
                int(state["favorited"]),
                state["progress_ms"],
                int(state["completed"]),
                state["last_played_at"],
                now,
                state["favorited_at"],
            ),
        )
        result = {**state, "video_id": video_id}
        if event_id:
            conn.execute(
                "INSERT INTO playback_event_receipts(video_id,event_id,result_json,created_at) VALUES(?,?,?,?)",
                (video_id, event_id, json.dumps(result), now),
            )
            conn.execute(
                "DELETE FROM playback_event_receipts WHERE video_id=? AND event_id NOT IN "
                "(SELECT event_id FROM playback_event_receipts WHERE video_id=? ORDER BY created_at DESC LIMIT 32)",
                (video_id, video_id),
            )
    return result


@router.patch("/v1/videos/state/bulk")
def update_video_state_bulk(
    body: BulkVideoStateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    video_ids = list(dict.fromkeys(body.video_ids))
    placeholders = ",".join("?" for _ in video_ids)
    with app.db.transaction() as conn:
        existing = {row["id"] for row in conn.execute(f"SELECT id FROM videos WHERE id IN ({placeholders})", video_ids)}
        missing = [video_id for video_id in video_ids if video_id not in existing]
        if missing:
            raise HTTPException(404, {"message": "部分视频不存在", "video_ids": missing})
        now = utcnow()
        conn.executemany(
            "INSERT OR IGNORE INTO video_state("
            "video_id,liked,favorited,progress_ms,completed,last_played_at,updated_at"
            ") VALUES(?,0,0,0,0,NULL,?)",
            ((video_id, now) for video_id in video_ids),
        )
        if body.action == "unfavorite":
            conn.execute(
                f"UPDATE video_state SET favorited=0,favorited_at=NULL,updated_at=? WHERE video_id IN ({placeholders})",
                (now, *video_ids),
            )
        elif body.action == "unlike":
            conn.execute(
                f"UPDATE video_state SET liked=0,updated_at=? WHERE video_id IN ({placeholders})",
                (now, *video_ids),
            )
        else:
            conn.execute(
                f"UPDATE video_state SET progress_ms=0,completed=0,last_played_at=NULL,updated_at=? "
                f"WHERE video_id IN ({placeholders})",
                (now, *video_ids),
            )
    return {"updated": len(video_ids), "action": body.action}


@router.get("/v1/preferences")
def get_preferences(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return _preferences(app)


@router.patch("/v1/preferences")
def update_preferences(
    body: PreferencesBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    current = _preferences(app)
    values = body.model_dump(exclude_unset=True)
    if values.get("upload_paths") is not None:
        cleaned = {}
        for source_id, path in values["upload_paths"].items():
            if len(source_id) > 100 or len(path) > 4096:
                raise HTTPException(400, "上传目录配置过长")
            try:
                cleaned[source_id] = safe_relative_path(path)
            except ValueError as exc:
                raise HTTPException(400, str(exc)) from exc
        values["upload_paths"] = cleaned
    current.update(values)
    app.db.set_setting("preferences", current)
    return current


@router.get("/v1/activity")
def activity(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 50,
):
    preferences = _preferences(app)
    seen = preferences.get("notifications_seen_at") or ""
    items: list[dict] = []
    with app.db.read() as conn:
        for row in conn.execute(
            "SELECT j.id,j.kind,j.status,j.progress,j.message,j.error,j.created_at,j.finished_at,"
            "coalesce(nullif(vm.title,''),v.display_name) AS video_title FROM jobs j "
            "LEFT JOIN videos v ON v.id=(j.payload_json::jsonb->>'video_id') "
            "LEFT JOIN video_metadata vm ON vm.video_id=v.id ORDER BY j.created_at DESC LIMIT ?",
            (min(max(limit, 1), 100),),
        ).fetchall():
            value = dict(row)
            value.update({"type": "job", "timestamp": row["finished_at"] or row["created_at"]})
            items.append(value)
        for row in conn.execute(
            "SELECT id,filename,status,progress,message,error,created_at,updated_at FROM uploads "
            "ORDER BY updated_at DESC LIMIT ?",
            (min(max(limit, 1), 100),),
        ).fetchall():
            value = dict(row)
            value.update({"type": "upload", "kind": "upload", "timestamp": row["updated_at"]})
            items.append(value)
        for row in conn.execute(
            "SELECT id,display_name,status,progress,error,created_at,updated_at FROM downloads "
            "ORDER BY updated_at DESC LIMIT ?",
            (min(max(limit, 1), 100),),
        ).fetchall():
            value = dict(row)
            value.update(
                {
                    "type": "download",
                    "kind": "aria2_download",
                    "message": row["display_name"],
                    "timestamp": row["updated_at"],
                }
            )
            items.append(value)
        for row in conn.execute(
            "SELECT s.id,s.status,s.confidence,s.updated_at,t.name AS tag_name,g.name AS group_name,"
            "coalesce(vm.title,v.display_name) AS video_title FROM tag_suggestions s "
            "JOIN tags t ON t.id=s.tag_id JOIN tag_groups g ON g.id=t.group_id JOIN videos v ON v.id=s.video_id "
            "LEFT JOIN video_metadata vm ON vm.video_id=v.id ORDER BY s.updated_at DESC LIMIT ?",
            (min(max(limit, 1), 100),),
        ).fetchall():
            value = dict(row)
            value.update(
                {
                    "type": "tag_suggestion",
                    "kind": "tag_suggestion",
                    "message": f"{row['video_title']}：{row['group_name']} / {row['tag_name']}",
                    "timestamp": row["updated_at"],
                }
            )
            items.append(value)
    items.sort(key=lambda item: item.get("timestamp") or "", reverse=True)
    items = items[: min(max(limit, 1), 100)]
    return {"items": items, "unread": sum(1 for item in items if (item.get("timestamp") or "") > seen)}


@router.post("/v1/activity/read")
def mark_activity_read(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    preferences = _preferences(app)
    preferences["notifications_seen_at"] = utcnow()
    app.db.set_setting("preferences", preferences)
    return {"ok": True, "notifications_seen_at": preferences["notifications_seen_at"]}


@router.get("/v1/people")
def people(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT p.id,p.name,p.is_named,p.hidden,p.face_count,"
            "(SELECT a.id FROM actors a WHERE a.person_id=p.id LIMIT 1) AS actor_id,"
            "(SELECT f.frame_id FROM faces f WHERE f.person_id=p.id LIMIT 1) AS frame_id "
            "FROM people p ORDER BY p.is_named DESC,p.face_count DESC"
        ).fetchall()
    return [
        {
            **dict(row),
            "thumbnail_url": f"/api/v1/frames/{row['frame_id']}/thumbnail" if row["frame_id"] else None,
        }
        for row in rows
    ]


@router.get("/v1/people/page")
def people_page(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    cursor: str | None = None,
    limit: int = 30,
    q: str | None = None,
):
    limit = min(max(limit, 1), 60)
    where, args = "", []
    if cursor:
        try:
            named, count, person_id = decode_cursor(cursor, "people", 3)
            if type(named) is not int or type(count) is not int or not isinstance(person_id, str):
                raise ValueError("分页游标无效，请刷新")
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
        where = (
            "WHERE (p.is_named<? OR (p.is_named=? AND p.face_count<?) OR (p.is_named=? AND p.face_count=? AND p.id>?))"
        )
        args = [named, named, count, named, count, person_id]
    if q and q.strip():
        where += (" AND " if where else "WHERE ") + "p.name ILIKE ?"
        args.append("%" + q.strip() + "%")
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT page.*,(SELECT a.id FROM actors a WHERE a.person_id=page.id ORDER BY a.id LIMIT 1) AS actor_id,"
            "(SELECT f.id FROM faces f WHERE f.person_id=page.id ORDER BY f.id LIMIT 1) AS face_id "
            "FROM (SELECT p.id,p.name,p.is_named,p.hidden,p.face_count FROM people p "
            + where
            + " ORDER BY p.is_named DESC,p.face_count DESC,p.id LIMIT ?) page "
            "ORDER BY page.is_named DESC,page.face_count DESC,page.id",
            [*args, limit + 1],
        ).fetchall()
    items = [
        {**dict(row), "thumbnail_url": f"/api/v1/faces/{row['face_id']}/thumbnail" if row["face_id"] else None}
        for row in rows[:limit]
    ]
    last = items[-1] if items else None
    return {
        "items": items,
        "next_cursor": encode_cursor("people", [last["is_named"], last["face_count"], last["id"]])
        if len(rows) > limit
        else None,
    }


@router.get("/v1/people/{person_id}/videos/page")
def person_videos_page(
    person_id: str,
    app: Annotated[Services, Depends(services)],
    user: Annotated[dict, Depends(require_auth)],
    cursor: str | None = None,
    limit: int = 30,
    media_type: Literal["all", "video", "image"] = "video",
):
    limit = min(max(limit, 1), 60)
    offset = 0
    if cursor:
        try:
            scope, offset = decode_cursor(cursor, "person-videos", 2)
            if scope != person_id or type(offset) is not int or offset < 0:
                raise ValueError("分页游标无效，请刷新")
        except ValueError as exc:
            raise HTTPException(422, str(exc)) from exc
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM people WHERE id=?", (person_id,)).fetchone():
            raise HTTPException(404, "人物不存在")
    rows = videos(app, user, person_id=person_id, limit=limit + 1, offset=offset, media_type=media_type)
    return {
        "items": rows[:limit],
        "next_cursor": encode_cursor("person-videos", [person_id, offset + limit]) if len(rows) > limit else None,
    }


@router.get("/v1/people/{person_id}")
def person_detail(
    person_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    with app.db.read() as conn:
        row = conn.execute(
            "SELECT p.*,(SELECT count(*) FROM person_reference_samples r WHERE r.person_id=p.id) AS reference_count,"
            "(SELECT f.id FROM faces f WHERE f.person_id=p.id ORDER BY f.id LIMIT 1) AS "
            "face_id FROM people p WHERE p.id=?",
            (person_id,),
        ).fetchone()
    if not row:
        raise HTTPException(404, "人物已合并或不存在，请返回人物列表刷新")
    result = {k: v for k, v in dict(row).items() if k != "centroid_blob"}
    result["thumbnail_url"] = f"/api/v1/faces/{row['face_id']}/thumbnail" if row["face_id"] else None
    return result


@router.get("/v1/people/{person_id}/faces")
def person_faces(
    person_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 200,
    offset: int = 0,
):
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM people WHERE id=?", (person_id,)).fetchone():
            raise HTTPException(404, "人物不存在")
        rows = conn.execute(
            "SELECT f.id,f.frame_id,f.video_id,f.bbox_json,f.confidence,fr.timestamp_ms,"
            "coalesce(vm.title,v.display_name) AS video_title FROM faces f JOIN frames fr ON fr.id=f.frame_id "
            "JOIN videos v ON v.id=f.video_id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            "WHERE f.person_id=? ORDER BY f.confidence DESC,f.id LIMIT ? OFFSET ?",
            (person_id, min(max(limit, 1), 500), max(offset, 0)),
        ).fetchall()
    return [
        {
            **dict(row),
            "bbox": json.loads(row["bbox_json"]),
            "thumbnail_url": f"/api/v1/faces/{row['id']}/thumbnail",
        }
        for row in rows
    ]


@router.patch("/v1/people/{person_id}")
def update_person(
    person_id: str,
    body: PersonBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    from .text import normalize_text

    with app.db.transaction() as conn:
        changed = conn.execute(
            "UPDATE people SET name=?,normalized_name=?,is_named=1,hidden=coalesce(?,hidden),updated_at=? WHERE id=?",
            (
                body.name.strip(),
                normalize_text(body.name),
                int(body.hidden) if body.hidden is not None else None,
                utcnow(),
                person_id,
            ),
        ).rowcount
    if not changed:
        raise HTTPException(404, "人物不存在")
    return {"ok": True}


@router.post("/v1/people/{target_id}/merge")
def merge_people(
    target_id: str,
    body: MergePeopleBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    from .person_corrections import merge_identities

    try:
        with app.db.transaction() as conn:
            count = merge_identities(conn, target_id, body.source_ids)
    except LookupError as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"ok": True, "id": target_id, "face_count": count}


@router.delete("/v1/people/{person_id}/reference-samples")
def clear_person_reference_samples(
    person_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    with app.db.transaction() as conn:
        if not conn.execute("SELECT id FROM people WHERE id=? FOR UPDATE", (person_id,)).fetchone():
            raise HTTPException(404, "人物不存在")
        conn.execute("DELETE FROM person_reference_samples WHERE person_id=?", (person_id,))
    return {"ok": True}


@router.post("/v1/people/{person_id}/split")
def split_person(
    person_id: str,
    body: SplitFacesBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    from .text import normalize_text

    new_id = str(uuid.uuid4())
    name = body.name.strip() or f"未命名人物 {new_id[:6]}"
    placeholders = ",".join("?" for _ in body.face_ids)
    with app.db.transaction() as conn:
        if not conn.execute("SELECT id FROM people WHERE id=? FOR UPDATE", (person_id,)).fetchone():
            raise HTTPException(404, "人物不存在")
        rows = conn.execute(
            f"SELECT id FROM faces WHERE person_id=? AND id IN ({placeholders})", [person_id, *body.face_ids]
        ).fetchall()
        if not rows:
            raise HTTPException(400, "没有可拆分的人脸")
        now = utcnow()
        conn.execute(
            "INSERT INTO people(id,name,normalized_name,is_named,created_at,updated_at) VALUES(?,?,?,?,?,?)",
            (new_id, name, normalize_text(name), int(bool(body.name.strip())), now, now),
        )
        ids = [row["id"] for row in rows]
        conn.execute(f"UPDATE faces SET person_id=? WHERE id IN ({','.join('?' for _ in ids)})", [new_id, *ids])
        from .person_corrections import recalculate_person, remember_faces

        # Reconstruct the same stable origin keys, moving old samples as well.
        remember_faces(conn, [new_id], new_id)
        for pid in (person_id, new_id):
            recalculate_person(conn, pid)
    return {"id": new_id}


@router.get("/v1/tokens")
def tokens(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT id,name,scopes_json,created_at,last_used_at,revoked_at FROM api_tokens ORDER BY created_at DESC"
        ).fetchall()
    result = []
    for row in rows:
        item = dict(row)
        raw_scopes = item.pop("scopes_json", '["admin"]')
        try:
            item["scopes"] = json.loads(raw_scopes)
        except (TypeError, json.JSONDecodeError):
            item["scopes"] = ["admin"]
        result.append(item)
    return result


@router.post("/v1/tokens", status_code=201)
def create_token(
    body: TokenBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        token_id, token = app.auth.create_api_token(body.name, body.scopes)
    except ValueError as exc:
        raise HTTPException(422, str(exc)) from exc
    return {"id": token_id, "token": token, "scopes": body.scopes}


@router.get("/v1/tokens/automation-scopes")
def automation_scopes(_: Annotated[dict, Depends(require_auth)]):
    return ROUTES_BY_SCOPE


@router.delete("/v1/tokens/{token_id}", status_code=204)
def revoke_token(
    token_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    app.auth.revoke_api_token(token_id)


class StorageMigrationBody(BaseModel):
    target: str = Field(min_length=1, max_length=4096)
    categories: list[str] = Field(min_length=1, max_length=10)
    retry: bool = False


@router.get("/v1/storage/locations")
def storage_locations(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    return app.storage_locations.status()


@router.post("/v1/storage/locations/migrate", status_code=202)
def migrate_storage(
    body: StorageMigrationBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        return app.storage_locations.start(body.target, list(dict.fromkeys(body.categories)), retry=body.retry)
    except (ValueError, OSError) as exc:
        raise HTTPException(409, str(exc)) from exc


@router.post("/v1/storage/locations/cleanup")
def cleanup_storage_copies(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    try:
        return app.storage_locations.cleanup()
    except (ValueError, OSError) as exc:
        raise HTTPException(409, str(exc)) from exc


@router.get("/v1/storage/content-hashes")
def content_hash_status(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    return app.content_hashes.status()


@router.post("/v1/storage/content-hashes/{action}")
def content_hash_action(
    action: Literal["start", "pause", "resume"],
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.content_hashes.action(action)


@router.get("/v1/storage/usage")
def storage_usage(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    refresh: bool = False,
):
    try:
        # 30 秒 TTL：/v1/storage/usage 本身就很贵（实时统计目录），快照语义足够。
        producer = lambda: app.storage_usage.usage(refresh=refresh)  # noqa: E731
        return _ttl_status(app, "storage_usage" if not refresh else "", 30.0, producer)
    except OSError as exc:
        raise HTTPException(500, "无法统计应用存储占用") from exc


@router.get("/v1/sources/{source_id}/capacity")
def source_capacity(
    source_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    refresh: bool = False,
):
    try:
        return app.storage_usage.capacity(source_id, refresh=refresh)
    except KeyError as exc:
        raise HTTPException(404, "媒体来源不存在") from exc
    except (OSError, RuntimeError) as exc:
        raise HTTPException(500, "无法读取媒体来源容量") from exc


@router.patch("/v1/sources/{source_id}/capacity")
def configure_source_capacity(
    source_id: str,
    body: SourceCapacityOverrideBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.storage_usage.configure_capacity_override(
            source_id,
            total_bytes=body.total_bytes,
            available_bytes=body.available_bytes,
        )
    except KeyError as exc:
        raise HTTPException(404, "媒体来源不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.get("/v1/system/resources")
def system_resources(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    status = app.resources.status()
    policy = status.get("policy") or {}
    memory_floor = max(
        int(policy.get("memory_reserve_mb") or 0) * 1024**2,
        int(int(status.get("memory_total_bytes") or 0) * float(policy.get("memory_reserve_percent") or 0) / 100),
    )
    pressured = bool(
        float(status.get("cpu_percent") or 0) >= float(policy.get("cpu_pause_percent") or 100)
        or (memory_floor and int(status.get("memory_available_bytes") or 0) < memory_floor)
    )
    app.accelerator.apply_resource_pressure(pressured)
    status["ai_gpu_profile"] = app.accelerator.gpu_profile()
    status["accelerator"] = app.accelerator.status()
    status["gpu"] = app.accelerator.hardware_metrics()
    status["compile_cache"] = app.inference.compile_cache_status
    return {
        **status,
        "remote_cache": app.remote_cache.status(),
        "rclone": app.sources.rclone.status(),
    }


@router.post("/v1/system/resources/rclone/reconcile")
def reconcile_rclone_processes(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    result = app.sources.rclone.reconcile_orphans()
    return {**result, "status": app.sources.rclone.status()}


@router.patch("/v1/system/resources")
def configure_system_resources(
    body: ResourcePolicyBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    values = body.model_dump(
        exclude={"manual_pause", "manual_transfer_pause", "profile", "ai_gpu_mode", "ai_gpu_device"}, exclude_none=True
    )
    try:
        if values:
            app.resources.configure(values)
        if body.profile is not None:
            app.resources.set_profile(body.profile)
        if body.ai_gpu_device is not None:
            if body.ai_gpu_device != "auto" and body.ai_gpu_device not in app.accelerator.devices:
                raise ValueError("所选显卡不在当前 OpenVINO 设备列表中")
            app.inference.select_gpu(body.ai_gpu_device, app.resources.set_gpu_device)
        if body.ai_gpu_mode is not None:
            app.resources.set_gpu_mode(body.ai_gpu_mode)
            app.accelerator.reset_gpu_profile()
            # The isolated visual worker owns a copy of Settings. Reap it so
            # the next request starts with the newly selected streams/batch.
            app.inference.close()
        if body.manual_pause is not None:
            app.resources.set_manual_pause(body.manual_pause)
        if body.manual_transfer_pause is not None:
            app.resources.set_manual_transfer_pause(body.manual_transfer_pause)
        status = app.resources.status()
        status["ai_gpu_profile"] = app.accelerator.gpu_profile()
        status["accelerator"] = app.accelerator.status()
        return {
            **status,
            "remote_cache": app.remote_cache.status(),
            "rclone": app.sources.rclone.status(),
        }
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/system/resources/pause")
def pause_system_resources(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """手动暂停 AI 与扫描（等价于 PATCH /v1/system/resources {"manual_pause": true}）。"""

    app.resources.set_manual_pause(True)
    status = app.resources.status()
    return {"manual_pause": bool(status.get("manual_pause")), "pressure_reason": status.get("pressure_reason")}


@router.post("/v1/system/resources/resume")
def resume_system_resources(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    """恢复被手动暂停的 AI 与扫描（清除 manual_pause）。"""

    app.resources.set_manual_pause(False)
    status = app.resources.status()
    return {"manual_pause": bool(status.get("manual_pause")), "pressure_reason": status.get("pressure_reason")}


@router.post("/v1/system/resources/cache/cleanup")
def cleanup_remote_cache(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    body: CacheCleanupBody | None = None,
):
    targets = set(body.targets if body is not None else ["remote_media"])
    results: dict[str, dict] = {}
    if "remote_media" in targets:
        results["remote_media"] = app.remote_cache.cleanup(force=True)
    if "rclone_vfs" in targets:
        results["rclone_vfs"] = app.sources.rclone.cleanup_vfs_cache()
    if "compile_cache" in targets:
        results["compile_cache"] = app.inference.cleanup_compile_cache(force=True)
    freed = sum(int(value.get("freed_bytes") or 0) for value in results.values())
    removed = sum(int(value.get("removed") or 0) for value in results.values())
    skipped = sum(int(value.get("skipped_active") or 0) for value in results.values())
    return {"freed_bytes": freed, "removed": removed, "skipped_active": skipped, "targets": results}


@router.get("/v1/system/diagnostics")
def system_diagnostics(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return {
        **app.diagnostics.status(),
        "database": {**app.db.status(), "activity": app.db.activity()},
        "inference": app.inference.status(),
        "events": app.events.status(),
        **app.maintenance.status(),
    }


@router.get("/v1/models")
def model_status(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    summary: bool = True,
):
    # 30 秒 TTL：/v1/models 需要探测运行时组件，逐次探活会把 P95 拉到秒级。
    return {
        **_ttl_status(app, f"models:{summary}", 30.0, lambda: app.models.status(summary=summary)),
        "recognition_enabled": recognition_config(app.db),
    }


@router.get("/v1/models/offline-helper")
def model_offline_helper(
    _: Annotated[dict, Depends(require_auth)],
):
    return Response(
        content=offline_helper_script(),
        media_type="text/x-python; charset=utf-8",
        headers={"Content-Disposition": 'attachment; filename="prepare-imagefind-models.py"'},
    )


@router.patch("/v1/models/config")
def configure_models(
    body: ModelConfigBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    def validated_url(value: str, label: str, *, allow_empty: bool = False) -> str:
        normalized = value.strip().rstrip("/")
        if not normalized and allow_empty:
            return ""
        parsed = urlsplit(normalized)
        if parsed.scheme not in {"http", "https"} or not parsed.hostname or parsed.username or parsed.password:
            raise HTTPException(400, f"{label}必须是无内嵌账号密码的 HTTP/HTTPS 地址")
        if parsed.query or parsed.fragment:
            raise HTTPException(400, f"{label}不能包含查询参数或片段")
        return normalized

    if body.recognition_enabled is not None:
        flags = recognition_config(app.db)
        updates = body.recognition_enabled.model_dump(exclude_none=True)
        manual = set(app.db.setting("recognition_manual_pending", []))
        manual.update(key for key, value in updates.items() if value and not flags[key])
        manual.difference_update(key for key, value in updates.items() if not value)
        flags.update(body.recognition_enabled.model_dump(exclude_none=True))
        app.db.set_setting("recognition_enabled", flags)
        app.db.set_setting("recognition_manual_pending", sorted(manual))

    endpoint = app.settings.model_hf_endpoint
    if body.hf_endpoint is not None:
        endpoint = validated_url(body.hf_endpoint, "Hugging Face 镜像地址")
        app.settings.model_hf_endpoint = endpoint
        app.db.set_setting("model_hf_endpoint", endpoint)

    pip_index = app.settings.pip_index_url
    if body.pip_index_url is not None:
        pip_index = validated_url(body.pip_index_url, "PyPI 镜像地址")
        app.settings.pip_index_url = pip_index
        app.db.set_setting("pip_index_url", pip_index)

    pytorch_index = app.settings.pytorch_index_url
    if body.pytorch_index_url is not None:
        pytorch_index = validated_url(body.pytorch_index_url, "PyTorch 轮子地址", allow_empty=True)
        app.settings.pytorch_index_url = pytorch_index
        app.db.set_setting("pytorch_index_url", pytorch_index)

    current_proxy = app.models.proxy_config()
    proxy_fields = {
        "proxy_enabled",
        "proxy_url",
        "proxy_username",
        "proxy_password",
        "clear_proxy_password",
    }
    if body.model_fields_set & proxy_fields:
        proxy_url = current_proxy["url"] if body.proxy_url is None else body.proxy_url.strip().rstrip("/")
        proxy_username = current_proxy["username"] if body.proxy_username is None else body.proxy_username.strip()
        proxy_enabled = (
            current_proxy["enabled"] or (body.proxy_url is not None and bool(proxy_url))
            if body.proxy_enabled is None
            else body.proxy_enabled
        )
        if proxy_url:
            proxy_url = validated_url(proxy_url, "代理地址")
        else:
            if proxy_enabled:
                raise HTTPException(400, "启用代理前请填写代理地址")
            proxy_username = ""
            proxy_enabled = False
        try:
            app.models.set_proxy_config(
                proxy_url,
                proxy_username,
                body.proxy_password,
                enabled=proxy_enabled,
                clear_password=body.clear_proxy_password or not proxy_url,
            )
        except ValueError as exc:
            raise HTTPException(400, str(exc)) from exc
    return {
        "recognition_enabled": recognition_config(app.db),
        "hf_endpoint": endpoint,
        "pip": {"index_url": pip_index, "pytorch_index_url": pytorch_index},
        "proxy": app.models.proxy_config(),
    }


@router.post("/v1/models/proxy/test")
def test_model_proxy(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return app.models.test_proxy()


@router.delete("/v1/models/{component}")
def uninstall_models(
    component: Literal["visual", "ocr", "faces", "all"],
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        active = conn.execute(
            "SELECT id FROM jobs WHERE kind='install_models' AND status IN ('queued','running') LIMIT 1"
        ).fetchone()
    if active:
        raise HTTPException(409, "模型正在安装，暂时不能删除")
    try:
        return app.models.uninstall(component)
    except ModelBusyError as exc:
        raise HTTPException(409, str(exc)) from exc
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/models/visual/cleanup")
def cleanup_visual_models(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        busy = conn.execute(
            "SELECT id FROM jobs WHERE kind IN ('install_models','prepare_ai_runtime') "
            "AND status IN ('queued','running') LIMIT 1"
        ).fetchone()
    if busy:
        raise HTTPException(409, "模型安装或修复正在进行")
    try:
        return app.models.cleanup_visual_duplicates()
    except ModelBusyError as exc:
        raise HTTPException(409, str(exc)) from exc
    except (ValueError, OSError) as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/index/reconcile", status_code=202)
def reconcile_index(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    job_ids = app.reconcile_ai()
    return {"queued": len(job_ids), "job_ids": job_ids}


@router.post("/v1/models/install", status_code=202)
def install_models(
    body: ModelInstallBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    if body.component != "all" and (body.url or body.sha256):
        raise HTTPException(400, "自定义地址或校验值只支持完整模型包安装")
    custom_bundle = bool(body.url or app.settings.model_bundle_url)
    if body.component == "all" and custom_bundle:
        job_id = app.jobs.enqueue("install_models", body.model_dump(), dedupe_key="install-models")
        return {"job_id": job_id, "job_ids": {"all": job_id}}

    status = app.models.status()
    ready = {
        "visual": bool(status["visual_ready"]),
        "ocr": bool(status["ocr_ready"]),
        "faces": bool(status["faces_ready"]),
    }
    operational = status.get("operational_components") or {}
    health = status.get("component_health") or {}
    components = list(("visual", "ocr", "faces")) if body.component == "all" else [body.component]
    job_ids = {}
    for component in components:
        if ready[component] and operational.get(component):
            continue
        if not ready[component] or health.get(component, {}).get("state") in {"outdated", "damaged"}:
            job_ids[component] = app.jobs.enqueue(
                "install_models",
                {"component": component},
                dedupe_key=f"install-model:{component}",
            )
        elif ready[component]:
            job_ids[component] = app.jobs.enqueue(
                "prepare_ai_runtime",
                {"components": [component]},
                dedupe_key=f"prepare-ai-runtime:{component}",
            )
    return {
        "job_id": next(iter(job_ids.values()), None),
        "job_ids": job_ids,
    }


@router.post("/v1/models/upload", status_code=202)
async def upload_model_bundle(
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    x_model_filename: Annotated[str | None, Header()] = None,
):
    filename = (x_model_filename or "models.tar.gz").strip()
    if len(filename) > 512 or not filename.lower().endswith((".tar.gz", ".tgz")):
        raise HTTPException(400, "只允许上传 .tar.gz 或 .tgz 模型包")
    with app.db.read() as conn:
        active = conn.execute(
            "SELECT id FROM jobs WHERE kind='install_models' AND status IN ('queued','running') LIMIT 1"
        ).fetchone()
    if active:
        raise HTTPException(409, "已有模型安装任务正在运行，请等待完成")
    maximum = int(app.settings.model_upload_gb * 1024**3)
    try:
        declared = int(request.headers.get("content-length", "0") or 0)
    except ValueError as exc:
        raise HTTPException(400, "Content-Length 无效") from exc
    if declared > maximum:
        raise HTTPException(413, f"模型包不能超过 {app.settings.model_upload_gb:g} GiB")
    downloads = app.settings.model_downloads_dir
    downloads.mkdir(parents=True, exist_ok=True)
    reserve = int(app.settings.upload_reserve_gb * 1024**3)
    if declared and declared + reserve > shutil.disk_usage(downloads).free:
        raise HTTPException(400, "NAS 可用空间不足，无法上传模型包")
    path = downloads / f"manual-{uuid.uuid4()}.tar.gz.part"
    final_path = path.with_suffix("")
    digest = hashlib.sha256()
    total = 0
    try:
        with path.open("xb") as output:
            os.chmod(path, 0o600)
            async for chunk in request.stream():
                total += len(chunk)
                if total > maximum:
                    raise HTTPException(413, f"模型包不能超过 {app.settings.model_upload_gb:g} GiB")
                digest.update(chunk)
                output.write(chunk)
            output.flush()
            os.fsync(output.fileno())
        if total == 0:
            raise HTTPException(400, "模型包为空")
        os.replace(path, final_path)
        actual = digest.hexdigest()
        job_id = app.jobs.enqueue(
            "install_models",
            {"archive_path": str(final_path), "sha256": actual},
            dedupe_key="install-models",
        )
        with app.db.read() as conn:
            queued = conn.execute("SELECT payload_json FROM jobs WHERE id=?", (job_id,)).fetchone()
        queued_payload = json.loads(queued["payload_json"]) if queued else {}
        if queued_payload.get("archive_path") != str(final_path):
            final_path.unlink(missing_ok=True)
            raise HTTPException(409, "已有模型安装任务正在运行，请等待完成")
        return {
            "job_id": job_id,
            "filename": filename,
            "size_bytes": total,
            "sha256": actual,
        }
    except Exception:
        path.unlink(missing_ok=True)
        final_path.unlink(missing_ok=True)
        raise


class DeviceRefreshBody(BaseModel):
    refresh_token: str = Field(min_length=32, max_length=256)
    request_id: str = Field(min_length=16, max_length=128)


class DeviceRevokeBody(BaseModel):
    refresh_token: str = Field(min_length=32, max_length=256)


class OidcStartBody(BaseModel):
    client: Literal["web", "app"] = "web"
    code_challenge: str | None = Field(default=None, max_length=128)


class OidcExchangeBody(BaseModel):
    code: str = Field(min_length=32, max_length=128)
    code_verifier: str = Field(min_length=43, max_length=128, pattern=r"^[A-Za-z0-9._~-]+$")


class OidcConfigBody(BaseModel):
    enabled: bool = False
    name: str = Field(default="统一登录", max_length=80)
    issuer: str = Field(default="", max_length=2048)
    external_url: str = Field(default="", max_length=2048)
    client_id: str = Field(default="", max_length=256)
    client_secret: str | None = Field(default=None, max_length=4096)
    allowed_subjects: list[str] = Field(default_factory=list, max_length=256)
    allowed_groups: list[str] = Field(default_factory=list, max_length=256)
    groups_claim: str = Field(default="groups", max_length=256)
    scopes: str = Field(default="openid profile email offline_access", max_length=1024)


def _device_cookie(response: Response, app: Services, value: dict):
    expires = datetime.fromisoformat(value["expires_at"])
    _set_cookie(
        response,
        app,
        name="imagefind_session",
        path="/",
        token=value["session_token"],
        csrf=value["csrf_token"],
        expires=expires,
        remember_device=False,
    )
    return value


@router.post("/v1/auth/device/login")
def device_login(body: LoginBody, request: Request, response: Response, app: Annotated[Services, Depends(services)]):
    if is_gateway_scope(request.scope):
        raise HTTPException(404, "接口不存在")
    try:
        return _device_cookie(
            response,
            app,
            app.identity.create_device(
                password=body.password,
                remember=body.remember_device,
                client_key=request.client.host if request.client else "unknown",
            ),
        )
    except LoginRateLimitError as exc:
        raise HTTPException(429, str(exc), headers={"Retry-After": str(exc.retry_after)}) from exc
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc


@router.post("/v1/auth/device/refresh")
def device_refresh(body: DeviceRefreshBody, response: Response, app: Annotated[Services, Depends(services)]):
    try:
        return _device_cookie(response, app, app.identity.renew(body.refresh_token, body.request_id))
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc
    except httpx.HTTPError as exc:
        raise HTTPException(503, "暂时无法连接统一认证服务，请稍后重试") from exc


@router.post("/v1/auth/device/revoke")
def device_revoke(body: DeviceRevokeBody, app: Annotated[Services, Depends(services)]):
    app.identity.revoke(body.refresh_token)
    return {"ok": True}


@router.get("/v1/auth/methods")
def auth_methods(request: Request, app: Annotated[Services, Depends(services)]):
    config = app.identity.config()
    enabled = bool(config.get("enabled")) and not is_gateway_scope(request.scope)
    return {"password": True, "oidc": {"enabled": enabled, "name": config.get("name") or "统一登录"}}


@router.get("/v1/auth/oidc/config")
def oidc_config(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    value = app.identity.config()
    value["callback_url"] = (value.get("external_url") or "").rstrip("/") + "/api/v1/auth/oidc/callback"
    return value


@router.put("/v1/auth/oidc/config")
def oidc_config_save(
    body: OidcConfigBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    try:
        return app.identity.configure(body.model_dump())
    except TLSInitializationError as exc:
        raise HTTPException(503, str(exc)) from exc
    except (ValueError, httpx.HTTPError) as exc:
        raise HTTPException(
            400,
            "无法保存统一登录配置，请检查地址、发现文档及允许名单" if isinstance(exc, httpx.HTTPError) else str(exc),
        ) from exc


@router.post("/v1/auth/oidc/start")
def oidc_start(body: OidcStartBody, request: Request, response: Response, app: Annotated[Services, Depends(services)]):
    if is_gateway_scope(request.scope):
        raise HTTPException(404, "请使用直接访问地址进行统一登录")
    try:
        value = app.identity.start(body.client, body.code_challenge)
    except (ValueError, httpx.HTTPError) as exc:
        raise HTTPException(400, "暂时无法连接统一认证服务" if isinstance(exc, httpx.HTTPError) else str(exc)) from exc
    if body.client == "web":
        response.set_cookie(
            "imagefind_oidc_state",
            value["state"],
            max_age=300,
            httponly=True,
            secure=request.url.scheme == "https",
            samesite="lax",
            path="/api/v1/auth/oidc/callback",
        )
    return {"authorization_url": value["authorization_url"]}


@router.get("/v1/auth/oidc/callback")
def oidc_callback(
    request: Request, app: Annotated[Services, Depends(services)], state: str = "", code: str = "", error: str = ""
):
    if error or not state or not code:
        raise HTTPException(400, "统一登录已取消或授权失败，请返回登录页重试")
    try:
        client, value = app.identity.callback(state, code, request.cookies.get("imagefind_oidc_state"))
    except (ValueError, httpx.HTTPError) as exc:
        raise HTTPException(400, "统一登录服务暂时不可用" if isinstance(exc, httpx.HTTPError) else str(exc)) from exc
    if client == "app":
        return RedirectResponse("com.imagefind.mobile:/oauth2redirect?code=" + quote(value, safe=""), status_code=302)
    response = RedirectResponse(app.identity.config()["external_url"] + "/", status_code=302)
    token, csrf, expires = value
    _set_cookie(
        response, app, name="imagefind_session", path="/", token=token, csrf=csrf, expires=expires, remember_device=True
    )
    response.delete_cookie("imagefind_oidc_state", path="/api/v1/auth/oidc/callback")
    return response


@router.post("/v1/auth/oidc/exchange")
def oidc_exchange(body: OidcExchangeBody, response: Response, app: Annotated[Services, Depends(services)]):
    try:
        return _device_cookie(response, app, app.identity.exchange(body.code, body.code_verifier))
    except ValueError as exc:
        raise HTTPException(401, str(exc)) from exc


class TagExamplesBody(BaseModel):
    frame_ids: list[str] = Field(default_factory=list, max_length=30)


class TagExamplePreviewBody(BaseModel):
    video_ids: list[str] = Field(min_length=1, max_length=100)


@router.get("/v1/videos/{video_id}/reference-frames")
def video_reference_frames(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 60,
    offset: int = 0,
):
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT f.id,f.video_id,f.timestamp_ms FROM frames f JOIN videos v ON v.id=f.video_id "
            "WHERE f.video_id=? AND f.embedding IS NOT NULL AND v.available=1 "
            "AND v.indexed_fingerprint=v.fingerprint AND v.visual_model_version=? ORDER "
            "BY f.timestamp_ms,f.id LIMIT ? OFFSET ?",
            (video_id, app.models.component_versions().get("visual") or "", min(max(limit, 1), 120), max(offset, 0)),
        ).fetchall()
    return [{**dict(r), "thumbnail_url": f"/api/v1/frames/{r['id']}/thumbnail"} for r in rows]


@router.get("/v1/tags/{tag_id}/examples")
def get_tag_examples(
    tag_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    from .tag_examples import reference_frames

    with app.db.read() as conn:
        if not conn.execute("SELECT id FROM tags WHERE id=?", (tag_id,)).fetchone():
            raise HTTPException(404, "分类不存在")
    return reference_frames(app.db, tag_id, app.models.component_versions().get("visual") or "")


@router.put("/v1/tags/{tag_id}/examples")
def put_tag_examples(
    tag_id: str,
    body: TagExamplesBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    from .tag_examples import save_references

    try:
        save_references(app.db, tag_id, body.frame_ids)
    except LookupError as exc:
        raise HTTPException(404, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"ok": True}


@router.post("/v1/tags/{tag_id}/examples/preview")
def preview_tag_examples(
    tag_id: str,
    body: TagExamplePreviewBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    from .tag_examples import example_evidence, reference_frames

    with app.db.read() as conn:
        tag = conn.execute("SELECT example_threshold FROM tags WHERE id=?", (tag_id,)).fetchone()
        if not tag:
            raise HTTPException(404, "分类不存在")
    with app.db.read() as conn:
        identifiers = list(dict.fromkeys(body.video_ids))
        rows = conn.execute(
            "SELECT v.id,coalesce(vm.title,v.display_name) AS title FROM videos v LEFT "
            "JOIN video_metadata vm ON vm.video_id=v.id WHERE v.id IN ("
            f"{','.join('?' for _ in identifiers)}"
            ") AND v.available=1",
            identifiers,
        ).fetchall()
        titles = {r["id"]: r["title"] for r in rows}
    results = []
    for video_id in identifiers:
        score, evidence = example_evidence(
            app.db, video_id, tag_id, app.models.component_versions().get("visual") or ""
        )
        for item in evidence:
            item["thumbnail_url"] = f"/api/v1/frames/{item['frame_id']}/thumbnail"
            item["reference_thumbnail_url"] = f"/api/v1/frames/{item['reference_frame_id']}/thumbnail"
        results.append(
            {
                "video_id": video_id,
                "video_title": titles.get(video_id, "视频不可用"),
                "similarity": score if evidence else None,
                "matched": bool(evidence and score >= tag["example_threshold"]),
                "evidence": evidence,
            }
        )
    return {
        "results": results,
        "examples": reference_frames(app.db, tag_id, app.models.component_versions().get("visual") or ""),
    }


@router.post("/v1/videos/{video_id}/reference-frames/index", status_code=202)
def index_reference_video(
    video_id: str, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    with app.db.read() as conn:
        if not conn.execute("SELECT id FROM videos WHERE id=? AND available=1", (video_id,)).fetchone():
            raise HTTPException(404, "视频不存在")
    return {"job_id": app.jobs.enqueue("index_video", {"video_id": video_id}, dedupe_key=f"index:{video_id}")}


@router.get("/v1/collections/{collection_id}/unassigned-videos")
def collection_candidates(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    user: Annotated[dict, Depends(require_auth)],
    q: str = "",
    limit: int = 24,
    offset: int = 0,
    media_type: Literal["all", "video", "image"] = "video",
):
    with app.db.read() as conn:
        if not conn.execute("SELECT id FROM collections WHERE id=?", (collection_id,)).fetchone():
            raise HTTPException(404, "合集不存在")
    return videos(app, user, unassigned_only=True, q=q, limit=limit, offset=offset, sort="added", media_type=media_type)


@router.post("/v1/duplicate-suggestions/analyze", status_code=202)
def analyze_duplicate_suggestions(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return {"job_id": app.duplicates.enqueue()}


@router.get("/v1/duplicate-suggestions")
def list_duplicate_suggestions(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    after: str = Query(default="", max_length=64),
    limit: int = Query(default=24, ge=1, le=100),
    status: Literal["pending", "ignored"] = "pending",
):
    return app.duplicates.page(after=after, limit=limit, status=status)


@router.post("/v1/duplicate-suggestions/{suggestion_id}/dismiss")
def dismiss_duplicate_suggestion(
    suggestion_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.duplicates.dismiss(suggestion_id)
    except KeyError as exc:
        raise HTTPException(404, "建议不存在") from exc
    return {"status": "ignored"}
