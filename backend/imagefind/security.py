from __future__ import annotations

import base64
import hashlib
import json
import os
import secrets
import threading
import time
import uuid
from collections import defaultdict, deque
from datetime import UTC, datetime, timedelta
from pathlib import Path

from argon2 import PasswordHasher
from argon2.exceptions import VerifyMismatchError
from cryptography.fernet import Fernet, InvalidToken

from .automation import ROUTES_BY_SCOPE
from .database import Database, utcnow


class SecretStore:
    def __init__(self, key_path: Path):
        self.key_path = key_path
        if not key_path.exists():
            key_path.write_bytes(Fernet.generate_key())
            os.chmod(key_path, 0o600)
        self._fernet = Fernet(key_path.read_bytes())

    def encrypt_json(self, value: dict) -> str:
        raw = json.dumps(value, ensure_ascii=False).encode()
        return self._fernet.encrypt(raw).decode()

    def decrypt_json(self, value: str | None) -> dict:
        if not value:
            return {}
        try:
            return json.loads(self._fernet.decrypt(value.encode()))
        except (InvalidToken, json.JSONDecodeError) as exc:
            raise ValueError("无法解密数据源凭据") from exc


class LoginRateLimitError(ValueError):
    def __init__(self, retry_after: int):
        self.retry_after = max(1, retry_after)
        super().__init__(f"登录尝试过于频繁，请在 {self.retry_after} 秒后重试")


