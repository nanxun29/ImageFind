"""Authenticated metadata APIs. These endpoints never receive video bytes."""

import hashlib
from pathlib import Path
from typing import Annotated

import httpx
from fastapi import APIRouter, Depends, HTTPException, Response
from fastapi.responses import JSONResponse
from pydantic import BaseModel, ConfigDict, Field

from .api import require_auth, services
from .container import Services
from .direct_transfers import BindingVerificationError, DirectTransferConflict, DirectTransfers, RegistrationPending

router = APIRouter(prefix="/api/v1/direct-transfers", dependencies=[Depends(require_auth)])


class Body(BaseModel):
    model_config = ConfigDict(extra="forbid")


class BindBody(Body):
    source_id: str = Field(min_length=1, max_length=128)
    cloud_root_id: str = Field(min_length=1, max_length=512)
    cloud_account: str = Field(min_length=1, max_length=256)


class PrepareBody(Body):
    client_id: str = Field(min_length=16, max_length=128)
    binding_id: str = Field(min_length=1, max_length=128)
    source_id: str = Field(min_length=1, max_length=128)
    directory: str = Field(default="", max_length=2048)
    collection_id: str | None = None
    collection_parent_id: str | None = None
    filename: str = Field(min_length=1, max_length=500)
    plaintext_sha256: str = Field(pattern=r"^[a-fA-F0-9]{64}$")
    plaintext_size: int = Field(gt=0, le=500 * 1024**3)


class CompleteBody(Body):
    cloud_file_id: str = Field(min_length=1, max_length=512)
    ciphertext_sha256: str = Field(pattern=r"^[a-fA-F0-9]{64}$")


class DirectoryBody(Body):
    source_id: str
    collection_id: str | None = None
    parent_id: str | None = None
    paths: list[str] = Field(max_length=2000)


class DestinationBody(Body):
    collection_id: str | None = None
    parent_id: str | None = None


class PathBody(Body):
    source_id: str = Field(min_length=1, max_length=128)
    path: str = Field(min_length=1, max_length=2048)


def call(function, *args, **kwargs):
    try:
        return function(*args, **kwargs)
    except KeyError as exc:
        raise HTTPException(404, "数据源、绑定或任务不存在") from exc
    except PermissionError as exc:
        raise HTTPException(403, str(exc)) from exc
    except DirectTransferConflict as exc:
        raise HTTPException(409, str(exc)) from exc
    except ValueError as exc:
        raise HTTPException(400, str(exc)) from exc
    except (OSError, RuntimeError, httpx.HTTPError) as exc:
        raise HTTPException(503, "远端暂不可用，请稍后重试") from exc


def control(app: Annotated[Services, Depends(services)]):
    return app.direct_transfers


Owner = Annotated[dict, Depends(require_auth)]


def owner(identity):
    return "gateway:" + identity["nas_user_id"] if identity.get("nas_user_id") else "admin"


@router.post("/{task_id}/verify-content")
def verify_transfer_content(task_id: str, service: Owner, identity: Annotated[dict, Depends(require_auth)]):
    """Read the current remote plaintext; device assertions cannot authorize source removal."""
    record = service.row(task_id, owner(identity))
    state = service.status(task_id, owner(identity))
    if state.get("organization_status") != "completed" or not state.get("video_id"):
        raise HTTPException(409, "文件尚未完成登记和归属")
    app = service.app
    with app.db.read() as conn:
        row = conn.execute(
            "SELECT v.*,s.kind AS source_kind FROM videos v JOIN sources s ON s.id=v.source_id WHERE v.id=?",
            (state["video_id"],),
        ).fetchone()
    video = dict(row)
    connector = None

    def current():
        nonlocal connector
        if video.get("storage_backend") == "openlist_native" and app.openlist_native:
            item = app.openlist_native.verified_content_item(video["source_id"], video)
            if item is None:
                raise HTTPException(409, "远端对象版本不可验证")
            return item
        if connector is None:
            connector = app.sources.connector(video["source_id"])
        return connector.item(video["source_key"])

    lease = None
    try:
        before = current().fingerprint
        if before != video["fingerprint"]:
            raise HTTPException(409, "远端对象已变化，请重新扫描")
        lease = app.media.acquire_input(video)
        digest = hashlib.sha256()
        size = 0
        value = lease.input
        if value.value.startswith("http://127.0.0.1:"):
            headers = dict(line.split(":", 1) for line in (value.headers or "").splitlines() if ":" in line)
            with httpx.stream(
                "GET", value.value, headers={k: v.strip() for k, v in headers.items()}, timeout=120
            ) as response:
                response.raise_for_status()
                for chunk in response.iter_bytes(1024 * 1024):
                    digest.update(chunk)
                    size += len(chunk)
        else:
            with Path(value.value).open("rb") as stream:
                while chunk := stream.read(1024 * 1024):
                    digest.update(chunk)
                    size += len(chunk)
        if (
            current().fingerprint != before
            or size != record["plaintext_size"]
            or digest.hexdigest() != record["plaintext_sha256"]
        ):
            raise HTTPException(409, "远端完整内容校验失败，原压缩包保留")
        with app.db.transaction() as conn:
            updated = conn.execute(
                "UPDATE videos SET content_sha256=?,content_fingerprint=? WHERE id=? AND fingerprint=?",
                (digest.hexdigest(), before, video["id"], before),
            )
            if updated.rowcount != 1:
                raise HTTPException(409, "媒体版本已变化，原压缩包保留")
        return {"verified": True, "sha256": digest.hexdigest(), "fingerprint": before, "video_id": video["id"]}
    finally:
        if lease:
            lease.close()
        if connector and hasattr(connector, "close"):
            connector.close()


