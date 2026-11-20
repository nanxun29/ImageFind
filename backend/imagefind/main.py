from __future__ import annotations

import argparse
import importlib
import json
import logging
import mimetypes
import os
import re
import socket
import sys
import tempfile
import time
import urllib.error
import urllib.request
from contextlib import asynccontextmanager
from pathlib import Path

from starlette.requests import Request

from . import __version__


def create_app(settings=None):
    from fastapi import FastAPI
    from fastapi.responses import FileResponse, HTMLResponse, Response
    from starlette.concurrency import run_in_threadpool

    from .api import router
    from .config import get_settings
    from .container import Services
    from .diagnostics import ObservabilityMiddleware
    from .direct_transfer_api import router as direct_transfer_router
    from .gateway import GatewayMountMiddleware
    from .request_limits import AuthenticationBodyLimitMiddleware
    from .storage_locations import StorageGateMiddleware
    from .webdav import api_router as webdav_api_router
    from .webdav import router as webdav_router

    settings = settings or get_settings()
    settings.prepare()
    services = Services(settings)

    @asynccontextmanager
    async def lifespan(app: FastAPI):
        await services.start()
        try:
            yield
        finally:
            await services.stop()

    app = FastAPI(
        title="ImageFind API",
        version=__version__,
        description="支持本地、WebDAV 与 AList 加密存储的私有 AI 媒体库",
        lifespan=lifespan,
        docs_url="/api/docs",
        openapi_url="/api/openapi.json",
    )
    app.state.services = services
    app.include_router(router)
    app.include_router(direct_transfer_router)
    app.include_router(webdav_api_router)
    app.include_router(webdav_router)
    default_openapi = app.openapi

    def openapi_with_automation():
        from .automation import SCOPES_BY_ROUTE

        schema = default_openapi()
        schemes = schema.setdefault("components", {}).setdefault("securitySchemes", {})
        schemes.setdefault("AutomationBearer", {"type": "http", "scheme": "bearer"})
        for (method, route), scope in SCOPES_BY_ROUTE.items():
            operation = schema["paths"].get(f"/api{route}", {}).get(method.lower())
            if operation is not None:
                operation["x-automation-scope"] = scope
                operation["security"] = [{"AutomationBearer": []}, {}]
                operation["responses"].setdefault("403", {"description": "令牌缺少此操作所需权限"})
        return schema

    app.openapi = openapi_with_automation
    app.add_middleware(StorageGateMiddleware, gate=services.storage_gate)
    app.add_middleware(AuthenticationBodyLimitMiddleware)
    app.add_middleware(
        GatewayMountMiddleware,
        socket_path=settings.gateway_socket,
        prefix=settings.gateway_prefix,
    )
    app.add_middleware(ObservabilityMiddleware, diagnostics=services.diagnostics)

    frontend = settings.frontend_dir or (Path(__file__).resolve().parents[2] / "frontend" / "dist")
    if frontend.is_dir():
        frontend = frontend.resolve()

        @app.get("/{asset_path:path}", include_in_schema=False)
        async def frontend_asset(asset_path: str, request: Request):
            if asset_path.startswith('__direct_media/'):
                return Response(status_code=410, headers={"Cache-Control": "no-store"})
            candidate = (frontend / asset_path).resolve()
            if frontend not in candidate.parents or not candidate.is_file():
                candidate = frontend / "index.html"
            media_type = mimetypes.guess_type(candidate.name)[0] or "application/octet-stream"
            headers: dict[str, str] = {}
            if candidate.name == "index.html":
                content = await run_in_threadpool(candidate.read_bytes)
                root_path = request.scope.get("root_path", "").rstrip("/")
                app_base = f"{root_path}/" if root_path else "/"
                access_mode = "gateway" if root_path else "direct"
                runtime = (
                    "<script>window.__IMAGEFIND_BASE__="
                    f"{json.dumps(app_base, ensure_ascii=True)};"
                    "document.documentElement.dataset.imagefindAccess="
                    f"{json.dumps(access_mode)};</script>"
                ).encode()
                content = content.replace(b"</head>", runtime + b"</head>", 1)
                headers["Cache-Control"] = "no-store"
                return Response(content=content, media_type=media_type, headers=headers)
            if candidate.parent == frontend / "assets" and re.search(r"-[A-Za-z0-9_-]{8,}\.", candidate.name):
                headers["Cache-Control"] = "public, max-age=31536000, immutable"
            else:
                headers["Cache-Control"] = "no-cache"
            response = FileResponse(candidate, media_type=media_type, headers=headers)
            # FileResponse supplies Last-Modified/ETag; answer conditional requests
            # before opening the file, while preserving Range support.
            stat = await run_in_threadpool(candidate.stat)
            response.set_stat_headers(stat)
            if request.headers.get("if-none-match") == response.headers.get("etag"):
                return Response(status_code=304, headers=dict(response.headers))
            return response
    else:

        @app.get("/", include_in_schema=False)
        async def development_root():
            return HTMLResponse(
                "<h1>ImageFind API 正在运行</h1>"
                "<p>前端尚未构建。开发模式请运行 <code>npm run dev --prefix frontend</code>。</p>"
                "<p><a href='/api/docs'>打开 API 文档</a></p>"
            )

    return app


