from __future__ import annotations

import asyncio
import hashlib
import json
import mimetypes
import os
import secrets
import shutil
import sqlite3
import uuid
from datetime import UTC, datetime, timedelta
from pathlib import Path
from typing import Annotated, Literal
from urllib.parse import quote, urlsplit

import httpx
from fastapi import APIRouter, Cookie, Depends, File, Form, Header, HTTPException, Request, Response, UploadFile
from fastapi.responses import RedirectResponse, StreamingResponse
from pydantic import BaseModel, Field, HttpUrl

from . import __version__
from .ai import ModelUnavailable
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
from .downloads import Aria2Unavailable
from .gateway import is_gateway_scope
from .models import ModelBusyError
from .offline_helper import offline_helper_script
from .remote import safe_relative_path
from .security import LoginRateLimitError
from .speech import SPEECH_INDEX_REVISION, SpeechStageError
from .speech_quality import transcript_quality_state

router = APIRouter(prefix="/api")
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
    if token and app.auth.verify_api_token(token, "admin"):
        return {"kind": "api"}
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
    password: str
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


class UploadCreateBody(BaseModel):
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
    action: Literal["cancel", "retry"]


class DownloadCreateBody(BaseModel):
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
    recognition_types: list[Literal["visual", "ocr", "person", "audio", "subtitle", "metadata"]] | None = None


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
    scopes: list[Literal["admin", "webdav", "media:read"]] = Field(default_factory=lambda: ["admin"])


class ModelInstallBody(BaseModel):
    component: Literal["visual", "ocr", "faces", "audio", "all"] = "all"
    variant: Literal["small", "medium"] | None = None
    url: str | None = None
    sha256: str | None = Field(default=None, pattern=r"^[0-9a-fA-F]{64}$")


class ModelConfigBody(BaseModel):
    hf_endpoint: str | None = Field(default=None, min_length=8, max_length=2048)
    pip_index_url: str | None = Field(default=None, min_length=8, max_length=2048)
    pytorch_index_url: str | None = Field(default=None, max_length=2048)
    proxy_enabled: bool | None = None
    proxy_url: str | None = Field(default=None, max_length=2048)
    proxy_username: str | None = Field(default=None, max_length=500)
    proxy_password: str | None = Field(default=None, max_length=2000)
    clear_proxy_password: bool = False


class SpeechConfigBody(BaseModel):
    language_policy: Literal["zh_priority", "auto", "zh"] | None = None
    quality_profile: Literal["speed", "balanced", "accuracy"] | None = None
    model_variant: Literal["small", "medium"] | None = None


class TranscriptReindexBody(BaseModel):
    language: Literal["auto", "zh", "en", "ja", "ko"] | None = None


class ResourcePolicyBody(BaseModel):
    profile: Literal["quiet", "balanced", "turbo"] | None = None
    manual_pause: bool | None = None
    cpu_pause_percent: float | None = Field(default=None, ge=20, le=100)
    cpu_resume_percent: float | None = Field(default=None, ge=10, le=95)
    memory_reserve_mb: int | None = Field(default=None, ge=128, le=65536)
    memory_reserve_percent: float | None = Field(default=None, ge=5, le=80)
    disk_reserve_gb: float | None = Field(default=None, ge=0.5, le=1024)
    ai_gpu_mode: Literal["low", "balanced", "throughput"] | None = None


class CacheCleanupBody(BaseModel):
    targets: list[Literal["remote_media", "rclone_vfs"]] = Field(default_factory=lambda: ["remote_media"])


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
    ai_method: Literal["visual", "text"] = "visual"
    ai_description: str = Field(default="", max_length=1000)
    ai_threshold: float = Field(default=0.28, ge=-1, le=1)
    match_terms: list[str] = Field(default_factory=list, max_length=100)


class TagUpdateBody(BaseModel):
    group_id: str | None = None
    name: str | None = Field(default=None, min_length=1, max_length=100)
    ai_enabled: bool | None = None
    ai_method: Literal["visual", "text"] | None = None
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
    video_ids: list[str] = Field(min_length=1, max_length=500)
    force: bool = False


class SuggestionDecisionBody(BaseModel):
    suggestion_ids: list[str] = Field(min_length=1, max_length=500)
    action: Literal["accept", "reject"]
    replace_single: bool = False


class VideoStateBody(BaseModel):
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
    )


