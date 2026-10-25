"""Bound authentication JSON before parsing or password verification."""

from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Message, Receive, Scope, Send


class AuthenticationBodyLimitMiddleware:
    def __init__(self, app: ASGIApp, max_bytes: int = 16 * 1024):
        self.app = app
        self.max_bytes = max_bytes

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        path = str(scope.get("path", ""))
        limited = path.startswith("/api/v1/auth/") or path in {
            "/api/v1/setup",
            "/api/v1/profile/password",
        }
        if scope["type"] != "http" or scope.get("method") not in {"POST", "PUT", "PATCH"} or not limited:
            await self.app(scope, receive, send)
            return

        async def reject() -> None:
            await JSONResponse({"detail": "认证请求过大"}, status_code=413)(scope, receive, send)

        headers = dict(scope.get("headers", []))
        try:
            if int(headers.get(b"content-length", b"0")) > self.max_bytes:
                await reject()
                return
        except ValueError:
            await JSONResponse({"detail": "请求长度无效"}, status_code=400)(scope, receive, send)
            return
        body = bytearray()
        while True:
            message = await receive()
            if message["type"] == "http.disconnect":
                return
            chunk = message.get("body", b"")
            if len(body) + len(chunk) > self.max_bytes:
                await reject()
                return
            body.extend(chunk)
            if not message.get("more_body", False):
                break

        delivered = False

        async def replay() -> Message:
            nonlocal delivered
            if not delivered:
                delivered = True
                return {"type": "http.request", "body": bytes(body), "more_body": False}
            return await receive()

        await self.app(scope, replay, send)
