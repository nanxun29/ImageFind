from __future__ import annotations

from collections.abc import Awaitable, Callable, MutableMapping
from pathlib import Path
from typing import Any

from starlette.types import Receive, Scope, Send

GATEWAY_SCOPE_KEY = "imagefind_gateway"


def _normalise_prefix(value: str) -> str:
    prefix = "/" + value.strip("/")
    return "" if prefix == "/" else prefix


def _same_socket(server: object, socket_path: Path | None) -> bool:
    if socket_path is None or not isinstance(server, (tuple, list)) or len(server) != 2:
        return False
    host, port = server
    if port is not None or not isinstance(host, str):
        return False
    try:
        return Path(host).resolve() == socket_path.resolve()
    except OSError:
        return Path(host) == socket_path


def is_gateway_scope(scope: Scope) -> bool:
    state = scope.get("state")
    return bool(isinstance(state, MutableMapping) and state.get(GATEWAY_SCOPE_KEY))


class GatewayMountMiddleware:
    """Mount ImageFind below the fnOS gateway prefix only on its trusted UDS.

    X-Trim-* headers are security-sensitive.  Merely seeing the headers is not
    sufficient: the request must have arrived on the configured Unix socket.
    """

    def __init__(
        self,
        app: Callable[[Scope, Receive, Send], Awaitable[None]],
        *,
        socket_path: Path | None,
        prefix: str,
    ):
        self.app = app
        self.socket_path = socket_path
        self.prefix = _normalise_prefix(prefix)

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] not in {"http", "websocket"} or not _same_socket(scope.get("server"), self.socket_path):
            await self.app(scope, receive, send)
            return

        path = scope.get("path", "")
        if self.prefix and path == self.prefix and scope["type"] == "http":
            await send(
                {
                    "type": "http.response.start",
                    "status": 307,
                    "headers": [(b"location", f"{self.prefix}/".encode("ascii")), (b"cache-control", b"no-store")],
                }
            )
            await send({"type": "http.response.body", "body": b""})
            return
        if self.prefix and not path.startswith(f"{self.prefix}/"):
            if scope["type"] == "http":
                await send(
                    {
                        "type": "http.response.start",
                        "status": 404,
                        "headers": [(b"content-type", b"text/plain; charset=utf-8")],
                    }
                )
                await send({"type": "http.response.body", "body": b"Not Found"})
            else:
                await send({"type": "websocket.close", "code": 1008})
            return

        mounted: dict[str, Any] = dict(scope)
        state = dict(scope.get("state") or {})
        state[GATEWAY_SCOPE_KEY] = True
        mounted["state"] = state
        mounted["root_path"] = self.prefix
        mounted["path"] = path[len(self.prefix) :] or "/"
        raw_path = scope.get("raw_path")
        if isinstance(raw_path, bytes) and self.prefix:
            prefix_bytes = self.prefix.encode("utf-8")
            if raw_path.startswith(prefix_bytes):
                mounted["raw_path"] = raw_path[len(prefix_bytes) :] or b"/"
        await self.app(mounted, receive, send)