def _unix_socket(path: Path, mode: int) -> socket.socket:
    path.parent.mkdir(parents=True, exist_ok=True)
    if path.exists() or path.is_socket():
        path.unlink()
    listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        listener.bind(str(path))
        os.chmod(path, mode)
        listener.set_inheritable(True)
        return listener
    except Exception:
        listener.close()
        if path.exists() or path.is_socket():
            path.unlink()
        raise


def _tcp_socket(host: str, port: int) -> socket.socket:
    family = socket.AF_INET6 if ":" in host else socket.AF_INET
    listener = socket.socket(family, socket.SOCK_STREAM)
    try:
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind((host, port))
        listener.set_inheritable(True)
        return listener
    except Exception:
        listener.close()
        raise


def serve(settings) -> None:
    import uvicorn

    listeners: list[socket.socket] = []
    socket_path = settings.gateway_socket
    try:
        # Remote media is deliberately fetched through the authenticated
        # internal proxy. It must remain reachable when fnOS direct access is
        # disabled, without reopening a user-facing TCP port.
        internal_listener = _tcp_socket("127.0.0.1", settings.internal_media_port)
        settings.internal_media_port = int(internal_listener.getsockname()[1])
        listeners.append(internal_listener)
        if socket_path is not None:
            listeners.append(_unix_socket(socket_path, settings.gateway_socket_mode))
        if settings.direct_access or socket_path is None:
            listeners.append(_tcp_socket(settings.host, settings.port))
        if not listeners:
            raise RuntimeError("没有启用 ImageFind 监听入口")
        config = uvicorn.Config(
            create_app(settings),
            log_level="info",
            forwarded_allow_ips=settings.trusted_proxy_ips,
        )
        uvicorn.Server(config).run(sockets=listeners)
    finally:
        for listener in listeners:
            listener.close()
        if socket_path is not None and (socket_path.exists() or socket_path.is_socket()):
            socket_path.unlink()


def provision_admin_password(password: str, *, replace: bool, settings=None) -> None:
    from .config import get_settings
    from .database import Database
    from .security import AuthService

    settings = settings or get_settings()
    settings.prepare()
    db = Database(settings.database_path)
    db.initialize()
    AuthService(db, settings.session_days).set_password(password, replace=replace)