class AuthService:
    GATEWAY_MEDIA_TOKEN_HOURS = 12
    GATEWAY_MEDIA_TOKENS_PER_SESSION = 8
    AUTH_CACHE_SECONDS = 30
    TOKEN_SCOPES = frozenset({"admin", "webdav", "media:read", *ROUTES_BY_SCOPE})
    LOGIN_WINDOW_SECONDS = 300
    LOGIN_MAX_FAILURES = 5
    LOGIN_LOCK_SECONDS = 900

    def __init__(self, db: Database, session_days: int):
        self.db = db
        self.session_days = session_days
        self.passwords = PasswordHasher(time_cost=3, memory_cost=65536, parallelism=2)
        self._auth_cache_lock = threading.Lock()
        self._session_cache: dict[str, tuple[float, dict]] = {}
        self._api_token_cache: dict[str, tuple[float, dict]] = {}
        self._token_usage_lock = threading.Lock()
        self._token_usage_pending: dict[str, str] = {}
        self._login_lock = threading.Lock()
        self._login_failures: dict[str, deque[float]] = defaultdict(deque)
        self._login_blocked_until: dict[str, float] = {}
        self._password_verifiers = threading.BoundedSemaphore(2)
        with self.db.read() as conn:
            self._configured = conn.execute("SELECT 1 FROM admin WHERE id=1").fetchone() is not None

    @staticmethod
    def _digest(token: str) -> str:
        return hashlib.sha256(token.encode()).hexdigest()

    def is_configured(self) -> bool:
        # This powers the unauthenticated health endpoint. Keep it independent
        # of filesystem and SQLite latency so upload writeback cannot make the
        # reverse proxy or UI conclude that the whole application is down.
        return self._configured

    @staticmethod
    def validate_password(password: str) -> None:
        if len(password) < 10:
            raise ValueError("管理员密码至少需要 10 个字符")
        if len(password) > 256:
            raise ValueError("管理员密码不能超过 256 个字符")

    def set_password(self, password: str, *, replace: bool = False) -> None:
        self.validate_password(password)
        password_hash = self.passwords.hash(password)
        with self.db.transaction() as conn:
            configured = conn.execute("SELECT 1 FROM admin WHERE id=1").fetchone() is not None
            if configured and not replace:
                raise ValueError("管理员已经初始化")
            now = utcnow()
            if configured:
                conn.execute("UPDATE admin SET password_hash=?,updated_at=? WHERE id=1", (password_hash, now))
                conn.execute("DELETE FROM device_sessions")
                conn.execute("DELETE FROM sessions")
            else:
                conn.execute(
                    "INSERT INTO admin(id,password_hash,created_at,updated_at) VALUES(1,?,?,?)",
                    (password_hash, now, now),
                )
        self._configured = True
        with self._auth_cache_lock:
            self._session_cache.clear()

    def change_password(self, current_password: str, new_password: str) -> None:
        """Change the single administrator password and revoke every browser session."""
        self.validate_password(new_password)
        with self.db.read() as conn:
            row = conn.execute("SELECT password_hash FROM admin WHERE id=1").fetchone()
        if row is None:
            raise ValueError("应用尚未初始化")
        try:
            valid = self.passwords.verify(row["password_hash"], current_password)
        except VerifyMismatchError as exc:
            raise ValueError("当前密码错误") from exc
        if not valid:
            raise ValueError("当前密码错误")
        password_hash = self.passwords.hash(new_password)
        with self.db.transaction() as conn:
            conn.execute("UPDATE admin SET password_hash=?,updated_at=? WHERE id=1", (password_hash, utcnow()))
            conn.execute("DELETE FROM device_sessions")
            conn.execute("DELETE FROM sessions")
        with self._auth_cache_lock:
            self._session_cache.clear()

    def setup(self, password: str) -> None:
        self.set_password(password)

    def _create_session(
        self,
        *,
        remember_device: bool,
        auth_source: str,
        external_user_id: str | None = None,
        external_username: str | None = None,
    ) -> tuple[str, str, datetime]:
        if auth_source not in {"local", "gateway", "oidc"}:
            raise ValueError("不支持的登录来源")
        if auth_source == "gateway" and not external_user_id:
            raise ValueError("缺少飞牛用户身份")
        token = secrets.token_urlsafe(48)
        csrf = secrets.token_urlsafe(32)
        expires = datetime.now(UTC) + timedelta(days=self.session_days if remember_device else 1)
        now = utcnow()
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM gateway_media_tokens WHERE expires_at < ?", (now,))
            conn.execute("DELETE FROM sessions WHERE expires_at < ?", (now,))
            conn.execute(
                "INSERT INTO sessions(token_hash,csrf_token,expires_at,created_at,auth_source,"
                "external_user_id,external_username) VALUES(?,?,?,?,?,?,?)",
                (
                    self._digest(token),
                    csrf,
                    expires.isoformat(),
                    now,
                    auth_source,
                    external_user_id,
                    external_username,
                ),
            )
        session = {
            "csrf_token": csrf,
            "expires_at": expires.isoformat(),
            "auth_source": auth_source,
            "external_user_id": external_user_id,
            "external_username": external_username,
        }
        with self._auth_cache_lock:
            self._session_cache[self._digest(token)] = (
                time.monotonic() + self.AUTH_CACHE_SECONDS,
                session,
            )
        return token, csrf, expires

    def _check_login_rate(self, client_key: str) -> None:
        now = time.monotonic()
        with self._login_lock:
            blocked_until = self._login_blocked_until.get(client_key, 0)
            if blocked_until > now:
                raise LoginRateLimitError(int(blocked_until - now) + 1)
            failures = self._login_failures[client_key]
            while failures and failures[0] <= now - self.LOGIN_WINDOW_SECONDS:
                failures.popleft()

    def _record_login_failure(self, client_key: str) -> None:
        now = time.monotonic()
        with self._login_lock:
            failures = self._login_failures[client_key]
            while failures and failures[0] <= now - self.LOGIN_WINDOW_SECONDS:
                failures.popleft()
            failures.append(now)
            if len(failures) >= self.LOGIN_MAX_FAILURES:
                self._login_blocked_until[client_key] = now + self.LOGIN_LOCK_SECONDS
                failures.clear()

    def login(
        self,
        password: str,
        remember_device: bool = True,
        *,
        client_key: str = "local",
    ) -> tuple[str, str, datetime]:
        client_key = client_key.strip()[:256] or "unknown"
        self._check_login_rate(client_key)
        with self.db.read() as conn:
            row = conn.execute("SELECT password_hash FROM admin WHERE id=1").fetchone()
        if row is None:
            raise ValueError("应用尚未初始化")
        if not self._password_verifiers.acquire(timeout=2):
            raise LoginRateLimitError(3)
        try:
            try:
                valid = self.passwords.verify(row["password_hash"], password)
            except VerifyMismatchError as exc:
                self._record_login_failure(client_key)
                raise ValueError("密码错误") from exc
        finally:
            self._password_verifiers.release()
        if not valid:
            self._record_login_failure(client_key)
            raise ValueError("密码错误")
        with self._login_lock:
            self._login_failures.pop(client_key, None)
            self._login_blocked_until.pop(client_key, None)
        return self._create_session(remember_device=remember_device, auth_source="local")

    def clear_auth_cache(self):
        with self._auth_cache_lock:
            self._session_cache.clear()

    def login_gateway(self, user_id: str, username: str | None) -> tuple[str, str, datetime]:
        if not self.is_configured():
            raise ValueError("应用尚未初始化")
        user_id = user_id.strip()
        username = (username or "").strip()[:256] or None
        if not user_id or len(user_id) > 256:
            raise ValueError("飞牛用户身份无效")
        return self._create_session(
            remember_device=True,
            auth_source="gateway",
            external_user_id=user_id,
            external_username=username,
        )

    def session(self, token: str | None) -> dict | None:
        if not token:
            return None
        digest = self._digest(token)
        monotonic_now = time.monotonic()
        with self._auth_cache_lock:
            cached = self._session_cache.get(digest)
            if cached and cached[0] >= monotonic_now:
                return dict(cached[1])
            self._session_cache.pop(digest, None)
        now = utcnow()
        # Authentication is on every API request and therefore must remain a
        # WAL reader. Deleting expired sessions here used to turn every GET,
        # WebDAV HEAD and media request into a SQLite writer. Under a batch DAV
        # upload those tiny writes queued behind AI saves and delayed
        # ``100 Continue`` long enough for clients to report a network error.
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT csrf_token,expires_at,auth_source,external_user_id,external_username "
                "FROM sessions WHERE token_hash=? AND expires_at>=?",
                (digest, now),
            ).fetchone()
        if row is None:
            return None
        session = dict(row)
        with self._auth_cache_lock:
            self._session_cache[digest] = (
                monotonic_now + self.AUTH_CACHE_SECONDS,
                session,
            )
        return dict(session)

    def create_gateway_media_token(self, session_token: str | None) -> tuple[str, datetime]:
        """Issue an opaque, media-only token linked to an active gateway session.

        The full gateway session never needs to appear in an image or video URL.
        Multiple tokens are retained for independent tabs, with an intentionally
        small per-session cap so abandoned tabs cannot grow the table forever.
        """
        if not session_token:
            raise ValueError("飞牛管理员会话需要重新建立")
        session_hash = self._digest(session_token)
        now = datetime.now(UTC)
        token = secrets.token_urlsafe(32)
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM gateway_media_tokens WHERE expires_at < ?", (now.isoformat(),))
            row = conn.execute(
                "SELECT expires_at,auth_source FROM sessions WHERE token_hash=? AND expires_at>=?",
                (session_hash, now.isoformat()),
            ).fetchone()
            if row is None or row["auth_source"] != "gateway":
                raise ValueError("飞牛管理员会话需要重新建立")
            session_expires = datetime.fromisoformat(row["expires_at"])
            expires = min(session_expires, now + timedelta(hours=self.GATEWAY_MEDIA_TOKEN_HOURS))
            conn.execute(
                "INSERT INTO gateway_media_tokens(token_hash,session_token_hash,expires_at,created_at) VALUES(?,?,?,?)",
                (self._digest(token), session_hash, expires.isoformat(), now.isoformat()),
            )
            conn.execute(
                "DELETE FROM gateway_media_tokens WHERE token_hash IN ("
                "SELECT token_hash FROM gateway_media_tokens WHERE session_token_hash=? "
                "ORDER BY created_at DESC OFFSET ?)",
                (session_hash, self.GATEWAY_MEDIA_TOKENS_PER_SESSION),
            )
        return token, expires

    def gateway_media_session(self, token: str | None, external_user_id: str) -> dict | None:
        if not token or not external_user_id:
            return None
        now = utcnow()
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT s.csrf_token,s.expires_at,s.auth_source,s.external_user_id,s.external_username "
                "FROM gateway_media_tokens mt JOIN sessions s ON s.token_hash=mt.session_token_hash "
                "WHERE mt.token_hash=? AND mt.expires_at>=? AND s.expires_at>=? "
                "AND s.auth_source='gateway' AND s.external_user_id=?",
                (self._digest(token), now, now, external_user_id),
            ).fetchone()
        return dict(row) if row else None

    def logout(self, token: str | None) -> None:
        if token:
            digest = self._digest(token)
            with self.db.transaction() as conn:
                conn.execute("DELETE FROM device_sessions WHERE session_hash=?", (digest,))
                conn.execute("DELETE FROM sessions WHERE token_hash=?", (digest,))
            with self._auth_cache_lock:
                self._session_cache.pop(digest, None)

    @classmethod
    def _scopes(cls, scopes) -> list[str]:
        values = list(dict.fromkeys(str(value).strip() for value in (scopes or ["admin"])))
        if not values or any(value not in cls.TOKEN_SCOPES for value in values):
            raise ValueError("API Token 权限范围无效")
        if set(values).intersection(ROUTES_BY_SCOPE) and set(values).difference(ROUTES_BY_SCOPE):
            raise ValueError("自动化 Token 的权限不能与管理员、WebDAV 或媒体权限混用")
        return values

    def create_api_token(self, name: str, scopes=None) -> tuple[str, str]:
        token_id = str(uuid.uuid4())
        secret = "if_" + secrets.token_urlsafe(40)
        token_scopes = self._scopes(scopes)
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO api_tokens(id,name,token_hash,scopes_json,created_at) VALUES(?,?,?,?,?)",
                (token_id, name.strip() or "API Token", self._digest(secret), json.dumps(token_scopes), utcnow()),
            )
        with self._auth_cache_lock:
            self._api_token_cache[self._digest(secret)] = (
                time.monotonic() + self.AUTH_CACHE_SECONDS,
                {"id": token_id, "scopes": token_scopes},
            )
        return token_id, secret

    def verify_api_token(self, token: str | None, required_scope: str = "admin") -> bool:
        return self.authenticate_api_token(token, required_scope) is not None

    def authenticate_api_token(self, token: str | None, required_scope: str | None = "admin") -> dict | None:
        if not token:
            return None
        digest = self._digest(token)
        monotonic_now = time.monotonic()
        with self._auth_cache_lock:
            cached = self._api_token_cache.get(digest)
            if cached and cached[0] >= monotonic_now:
                token_info = cached[1]
            else:
                self._api_token_cache.pop(digest, None)
                token_info = None
        if token_info is not None:
            scopes = set(token_info["scopes"])
            if required_scope is not None and "admin" not in scopes and required_scope not in scopes:
                return None
            with self._token_usage_lock:
                self._token_usage_pending[token_info["id"]] = utcnow()
            return token_info
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT id,scopes_json FROM api_tokens WHERE token_hash=? AND revoked_at IS NULL", (digest,)
            ).fetchone()
        if row is None:
            return None
        token_id = str(row["id"])
        try:
            scopes = self._scopes(json.loads(row["scopes_json"]))
        except (TypeError, ValueError, json.JSONDecodeError):
            return None
        with self._auth_cache_lock:
            self._api_token_cache[digest] = (
                monotonic_now + self.AUTH_CACHE_SECONDS,
                {"id": token_id, "scopes": scopes},
            )

        if required_scope is not None and "admin" not in scopes and required_scope not in scopes:
            return None

        # Coalesce audit metadata in memory. A DAV client can issue hundreds of
        # PUT/HEAD/PROPFIND/MOVE requests for one batch; flushing one row later
        # must never serialize every authentication check on SQLite's writer.
        with self._token_usage_lock:
            self._token_usage_pending[token_id] = utcnow()
        return {"id": token_id, "scopes": scopes}

    def flush_api_token_usage(self) -> int:
        with self._token_usage_lock:
            pending = self._token_usage_pending
            self._token_usage_pending = {}
        if not pending:
            return 0
        try:
            self.db.write_with_retry(
                lambda conn: conn.executemany(
                    "UPDATE api_tokens SET last_used_at=? WHERE id=? AND revoked_at IS NULL",
                    ((used_at, token_id) for token_id, used_at in pending.items()),
                ),
                timeout_seconds=5,
            )
        except Exception:
            # Preserve the newest pending timestamp so a transient writer lock
            # can be retried by the next maintenance sweep.
            with self._token_usage_lock:
                for token_id, used_at in pending.items():
                    self._token_usage_pending.setdefault(token_id, used_at)
            raise
        return len(pending)

    def revoke_api_token(self, token_id: str) -> None:
        with self.db.transaction() as conn:
            conn.execute("UPDATE api_tokens SET revoked_at=? WHERE id=?", (utcnow(), token_id))
        with self._auth_cache_lock:
            self._api_token_cache = {
                digest: cached for digest, cached in self._api_token_cache.items() if cached[1]["id"] != token_id
            }
        with self._token_usage_lock:
            self._token_usage_pending.pop(token_id, None)


def opaque_cursor(offset: int) -> str:
    return base64.urlsafe_b64encode(str(offset).encode()).decode().rstrip("=")


def decode_cursor(cursor: str | None) -> int:
    if not cursor:
        return 0
    try:
        padded = cursor + "=" * (-len(cursor) % 4)
        return max(0, int(base64.urlsafe_b64decode(padded).decode()))
    except (ValueError, UnicodeDecodeError):
        return 0