@router.get("/libraries")
def libraries(response: Response, service: Annotated[DirectTransfers, Depends(control)]):
    response.headers["Cache-Control"] = "no-store"
    return {"items": call(service.libraries)}


@router.get("/libraries/{source_id}/crypto")
def crypto(source_id: str, response: Response, service: Annotated[DirectTransfers, Depends(control)]):
    response.headers["Cache-Control"] = "no-store"
    return call(service.config, source_id)


@router.post("/paths")
def path(body: PathBody, service: Annotated[DirectTransfers, Depends(control)]):
    return {"physical_key": call(service.encode, body.source_id, body.path)}


@router.post("/bindings", status_code=201)
def binding(body: BindBody, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.challenge, owner(identity), **body.model_dump())


@router.post("/bindings/{binding_id}/verify")
def verify(binding_id: str, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    try:
        return call(service.verify_binding, binding_id, owner(identity))
    except HTTPException as exc:
        cause = exc.__cause__
        if isinstance(cause, BindingVerificationError):
            return JSONResponse(
                status_code=409,
                content={
                    "detail": str(cause),
                    "code": cause.code,
                    "retryable": cause.retryable,
                },
                headers={"Cache-Control": "no-store"},
            )
        if exc.status_code == 503:
            return JSONResponse(
                status_code=503,
                content={
                    "detail": exc.detail,
                    "code": "remote_unavailable",
                    "retryable": True,
                },
                headers={"Cache-Control": "no-store"},
            )
        raise


@router.post("/prepare")
def prepare(body: PrepareBody, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.prepare, owner(identity), body.model_dump())


@router.get("/catalog/directory")
def catalog_directory(
    service: Annotated[DirectTransfers, Depends(control)],
    source_id: str,
    collection_id: str | None = None,
    parent_id: str | None = None,
    q: str = "",
    offset: int = 0,
    limit: int = 50,
    media_type: str = "video",
):
    from .transfer_catalog import directory

    return call(directory, service, source_id, collection_id, parent_id, q, offset, limit, media_type)


@router.post("/catalog/directories")
def catalog_directories(body: DirectoryBody, service: Annotated[DirectTransfers, Depends(control)]):
    from .transfer_catalog import resolve_directories

    return call(resolve_directories, service, body.model_dump())


@router.get("/catalog/videos/{video_id}")
def catalog_video(video_id: str, source_id: str, service: Annotated[DirectTransfers, Depends(control)]):
    call(service.source, source_id)
    with service.app.db.read() as conn:
        row = conn.execute(
            "SELECT source_key,size_bytes,display_name FROM videos WHERE id=? AND source_id=? AND available=1",
            (video_id, source_id),
        ).fetchone()
    if not row:
        raise HTTPException(404, "视频已不可用，请刷新列表")
    return {"key": row["source_key"], "size": row["size_bytes"], "name": row["display_name"]}


@router.post("/catalog/scan")
def catalog_scan(body: DirectoryBody, service: Annotated[DirectTransfers, Depends(control)]):
    call(service.source, body.source_id)
    return {
        "job_id": service.app.jobs.enqueue(
            "scan_source", {"source_id": body.source_id}, dedupe_key=f"scan:{body.source_id}"
        )
    }


@router.get("/{task_id}")
def status(task_id: str, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.status, task_id, owner(identity))


@router.post("/{task_id}/organize")
def organize(task_id: str, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.ensure_scan, task_id, owner(identity), legacy=True)


@router.post("/{task_id}/heartbeat")
def heartbeat(task_id: str, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.heartbeat, task_id, owner(identity))


@router.patch("/{task_id}/destination")
def destination(
    task_id: str, body: DestinationBody, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]
):
    return call(service.set_destination, task_id, owner(identity), body.model_dump())


@router.post("/{task_id}/complete")
def complete(task_id: str, body: CompleteBody, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    try:
        return call(service.complete, task_id, owner(identity), body.model_dump())
    except HTTPException as exc:
        cause = exc.__cause__
        if isinstance(cause, RegistrationPending):
            return JSONResponse(
                status_code=409,
                content={"detail": str(cause), "code": cause.code, "retryable": True},
                headers={"Cache-Control": "no-store"},
            )
        raise


@router.delete("/{task_id}")
def cancel(task_id: str, identity: Owner, service: Annotated[DirectTransfers, Depends(control)]):
    return call(service.cancel, task_id, owner(identity))