def enroll_postgres(token: str | None = None, *, settings=None, force: bool = False) -> None:
    from .config import get_settings

    settings = settings or get_settings()
    settings.prepare()
    conf_path = settings.postgres_conf_path
    seed_path = settings.postgres_enrollment_seed_path
    if conf_path.exists() and not force:
        return
    if token is None and seed_path.exists():
        token = seed_path.read_text(encoding="utf-8").strip()
    token = (token or "").strip()
    if "\n" in token or len(token) < 20 or len(token) > 256:
        raise ValueError("PostgreSQL 应用接入令牌长度需为 20-256 个字符且不能包含换行")
    payload = json.dumps({"appId": "imagefind", "displayName": "ImageFind", "requestedExtensions": ["vector"]}).encode(
        "utf-8"
    )
    request = urllib.request.Request(
        "http://127.0.0.1:15433/internal/v1/enroll",
        data=payload,
        headers={"Authorization": f"Bearer {token}", "Content-Type": "application/json"},
        method="POST",
    )
    deadline = time.monotonic() + 120
    last_error: Exception | None = None
    while time.monotonic() < deadline:
        try:
            with urllib.request.urlopen(request, timeout=10) as response:
                body = json.loads(response.read().decode("utf-8"))
            break
        except (urllib.error.URLError, TimeoutError, json.JSONDecodeError) as exc:
            last_error = exc
            time.sleep(2)
    else:
        raise RuntimeError(f"PostgreSQL 共享服务注册失败：{last_error}") from last_error
    required = {"host", "port", "database", "username", "password"}
    if not required.issubset(body):
        raise RuntimeError("PostgreSQL 共享服务返回的凭据不完整")
    conf_path.parent.mkdir(parents=True, exist_ok=True)
    fd, temporary = tempfile.mkstemp(prefix=".postgres-client.", dir=conf_path.parent)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as output:
            output.write(f"host={body['host']}\n")
            output.write(f"port={body['port']}\n")
            output.write(f"database={body['database']}\n")
            output.write(f"username={body['username']}\n")
            output.write(f"password={body['password']}\n")
            output.write(f"sslmode={body.get('sslMode', 'Disable')}\n")
        os.chmod(temporary, 0o600)
        os.replace(temporary, conf_path)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    if seed_path.exists():
        seed_path.unlink()


def check_ai_runtime() -> None:
    from .runtime import AI_IMPORTS

    components: dict[str, dict[str, object]] = {}
    failed = False
    for component, modules in AI_IMPORTS.items():
        error = None
        for module in modules:
            try:
                importlib.import_module(module)
            except Exception as exc:
                error = f"{module}: {type(exc).__name__}: {exc}"
                failed = True
                break
        components[component] = {"ok": error is None, "error": error}
    print(json.dumps({"ok": not failed, "components": components}, ensure_ascii=False))
    if failed:
        raise SystemExit(1)


def _arguments(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(prog="imagefind")
    parser.add_argument("--version", action="store_true", help="print the ImageFind version and exit")
    commands = parser.add_subparsers(dest="command")
    admin = commands.add_parser("admin-password", help="initialize or replace the ImageFind administrator password")
    admin.add_argument("--stdin", action="store_true", required=True, help="read the password from standard input")
    admin.add_argument("--replace", action="store_true", help="replace an existing administrator password")
    enroll = commands.add_parser("postgres-enroll", help="register ImageFind with the fnOS PostgreSQL shared service")
    enroll.add_argument("--stdin", action="store_true", help="read the enrollment token from standard input")
    enroll.add_argument("--force", action="store_true", help="rotate and replace local PostgreSQL credentials")
    commands.add_parser("runtime-check", help="validate bundled AI runtime imports")
    return parser.parse_args(argv)


def run(argv: list[str] | None = None) -> None:
    args = _arguments(sys.argv[1:] if argv is None else argv)
    if args.version:
        print(__version__)
        return
    if args.command == "admin-password":
        try:
            provision_admin_password(sys.stdin.read(), replace=args.replace)
        except ValueError as exc:
            print(str(exc), file=sys.stderr)
            raise SystemExit(2) from exc
        return
    if args.command == "postgres-enroll":
        try:
            enroll_postgres(sys.stdin.read() if args.stdin else None, force=args.force)
        except (ValueError, RuntimeError) as exc:
            print(str(exc), file=sys.stderr)
            raise SystemExit(2) from exc
        return
    if args.command == "runtime-check":
        check_ai_runtime()
        return

    from .config import get_settings

    settings = get_settings()
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s %(levelname)s %(name)s: %(message)s",
    )
    serve(settings)


if __name__ == "__main__":
    run()