@router.get("/v1/status")
def status(request: Request, app: Annotated[Services, Depends(services)]):
    return {
        "configured": app.auth.is_configured(),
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
        return _set_session(response, app, body.password, body.remember_device)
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
        response.delete_cookie("imagefind_session", path="/", secure=app.settings.cookie_secure, samesite="lax")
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
        response.delete_cookie("imagefind_session", path="/", secure=app.settings.cookie_secure, samesite="lax")
    return {"ok": True, "reauthenticate": True}


@router.get("/v1/sources")
def list_sources(app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]):
    return app.sources.list_sources()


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
):
    try:
        app.sources.get(source_id)
    except KeyError as exc:
        raise HTTPException(404, "数据源不存在") from exc
    job_id = app.jobs.enqueue("scan_source", {"source_id": source_id}, dedupe_key=f"scan:{source_id}")
    return {"job_id": job_id}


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
    favorite: bool | None = None,
    liked: bool | None = None,
    continue_only: bool = False,
    played_only: bool = False,
    series: str | None = None,
    collection_id: str | None = None,
    source_mode: Literal["local", "encrypted", "direct", "webdav"] | None = None,
    sort: Literal["updated", "added", "last_played", "collection"] = "updated",
    limit: int = 100,
    offset: int = 0,
):
    args: list[object] = []
    filters: list[str] = ["v.available=1"]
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
    where = f"WHERE {' AND '.join(filters)}" if filters else ""
    ordering = {
        "updated": "v.updated_at DESC",
        "added": "v.created_at DESC",
        "last_played": "vs.last_played_at DESC",
        "collection": "cv.position,cv.added_at,v.id",
    }[sort]
    if sort == "collection" and collection_id is None:
        raise HTTPException(422, "sort=collection 需要 collection_id")
    args.extend([min(max(limit, 1), 500), max(offset, 0)])
    tag_items_by_video: dict[str, list[dict]] = {}
    with app.db.read() as conn:
        rows = conn.execute(
            "SELECT v.id,v.source_id,v.display_name,v.source_key,v.size_bytes,v.modified_at,v.duration_ms,"
            "v.width,v.height,v.codec,v.container,v.status,v.available,v.error,v.created_at,v.updated_at,"
            "v.fingerprint,v.basic_fingerprint,v.visual_model_version,v.ocr_model_version,v.faces_model_version,"
            "s.name AS source_name,"
            "s.kind AS source_kind,s.config_json,vm.title,vm.catalog_code,vm.studio,"
            "coalesce(c.name,vm.series) AS series,c.id AS collection_id,c.name AS collection_name,"
            "cv.position AS collection_position,vm.release_date,"
            "vm.description,(SELECT f.id FROM frames f WHERE f.video_id=v.id ORDER BY f.timestamp_ms LIMIT 1) "
            "AS frame_id,(SELECT string_agg(a.name,'||' ORDER BY a.name) FROM video_actors va "
            "JOIN actors a ON a.id=va.actor_id WHERE va.video_id=v.id) AS actor_names,"
            "(SELECT string_agg(t.name,'||' ORDER BY t.name) FROM video_tags vt "
            "JOIN tags t ON t.id=vt.tag_id WHERE vt.video_id=v.id) AS tag_names,"
            "coalesce(vs.liked,0) AS liked,coalesce(vs.favorited,0) AS favorited,"
            "coalesce(vs.progress_ms,0) AS progress_ms,coalesce(vs.completed,0) AS completed,vs.last_played_at "
            "FROM videos v JOIN sources s ON s.id=v.source_id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            "LEFT JOIN collection_videos cv ON cv.video_id=v.id LEFT JOIN collections c ON c.id=cv.collection_id "
            "LEFT JOIN video_state vs ON vs.video_id=v.id "
            f"{where} ORDER BY {ordering} LIMIT ? OFFSET ?",
            args,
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
        config = json.loads(item.pop("config_json"))
        item["title"] = item["title"] or item["display_name"]
        actor_names = item.pop("actor_names")
        tag_names = item.pop("tag_names")
        item["actors"] = actor_names.split("||") if actor_names else []
        item["tags"] = tag_names.split("||") if tag_names else []
        item["tag_items"] = tag_items_by_video.get(item["id"], [])
        frame_id = item.pop("frame_id")
        item["thumbnail_url"] = f"/api/v1/frames/{frame_id}/thumbnail" if frame_id else None
        item["playback_url"] = f"/api/v1/videos/{item['id']}/stream"
        item["download_url"] = f"/api/v1/videos/{item['id']}/download"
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


COLLECTION_SELECT = (
    "SELECT c.id,c.name,c.description,c.cover_video_id,c.created_at,c.updated_at,"
    "count(cv.video_id) AS video_count,coalesce(sum(CASE WHEN v.available=1 THEN v.duration_ms ELSE 0 END),0) "
    "AS duration_ms,(SELECT f.id FROM frames f WHERE f.video_id=coalesce(c.cover_video_id,"
    "(SELECT ordered.video_id FROM collection_videos ordered WHERE ordered.collection_id=c.id "
    "ORDER BY ordered.position,ordered.added_at LIMIT 1)) ORDER BY f.timestamp_ms LIMIT 1) AS frame_id "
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
        "thumbnail_url": f"/api/v1/frames/{row['frame_id']}/thumbnail" if row["frame_id"] else None,
        "created_at": row["created_at"],
        "updated_at": row["updated_at"],
    }


def _read_collection(conn: sqlite3.Connection, collection_id: str) -> sqlite3.Row | None:
    return conn.execute(
        COLLECTION_SELECT + "WHERE c.id=? GROUP BY c.id",
        (collection_id,),
    ).fetchone()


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
            "SELECT count(*) AS video_count,max(updated_at) AS updated_at FROM videos WHERE available=1"
        ).fetchone()
        unorganized_count = int(
            conn.execute(
                "SELECT count(*) AS total FROM videos v LEFT JOIN video_metadata vm ON vm.video_id=v.id "
                "WHERE v.available=1 AND NOT (vm.video_id IS NOT NULL "
                "OR EXISTS(SELECT 1 FROM video_tags vt WHERE vt.video_id=v.id) "
                "OR EXISTS(SELECT 1 FROM video_actors va WHERE va.video_id=v.id))"
            ).fetchone()["total"]
        )
        tag_rows = conn.execute(
            "SELECT t.id,t.name,t.group_id,g.name AS group_name,g.sort_order,"
            "count(DISTINCT vt.video_id) AS video_count "
            "FROM tags t JOIN tag_groups g ON g.id=t.group_id "
            "JOIN video_tags vt ON vt.tag_id=t.id JOIN videos v ON v.id=vt.video_id "
            "WHERE v.available=1 GROUP BY t.id,t.name,t.group_id,g.name,g.sort_order "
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
):
    name = body.name.strip()
    if not name:
        raise HTTPException(400, "合集名称不能为空")
    try:
        with app.db.transaction() as conn:
            if collection_by_name(conn, name):
                raise HTTPException(409, "已存在同名合集")
            collection_id = create_collection(conn, name, body.description)
            if body.video_ids:
                assign_videos(conn, collection_id, body.video_ids)
            row = _read_collection(conn, collection_id)
    except KeyError as exc:
        raise HTTPException(404, {"message": "部分视频不存在", "video_ids": exc.args[0]}) from exc
    assert row is not None
    return _collection_payload(row)


@router.get("/v1/collections/{collection_id}")
def get_collection(
    collection_id: str,
    app: Annotated[Services, Depends(services)],
    auth: Annotated[dict, Depends(require_auth)],
):
    with app.db.read() as conn:
        row = _read_collection(conn, collection_id)
        items = collection_tree(conn, collection_id) if row else []
        item_metadata = video_item_metadata(conn, collection_id) if row else {}
    if not row:
        raise HTTPException(404, "合集不存在")
    result = _collection_payload(row)
    result["videos"] = videos(
        app,
        auth,
        collection_id=collection_id,
        sort="collection",
        limit=500,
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


@router.post("/v1/collections/{collection_id}/videos")
def add_collection_videos(
    collection_id: str,
    body: CollectionVideosBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        with app.db.transaction() as conn:
            updated = assign_videos(conn, collection_id, body.video_ids, body.position, body.parent_id)
    except LookupError as exc:
        raise HTTPException(404, "合集不存在") from exc
    except KeyError as exc:
        raise HTTPException(404, {"message": "部分视频不存在", "video_ids": exc.args[0]}) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"collection_id": collection_id, "updated": updated}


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
        assign_videos(conn, None, [video_id])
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


@router.get("/v1/jobs")
async def jobs(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 100,
    page: int | None = None,
    page_size: int = 10,
    lane: Literal["ai", "transfer", "download", "scan"] | None = None,
    status: Literal["queued", "running", "completed", "failed", "cancelled"] | None = None,
):
    if page is not None:
        if page < 1 or page_size < 1 or page_size > 50:
            raise HTTPException(422, "page 必须大于 0，page_size 必须在 1–50 之间")
        return await _background_api(app.jobs.paginate, page, page_size, lane=lane, status=status)
    return await _background_api(app.jobs.list, limit, lane=lane, status=status)


@router.post("/v1/jobs/retry-failed", status_code=202)
async def retry_failed_jobs(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    lane: Literal["ai", "transfer", "download", "scan"] | None = None,
):
    return await _background_api(app.jobs.retry_failed, lane=lane)


@router.post("/v1/jobs/{job_id}/retry", status_code=202)
def retry_job(
    job_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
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
        app.jobs.request_cancel(job_id)
    except KeyError as exc:
        raise HTTPException(404, "后台任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(409, str(exc)) from exc
    return {"job_id": job_id, "cancel_requested": True}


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
    with path.open("wb") as output:
        while chunk := await file.read(1024 * 1024):
            total += len(chunk)
            if total > app.settings.max_upload_mb * 1024 * 1024:
                path.unlink(missing_ok=True)
                raise HTTPException(413, "图片过大")
            output.write(chunk)
    try:
        from PIL import Image

        with Image.open(path) as image:
            image.verify()
    except Exception as exc:
        path.unlink(missing_ok=True)
        raise HTTPException(400, "图片文件无效") from exc
    expires = datetime.now(UTC) + timedelta(hours=1)
    with app.db.transaction() as conn:
        conn.execute(
            "INSERT INTO query_images(id,path,content_type,expires_at,created_at) VALUES(?,?,?,?,?)",
            (image_id, str(path), file.content_type, expires.isoformat(), utcnow()),
        )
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


@router.post("/v1/search")
async def search(
    body: SearchBody, app: Annotated[Services, Depends(services)], _: Annotated[dict, Depends(require_auth)]
):
    rebuild = app.db.setting("audio_rebuild", {})
    if isinstance(rebuild, dict) and rebuild.get("status") in {"running", "failed"}:
        if rebuild.get("status") == "running":
            with app.db.read() as conn:
                remaining = int(
                    conn.execute(
                        "SELECT count(*) FROM videos WHERE available=1 AND audio_index_revision<?",
                        (SPEECH_INDEX_REVISION,),
                    ).fetchone()[0]
                )
                active = int(
                    conn.execute(
                        "SELECT count(*) FROM jobs WHERE kind='transcribe_audio' AND status IN ('queued','running')"
                    ).fetchone()[0]
                )
                failed = int(
                    conn.execute(
                        "SELECT count(*) FROM jobs WHERE kind='transcribe_audio' AND status='failed' AND finished_at>=?",  # noqa: E501
                        (rebuild.get("started_at") or "",),
                    ).fetchone()[0]
                )
            if active == 0:
                status = "completed" if remaining == 0 else "failed"
                rebuild = {
                    **rebuild,
                    "status": status,
                    "remaining": remaining,
                    "failed_jobs": failed,
                    "finished_at": utcnow(),
                }
                app.db.set_setting("audio_rebuild", rebuild)
        if rebuild.get("status") == "completed":
            rebuild = {}
        else:
            requested = set(body.recognition_types or [])
            if "audio" in requested:
                message = (
                    "音频索引全库重建存在失败任务，修复前音频搜索保持暂停"
                    if rebuild.get("status") == "failed"
                    else "音频索引正在全库重建，音频搜索暂时不可用"
                )
                raise HTTPException(409, message)
            if body.recognition_types is None:
                body.recognition_types = ["visual", "ocr", "person", "subtitle", "metadata"]
    image_path = None
    if body.image_id:
        if not app.embeddings.status()["visual_ready"]:
            raise HTTPException(409, "以图搜图需要画面语义模型，请先在设置中安装模型包")
        with app.db.read() as conn:
            row = conn.execute(
                "SELECT path FROM query_images WHERE id=? AND expires_at>?", (body.image_id, utcnow())
            ).fetchone()
        if not row:
            raise HTTPException(400, "查询图片不存在或已过期")
        image_path = Path(row["path"])
    try:
        kwargs = {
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
        compact = "".join(character for character in str(body.text or "").strip() if character.isalnum())
        cjk = sum("\u3400" <= character <= "\u9fff" for character in compact)
        if compact and ((cjk == len(compact) and cjk < 2) or (cjk == 0 and len(compact) < 3)):
            result["query_notice"] = (
                "关键词过短，仅进行精确人物、标签和标题匹配；搜索语音/OCR 至少输入 2 个汉字或 3 个拉丁字符。"
            )
        return result
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except ModelUnavailable as exc:
        raise HTTPException(409, "以图搜图需要画面语义模型，请先在设置中安装模型包") from exc


def _audio_job_for_video(conn, video_id: str):
    return conn.execute(
        "SELECT j.id,j.status,j.progress,j.message,j.error,j.created_at,j.started_at,j.finished_at "
        "FROM jobs j JOIN job_resources r ON r.job_id=j.id "
        "WHERE r.resource_type='video' AND r.resource_id=? AND j.kind='transcribe_audio' "
        "ORDER BY CASE j.status WHEN 'running' THEN 0 WHEN 'queued' THEN 1 ELSE 2 END,j.created_at DESC LIMIT 1",
        (video_id,),
    ).fetchone()


@router.get("/v1/search/coverage")
def search_coverage(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    version = app.models.runnable_component_versions().get("audio")
    with app.db.read() as conn:
        total = int(conn.execute("SELECT count(*) FROM videos WHERE available=1").fetchone()[0])
        indexed = int(
            conn.execute(
                "SELECT count(*) FROM videos WHERE available=1 AND audio_model_version=?",
                (version or "",),
            ).fetchone()[0]
        )
        searchable = int(
            conn.execute(
                "SELECT count(*) FROM videos v WHERE v.available=1 "
                "AND EXISTS(SELECT 1 FROM text_entries e WHERE e.video_id=v.id AND e.kind='audio' "
                "AND coalesce(e.quality_score,1)>=0.55)"
            ).fetchone()[0]
        )
        empty = int(
            conn.execute(
                "SELECT count(*) FROM videos v WHERE v.available=1 AND v.audio_model_version=? "
                "AND NOT EXISTS(SELECT 1 FROM text_entries e WHERE e.video_id=v.id AND e.kind='audio')",
                (version or "",),
            ).fetchone()[0]
        )
        states = {
            row["status"]: int(row["amount"])
            for row in conn.execute(
                "SELECT j.status,count(DISTINCT r.resource_id) AS amount FROM jobs j "
                "JOIN job_resources r ON r.job_id=j.id AND r.resource_type='video' "
                "JOIN videos v ON v.id=r.resource_id AND v.available=1 "
                "WHERE j.kind='transcribe_audio' AND j.status IN ('queued','running') GROUP BY j.status"
            ).fetchall()
        }
        failed = int(
            conn.execute(
                "SELECT count(DISTINCT r.resource_id) FROM jobs j "
                "JOIN job_resources r ON r.job_id=j.id AND r.resource_type='video' "
                "JOIN videos v ON v.id=r.resource_id AND v.available=1 "
                "WHERE j.kind='transcribe_audio' AND j.status='failed' "
                "AND NOT EXISTS(SELECT 1 FROM jobs active JOIN job_resources ar ON ar.job_id=active.id "
                "WHERE ar.resource_type='video' AND ar.resource_id=r.resource_id "
                "AND active.kind='transcribe_audio' AND active.status IN ('queued','running')) "
                "AND coalesce(v.audio_model_version,'')<>?",
                (version or "",),
            ).fetchone()[0]
        )
        low_quality = int(
            conn.execute(
                "SELECT count(*) FROM videos WHERE available=1 AND audio_index_revision<? "
                "AND (audio_rejected_segments>0 OR audio_quality_score<0.55)",
                (SPEECH_INDEX_REVISION,),
            ).fetchone()[0]
        )
    return {
        "available": bool(version),
        "model_version": version,
        "total": total,
        "indexed": indexed,
        "searchable": searchable,
        "empty": empty,
        "queued": states.get("queued", 0),
        "running": states.get("running", 0),
        "failed": failed,
        "low_quality": low_quality,
        "pending": max(0, total - indexed - states.get("queued", 0) - states.get("running", 0) - failed),
        "percent": round(searchable / total * 100, 1) if total else 100.0,
        "current_model_percent": round(indexed / total * 100, 1) if total else 100.0,
    }


@router.get("/v1/speech/config")
def speech_config(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    return {
        "language_policy": app.settings.audio_language_policy,
        "quality_profile": app.settings.audio_quality_profile,
        "model_variant": app.settings.audio_model_variant,
        "index_revision": SPEECH_INDEX_REVISION,
    }


@router.patch("/v1/speech/config")
def update_speech_config(
    body: SpeechConfigBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if body.language_policy is not None:
        app.settings.audio_language_policy = body.language_policy
    if body.quality_profile is not None:
        app.settings.audio_quality_profile = body.quality_profile
    variant_changed = body.model_variant is not None and body.model_variant != app.settings.audio_model_variant
    if variant_changed:
        try:
            app.models.set_audio_variant(body.model_variant)
        except ValueError as exc:
            raise HTTPException(409, str(exc)) from exc
        except ModelUnavailable as exc:
            raise HTTPException(409, str(exc)) from exc
        except SpeechStageError as exc:
            detail = " ".join(str(exc).split())[:500]
            stage = f"{exc.stage} · " if exc.stage else ""
            raise HTTPException(409, f"音频模型 GPU 验证失败：{stage}{detail}") from exc
        except TimeoutError as exc:
            raise HTTPException(409, f"音频模型 GPU 验证超时：{' '.join(str(exc).split())[:500]}") from exc
        except Exception as exc:
            raise HTTPException(409, f"音频模型 GPU 验证失败：{type(exc).__name__}") from exc
    value = {
        "language_policy": app.settings.audio_language_policy,
        "quality_profile": app.settings.audio_quality_profile,
        "model_variant": app.settings.audio_model_variant,
        "index_revision": SPEECH_INDEX_REVISION,
    }
    app.db.set_setting("speech_config", value)
    if variant_changed:
        app.reconcile_ai()
    return value


@router.post("/v1/speech/reconcile", status_code=202)
def reconcile_speech_quality(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    result = app.reconcile_audio_quality()
    queued = app.reconcile_ai()
    return {**result, "queued": len(queued)}


@router.post("/v1/speech/rebuild", status_code=202)
def rebuild_all_speech(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    if not app.models.runnable_component_versions().get("audio"):
        raise HTTPException(409, "Small 音频模型尚未安装")
    if app.settings.audio_model_variant != "small":
        try:
            app.models.set_audio_variant("small")
        except (ValueError, ModelUnavailable, SpeechStageError) as exc:
            raise HTTPException(409, str(exc)) from exc
    cancelled = app.jobs.cancel_by_kind("transcribe_audio")
    with app.db.transaction() as conn:
        total = int(conn.execute("SELECT count(*) FROM videos WHERE available=1").fetchone()[0])
        conn.execute("UPDATE videos SET audio_model_version=NULL,audio_index_revision=0 WHERE available=1")
    state = {
        "status": "running",
        "model_variant": "small",
        "index_revision": SPEECH_INDEX_REVISION,
        "total": total,
        "started_at": utcnow(),
    }
    app.db.set_setting("audio_rebuild", state)
    queued = app.reconcile_ai()
    return {**state, "cancelled": len(cancelled), "queued": len(queued)}


@router.get("/v1/speech/rebuild")
def speech_rebuild_status(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    state = app.db.setting("audio_rebuild", {"status": "idle"})
    if not isinstance(state, dict) or state.get("status") != "running":
        return state
    with app.db.read() as conn:
        completed = int(
            conn.execute(
                "SELECT count(*) FROM videos WHERE available=1 AND audio_index_revision>=?",
                (SPEECH_INDEX_REVISION,),
            ).fetchone()[0]
        )
        remaining = int(
            conn.execute(
                "SELECT count(*) FROM videos WHERE available=1 AND audio_index_revision<?",
                (SPEECH_INDEX_REVISION,),
            ).fetchone()[0]
        )
        active = int(
            conn.execute(
                "SELECT count(*) FROM jobs WHERE kind='transcribe_audio' AND status IN ('queued','running')"
            ).fetchone()[0]
        )
    state = {**state, "completed": completed, "remaining": remaining, "active_jobs": active}
    if remaining == 0 and active == 0:
        state = {**state, "status": "completed", "finished_at": utcnow()}
        app.db.set_setting("audio_rebuild", state)
    return state


@router.get("/v1/videos/{video_id}/transcript")
def video_transcript(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    page: int = 1,
    page_size: int = 50,
):
    page = max(1, page)
    page_size = min(100, max(1, page_size))
    version = app.models.runnable_component_versions().get("audio")
    with app.db.read() as conn:
        video = conn.execute(
            "SELECT id,audio_model_version,audio_detected_language,audio_quality_score,"
            "audio_rejected_segments,audio_quality_flags_json,audio_index_revision "
            "FROM videos WHERE id=? AND available=1",
            (video_id,),
        ).fetchone()
        if not video:
            raise HTTPException(404, "视频不存在")
        total = int(
            conn.execute(
                "SELECT count(*) FROM text_entries WHERE video_id=? AND kind='audio' "
                "AND coalesce(quality_score,1)>=0.55",
                (video_id,),
            ).fetchone()[0]
        )
        rows = conn.execute(
            "SELECT id,start_ms,end_ms,raw_text,language,quality_score FROM text_entries "
            "WHERE video_id=? AND kind='audio' AND coalesce(quality_score,1)>=0.55 "
            "ORDER BY start_ms,id LIMIT ? OFFSET ?",
            (video_id, page_size, (page - 1) * page_size),
        ).fetchall()
        job = _audio_job_for_video(conn, video_id)
    current = bool(version and video["audio_model_version"] == version)
    try:
        quality_flags = json.loads(video["audio_quality_flags_json"] or "[]")
        if not isinstance(quality_flags, list):
            quality_flags = []
    except (TypeError, json.JSONDecodeError):
        quality_flags = []
    quality_state = transcript_quality_state(
        video["audio_quality_score"],
        total,
        int(video["audio_rejected_segments"] or 0),
        quality_flags,
    )
    repeated_phrases = []
    for flag in quality_flags:
        if not isinstance(flag, str) or not flag.startswith("repeated_phrase:"):
            continue
        try:
            phrase, count = flag.removeprefix("repeated_phrase:").rsplit(":", 1)
            repeated_phrases.append({"text": phrase, "count": int(count)})
        except (TypeError, ValueError):
            continue
    if job and job["status"] in {"queued", "running"}:
        status = job["status"]
    elif current:
        status = quality_state
    elif job and job["status"] == "failed":
        status = "failed"
    elif not version:
        status = "unavailable"
    else:
        status = "pending"
    return {
        "status": status,
        "model_version": version,
        "indexed_version": video["audio_model_version"],
        "detected_language": video["audio_detected_language"],
        "quality_score": video["audio_quality_score"],
        "quality_state": quality_state
        if int(video["audio_index_revision"] or 0) >= SPEECH_INDEX_REVISION
        else "legacy",
        "rejected_segments": int(video["audio_rejected_segments"] or 0),
        "quality_flags": quality_flags,
        "aggregate_risk": quality_state == "low_quality",
        "repeated_phrases": repeated_phrases,
        "quality_score_semantics": "rule_check",
        "items": [dict(row) for row in rows],
        "page": page,
        "page_size": page_size,
        "total": total,
        "pages": max(1, (total + page_size - 1) // page_size),
        "job": dict(job) if job else None,
    }


@router.post("/v1/videos/{video_id}/transcript/reindex", status_code=202)
def reindex_video_transcript(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    body: TranscriptReindexBody | None = None,
):
    if not app.models.runnable_component_versions().get("audio"):
        raise HTTPException(409, "音频识别模型尚未安装")
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM videos WHERE id=? AND available=1", (video_id,)).fetchone():
            raise HTTPException(404, "视频不存在")
    payload = {"video_id": video_id}
    if body and body.language and body.language != "auto":
        payload["language"] = body.language
    job_id = app.jobs.enqueue("transcribe_audio", payload, dedupe_key=f"audio:{video_id}", priority=0)
    with app.db.read() as conn:
        row = conn.execute("SELECT status FROM jobs WHERE id=?", (job_id,)).fetchone()
    return {"job_id": job_id, "status": row["status"] if row else "queued"}


@router.get("/v1/frames/{frame_id}/thumbnail")
def thumbnail(
    frame_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_media_auth)],
):
    with app.db.read() as conn:
        row = conn.execute("SELECT thumbnail_path FROM frames WHERE id=?", (frame_id,)).fetchone()
    if not row or not Path(row["thumbnail_path"]).is_file():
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
            raise HTTPException(416, "无效的 Range") from exc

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


@router.get("/v1/videos/{video_id}/download")
async def download_video(
    video_id: str,
    request: Request,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_media_auth)],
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
        return await _remote_response(request, app, video_id, download_name=row["display_name"])
    path = Path(row["location"])
    if not path.is_file():
        raise HTTPException(404, "视频文件不存在")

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


@router.post("/v1/videos/{video_id}/preview")
def prepare_preview(
    video_id: str,
    body: PreviewBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        cache_key = app.preview.prepare(video_id, body.start_ms)
    except KeyError as exc:
        raise HTTPException(404, "视频不存在") from exc
    except RuntimeError as exc:
        raise HTTPException(422, str(exc)) from exc
    return {"playlist_url": f"/api/v1/previews/{cache_key}/index.m3u8"}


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
    path = (app.settings.preview_dir / cache_key / filename).resolve()
    root = app.settings.preview_dir.resolve()
    if root not in path.parents or not path.is_file():
        raise HTTPException(404)
    content = path.read_bytes()
    if filename.endswith(".m3u8") and principal.get("kind") == "gateway-media" and media_token:
        # Query parameters on a playlist URL are not inherited by its relative
        # segment requests. Keep every HLS segment within the same scoped token.
        suffix = f"media_token={quote(media_token, safe='')}"
        text = content.decode("utf-8")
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


@router.post("/v1/uploads", status_code=201)
def create_upload(
    body: UploadCreateBody,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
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
            content_sha256=body.sha256,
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
        data = await request.body()
        expected = await asyncio.to_thread(app.uploads.expected_chunk_size, upload_id, index)
        declared_length = request.headers.get("content-length")
        if declared_length is not None and int(declared_length) != expected:
            raise ValueError(f"分块大小错误，应为 {expected} 字节")
        if len(data) != expected:
            raise ValueError(f"分块大小错误，应为 {expected} 字节")
        return await asyncio.to_thread(app.uploads.receive_chunk, upload_id, index, data, x_chunk_sha256)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/uploads/{upload_id}/complete")
def complete_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        return app.uploads.complete(upload_id)
    except KeyError as exc:
        raise HTTPException(404, "上传任务不存在") from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.delete("/v1/uploads/{upload_id}", status_code=204)
def cancel_upload(
    upload_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    try:
        app.uploads.cancel(upload_id)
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
                app.uploads.cancel(upload_id)
            else:
                app.uploads.retry(upload_id)
            results.append({"id": upload_id, "ok": True})
        except (KeyError, ValueError) as exc:
            results.append({"id": upload_id, "ok": False, "error": str(exc) or "上传任务不存在"})
    return {"results": results}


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
        return app.downloads.create(body.url, body.source_id, body.relative_path)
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
):
    try:
        if not app.downloads.runtime()["available"]:
            raise Aria2Unavailable("未找到系统 aria2c，请先在飞牛中安装 aria2")
        content = await file.read(100 * 1024**2 + 1)
        return await asyncio.to_thread(
            app.downloads.create_torrent,
            content,
            file.filename or "download.torrent",
            source_id,
            relative_path,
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
    video = conn.execute("SELECT duration_ms FROM videos WHERE id=?", (video_id,)).fetchone()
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
):
    marker_id = str(uuid.uuid4())
    title = (body.title or "").strip() or None
    now = utcnow()
    try:
        with app.db.transaction() as conn:
            _validate_marker_position(conn, video_id, body.position_ms)
            conn.execute(
                "INSERT INTO video_markers(id,video_id,position_ms,title,created_at,updated_at) VALUES(?,?,?,?,?,?)",
                (marker_id, video_id, body.position_ms, title, now, now),
            )
            row = conn.execute("SELECT * FROM video_markers WHERE id=?", (marker_id,)).fetchone()
    except sqlite3.IntegrityError as exc:
        raise HTTPException(409, "该时间点已经存在") from exc
    assert row is not None
    return _marker_payload(row)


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


@router.delete("/v1/videos/{video_id}")
def delete_video(
    video_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    delete_source: bool = True,
):
    try:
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
    values = body.model_dump()
    actor_names = list(dict.fromkeys(name.strip() for name in values.pop("actors") if name.strip()))
    tag_names = list(dict.fromkeys(name.strip() for name in values.pop("tags") if name.strip()))
    tag_ids = values.pop("tag_ids")
    if tag_ids is not None and tag_names:
        raise HTTPException(400, "tag_ids 与旧版 tags 名称不能同时提交")
    for key, value in list(values.items()):
        values[key] = value.strip() or None if isinstance(value, str) else value
    with app.db.transaction() as conn:
        if not conn.execute("SELECT 1 FROM videos WHERE id=?", (video_id,)).fetchone():
            raise HTTPException(404, "视频不存在")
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
        collection_id = get_or_create_collection(conn, values["series"]) if values["series"] else None
        assign_videos(conn, collection_id, [video_id])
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
        conn.execute("DELETE FROM video_tags WHERE video_id=?", (video_id,))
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
                "match_terms_json,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?)",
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
):
    try:
        job_id = app.tag_suggestions.enqueue(body.video_ids, force=body.force)
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    return {"job_id": job_id}


@router.get("/v1/tag-suggestions")
def list_tag_suggestions(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    status: Literal["pending", "accepted", "rejected", "all"] = "pending",
    limit: int = 200,
):
    args: list[object] = []
    where = ""
    if status != "all":
        where = "WHERE s.status=?"
        args.append(status)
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
            f"SELECT s.id,s.video_id,s.tag_id,t.group_id,g.selection_mode FROM tag_suggestions s "
            f"JOIN tags t ON t.id=s.tag_id JOIN tag_groups g ON g.id=t.group_id "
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
    with app.db.transaction() as conn:
        video = conn.execute("SELECT duration_ms FROM videos WHERE id=?", (video_id,)).fetchone()
        if not video:
            raise HTTPException(404, "视频不存在")
        current = conn.execute("SELECT * FROM video_state WHERE video_id=?", (video_id,)).fetchone()
        state = {
            "liked": bool(current["liked"]) if current else False,
            "favorited": bool(current["favorited"]) if current else False,
            "progress_ms": current["progress_ms"] if current else 0,
            "completed": bool(current["completed"]) if current else False,
            "last_played_at": current["last_played_at"] if current else None,
        }
        state.update(values)
        if "progress_ms" in values:
            duration = video["duration_ms"] or values["progress_ms"]
            state["progress_ms"] = min(values["progress_ms"], max(duration, 0))
            state["last_played_at"] = utcnow()
            if "completed" not in values and duration:
                state["completed"] = state["progress_ms"] >= duration * 0.9
        now = utcnow()
        conn.execute(
            "INSERT INTO video_state(video_id,liked,favorited,progress_ms,completed,last_played_at,updated_at) "
            "VALUES(?,?,?,?,?,?,?) ON CONFLICT(video_id) DO UPDATE SET liked=excluded.liked,"
            "favorited=excluded.favorited,progress_ms=excluded.progress_ms,completed=excluded.completed,"
            "last_played_at=excluded.last_played_at,updated_at=excluded.updated_at",
            (
                video_id,
                int(state["liked"]),
                int(state["favorited"]),
                state["progress_ms"],
                int(state["completed"]),
                state["last_played_at"],
                now,
            ),
        )
    return {**state, "video_id": video_id}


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
                f"UPDATE video_state SET favorited=0,updated_at=? WHERE video_id IN ({placeholders})",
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
            "SELECT id,kind,status,progress,message,error,created_at,finished_at FROM jobs "
            "ORDER BY created_at DESC LIMIT ?",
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


@router.get("/v1/people/{person_id}/faces")
def person_faces(
    person_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    limit: int = 200,
):
    with app.db.read() as conn:
        if not conn.execute("SELECT 1 FROM people WHERE id=?", (person_id,)).fetchone():
            raise HTTPException(404, "人物不存在")
        rows = conn.execute(
            "SELECT f.id,f.frame_id,f.video_id,f.bbox_json,f.confidence,fr.timestamp_ms,"
            "coalesce(vm.title,v.display_name) AS video_title FROM faces f JOIN frames fr ON fr.id=f.frame_id "
            "JOIN videos v ON v.id=f.video_id LEFT JOIN video_metadata vm ON vm.video_id=v.id "
            "WHERE f.person_id=? ORDER BY f.confidence DESC LIMIT ?",
            (person_id, min(max(limit, 1), 500)),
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
    sources = [item for item in body.source_ids if item != target_id]
    with app.db.transaction() as conn:
        if not conn.execute("SELECT 1 FROM people WHERE id=?", (target_id,)).fetchone():
            raise HTTPException(404, "目标人物不存在")
        for source_id in sources:
            conn.execute("UPDATE faces SET person_id=? WHERE person_id=?", (target_id, source_id))
            conn.execute("DELETE FROM people WHERE id=?", (source_id,))
        count = conn.execute("SELECT count(*) AS c FROM faces WHERE person_id=?", (target_id,)).fetchone()["c"]
        conn.execute("UPDATE people SET face_count=?,updated_at=? WHERE id=?", (count, utcnow(), target_id))
    return {"ok": True, "face_count": count}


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
        for pid in (person_id, new_id):
            count = conn.execute("SELECT count(*) AS c FROM faces WHERE person_id=?", (pid,)).fetchone()["c"]
            conn.execute("UPDATE people SET face_count=?,updated_at=? WHERE id=?", (count, now, pid))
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
    token_id, token = app.auth.create_api_token(body.name, body.scopes)
    return {"id": token_id, "token": token, "scopes": body.scopes}


@router.delete("/v1/tokens/{token_id}", status_code=204)
def revoke_token(
    token_id: str,
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
):
    app.auth.revoke_api_token(token_id)


@router.get("/v1/storage/usage")
def storage_usage(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    refresh: bool = False,
):
    try:
        return app.storage_usage.usage(refresh=refresh)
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
    status["gpu"] = app.accelerator.hardware_metrics()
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
    values = body.model_dump(exclude={"manual_pause", "profile", "ai_gpu_mode"}, exclude_none=True)
    try:
        if values:
            app.resources.configure(values)
        if body.profile is not None:
            app.resources.set_profile(body.profile)
        if body.ai_gpu_mode is not None:
            app.resources.set_gpu_mode(body.ai_gpu_mode)
            app.accelerator.reset_gpu_profile()
            # The isolated visual worker owns a copy of Settings. Reap it so
            # the next request starts with the newly selected streams/batch.
            app.inference.close()
        if body.manual_pause is not None:
            app.resources.set_manual_pause(body.manual_pause)
        status = app.resources.status()
        status["ai_gpu_profile"] = app.accelerator.gpu_profile()
        return {
            **status,
            "remote_cache": app.remote_cache.status(),
            "rclone": app.sources.rclone.status(),
        }
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc


@router.post("/v1/system/resources/cache/cleanup")
def cleanup_remote_cache(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    body: CacheCleanupBody | None = None,
):
    targets = set(body.targets if body is not None else ["remote_media"])
    results: dict[str, dict[str, int]] = {}
    if "remote_media" in targets:
        results["remote_media"] = app.remote_cache.cleanup(force=True)
    if "rclone_vfs" in targets:
        results["rclone_vfs"] = app.sources.rclone.cleanup_vfs_cache()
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
    }


@router.get("/v1/models")
def model_status(
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    summary: bool = True,
):
    return app.models.status(summary=summary)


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
    component: Literal["visual", "ocr", "faces", "audio", "all"],
    app: Annotated[Services, Depends(services)],
    _: Annotated[dict, Depends(require_auth)],
    variant: Literal["small", "medium"] | None = None,
):
    with app.db.read() as conn:
        active = conn.execute(
            "SELECT id FROM jobs WHERE kind='install_models' AND status IN ('queued','running') LIMIT 1"
        ).fetchone()
    if active:
        raise HTTPException(409, "模型正在安装，暂时不能删除")
    try:
        if variant and component != "audio":
            raise HTTPException(400, "模型变体只适用于音频模型")
        if component == "audio" and variant:
            return app.models.uninstall_audio_variant(variant)
        cancelled_audio_jobs = app.jobs.cancel_by_kind("transcribe_audio") if component in {"audio", "all"} else []
        result = app.models.uninstall(component)
        result["cancelled_audio_jobs"] = len(cancelled_audio_jobs)
        return result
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
    if body.variant and body.component != "audio":
        raise HTTPException(400, "模型变体只适用于音频模型")
    if body.component != "all" and (body.url or body.sha256):
        raise HTTPException(400, "自定义地址或校验值只支持完整模型包安装")
    custom_bundle = bool(body.url or app.settings.model_bundle_url)
    if body.component == "all" and custom_bundle:
        cancelled_audio_jobs = app.jobs.cancel_by_kind("transcribe_audio")
        job_id = app.jobs.enqueue("install_models", body.model_dump(), dedupe_key="install-models")
        return {"job_id": job_id, "job_ids": {"all": job_id}, "cancelled_audio_jobs": len(cancelled_audio_jobs)}

    status = app.models.status()
    ready = {
        "visual": bool(status["visual_ready"]),
        "ocr": bool(status["ocr_ready"]),
        "faces": bool(status["faces_ready"]),
        "audio": bool(status["audio_ready"]),
    }
    operational = status.get("operational_components") or {}
    health = status.get("component_health") or {}
    components = list(("visual", "ocr", "faces", "audio")) if body.component == "all" else [body.component]
    cancelled_audio_jobs = (
        app.jobs.cancel_by_kind("transcribe_audio")
        if "audio" in components and (body.variant is None or body.variant == app.settings.audio_model_variant)
        else []
    )
    job_ids = {}
    for component in components:
        if component == "audio" and body.variant:
            variant_status = (status.get("audio_variants") or {}).get(body.variant) or {}
            if variant_status.get("installed"):
                continue
            job_ids[f"audio:{body.variant}"] = app.jobs.enqueue(
                "install_models",
                {"component": "audio", "variant": body.variant},
                dedupe_key=f"install-model:audio:{body.variant}",
            )
            continue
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
        "cancelled_audio_jobs": len(cancelled_audio_jobs),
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
    downloads = app.settings.data_dir / "downloads"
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
        cancelled_audio_jobs = app.jobs.cancel_by_kind("transcribe_audio")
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
            "cancelled_audio_jobs": len(cancelled_audio_jobs),
        }
    except Exception:
        path.unlink(missing_ok=True)
        final_path.unlink(missing_ok=True)
        raise
