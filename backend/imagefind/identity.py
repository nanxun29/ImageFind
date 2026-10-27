"""Device sessions and a single administrator-configured OIDC provider."""

from __future__ import annotations

import base64
import hashlib
import json
import re
import secrets
from datetime import UTC, datetime, timedelta
from urllib.parse import urlencode, urlsplit

import httpx
import jwt

from .database import utcnow
from .tls import verified_context


def challenge(value: str) -> str:
    return base64.urlsafe_b64encode(hashlib.sha256(value.encode()).digest()).decode().rstrip("=")


def expiry(days=0, seconds=0):
    return (datetime.now(UTC) + timedelta(days=days, seconds=seconds)).isoformat()


class IdentityService:
    def __init__(self, db, auth, secrets_store):
        self.db, self.auth, self.secrets = db, auth, secrets_store

    def config(self, private=False):
        value = self.db.setting("oidc_config", {}) or {}
        if private:
            value = {**value, **self.secrets.decrypt_json(value.get("secret_blob"))}
        else:
            value = {**value, "has_secret": bool(value.get("secret_blob"))}
            value.pop("secret_blob", None)
        return value

    def configure(self, value):
        value = dict(value)
        current = self.config(True)
        secret = value.pop("client_secret", None)
        value["scopes"] = " ".join(str(value.get("scopes") or "openid profile email offline_access").split())
        if value.get("enabled") and "openid" not in value["scopes"].split():
            raise ValueError("OIDC 授权范围必须包含 openid")
        value["secret_blob"] = self.secrets.encrypt_json(
            {"client_secret": secret if secret is not None else current.get("client_secret", "")}
        )
        for key in ("issuer", "external_url"):
            raw = str(value.get(key, "")).strip()
            if key == "external_url":
                raw = raw.rstrip("/")
            parsed = urlsplit(raw)
            if value.get("enabled") and (
                parsed.scheme not in ("https", "http")
                or not parsed.netloc
                or parsed.username
                or parsed.password
                or parsed.query
                or parsed.fragment
            ):
                raise ValueError("Issuer 和外部访问地址必须是完整的 HTTP/HTTPS 地址")
            value[key] = raw
        for key in ("allowed_subjects", "allowed_groups"):
            value[key] = list(dict.fromkeys(str(x).strip() for x in value.get(key, []) if str(x).strip()))
        if value.get("enabled") and (
            not value.get("client_id") or not (value["allowed_subjects"] or value["allowed_groups"])
        ):
            raise ValueError("启用统一登录需要 Client ID 和允许的账号或用户组")
        if value.get("enabled"):
            self.discovery(value)
        # Provider/allow-list changes invalidate existing OIDC device authorization.
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO settings(key,value,updated_at) VALUES(?,?,?) "
                "ON CONFLICT(key) DO UPDATE SET value=excluded.value,updated_at=excluded.updated_at",
                ("oidc_config", json.dumps(value, ensure_ascii=False), utcnow()),
            )
            conn.execute("DELETE FROM sessions WHERE auth_source='oidc'")
            conn.execute("DELETE FROM device_sessions WHERE auth_source='oidc'")
            conn.execute("DELETE FROM oidc_flows")
        self.auth.clear_auth_cache()
        return self.config()

    def discovery(self, config=None):
        config = config or self.config(True)
        if not config.get("enabled"):
            raise ValueError("统一登录尚未启用")
        with httpx.Client(verify=verified_context(), timeout=15, follow_redirects=False) as client:
            response = client.get(config["issuer"].rstrip("/") + "/.well-known/openid-configuration")
            response.raise_for_status()
            value = response.json()
        if value.get("issuer") != config["issuer"]:
            raise ValueError("OIDC Issuer 与发现文档不匹配")
        for key in ("authorization_endpoint", "token_endpoint", "jwks_uri"):
            parsed = urlsplit(str(value.get(key, "")))
            if parsed.scheme not in ("http", "https") or not parsed.netloc:
                raise ValueError("OIDC 发现文档缺少有效端点")
            if config["issuer"].startswith("https:") and parsed.scheme != "https":
                raise ValueError("OIDC 端点不能从 HTTPS 降级到 HTTP")
        return value

    def allowed(self, claims, config=None):
        config = config or self.config(True)
        groups = claims
        for segment in (config.get("groups_claim") or "groups").split("."):
            groups = groups.get(segment, []) if isinstance(groups, dict) else []
        if not isinstance(groups, list):
            groups = [groups] if isinstance(groups, str) else []
        return bool(
            str(claims.get("sub", "")) in config.get("allowed_subjects", [])
            or {group for group in groups if isinstance(group, str)}.intersection(config.get("allowed_groups", []))
        )

    def start(self, client, app_challenge=None):
        if client not in ("web", "app"):
            raise ValueError("未知客户端")
        if client == "app" and not re.fullmatch(r"[A-Za-z0-9_-]{43}", app_challenge or ""):
            raise ValueError("缺少有效的 App 校验信息")
        config = self.config(True)
        discovery = self.discovery(config)
        state, nonce, verifier = (secrets.token_urlsafe(32) for _ in range(3))
        redirect = config["external_url"] + "/api/v1/auth/oidc/callback"
        payload = {
            "client": client,
            "nonce": nonce,
            "verifier": verifier,
            "app_challenge": app_challenge,
            "redirect": redirect,
            "issuer": config["issuer"],
        }
        with self.db.transaction() as conn:
            conn.execute("DELETE FROM oidc_flows WHERE expires_at<?", (expiry(),))
            conn.execute(
                "INSERT INTO oidc_flows(code_hash,payload,expires_at) VALUES(?,?,?)",
                (self.auth._digest(state), self.secrets.encrypt_json(payload), expiry(seconds=300)),
            )
        query = {
            "client_id": config["client_id"],
            "redirect_uri": redirect,
            "response_type": "code",
            "scope": config.get("scopes") or "openid profile email offline_access",
            "state": state,
            "nonce": nonce,
            "code_challenge": challenge(verifier),
            "code_challenge_method": "S256",
        }
        return {"authorization_url": discovery["authorization_endpoint"] + "?" + urlencode(query), "state": state}

    def _flow(self, code, consume=True):
        with self.db.transaction() as conn:
            query = (
                "DELETE FROM oidc_flows WHERE code_hash=? AND expires_at>=? RETURNING payload"
                if consume
                else "SELECT payload FROM oidc_flows WHERE code_hash=? AND expires_at>=?"
            )
            row = conn.execute(query, (self.auth._digest(code), expiry())).fetchone()
        if not row:
            raise ValueError("登录请求已过期或已使用，请重新登录")
        return self.secrets.decrypt_json(row["payload"])

    def _token(self, config, discovery, data):
        with httpx.Client(verify=verified_context(), timeout=20, follow_redirects=False) as client:
            # Standard confidential client authentication; public clients omit the secret.
            secret = config.get("client_secret")
            methods = discovery.get("token_endpoint_auth_methods_supported", ["client_secret_basic"])
            basic = bool(secret and "client_secret_basic" in methods)
            if secret and not basic:
                data = {**data, "client_secret": secret}
            response = client.post(
                discovery["token_endpoint"],
                data={**data, "client_id": config["client_id"]},
                auth=(config["client_id"], secret) if basic else None,
            )
            if response.status_code in (400, 401):
                raise ValueError("统一登录授权已失效，请重新登录")
            response.raise_for_status()
            return response.json()

    def _claims(self, encoded, config, discovery, nonce=None):
        with httpx.Client(verify=verified_context(), timeout=15, follow_redirects=False) as client:
            response = client.get(discovery["jwks_uri"])
            response.raise_for_status()
            keys = response.json().get("keys", [])
        try:
            header = jwt.get_unverified_header(encoded)
        except (jwt.PyJWTError, TypeError) as exc:
            raise ValueError("统一登录返回了无效的身份凭证") from exc
        algorithms = ["RS256", "RS384", "RS512", "ES256", "ES384", "ES512", "EdDSA"]
        if header.get("alg") not in algorithms:
            raise ValueError("不支持的身份签名算法")
        candidates = [key for key in keys if key.get("kid") == header.get("kid") and key.get("use", "sig") == "sig"]
        if len(candidates) != 1:
            raise ValueError("无法确定身份签名密钥")
        try:
            claims = jwt.decode(
                encoded,
                jwt.PyJWK(candidates[0]).key,
                algorithms=algorithms,
                audience=config["client_id"],
                issuer=config["issuer"],
                options={"require": ["exp", "iat", "iss", "aud", "sub"]},
                leeway=30,
            )
        except jwt.PyJWTError as exc:
            raise ValueError("统一登录身份验证失败") from exc
        if not claims.get("sub") or (claims.get("azp") and claims["azp"] != config["client_id"]):
            raise ValueError("统一登录身份无效")
        if isinstance(claims["aud"], list) and len(claims["aud"]) > 1 and claims.get("azp") != config["client_id"]:
            raise ValueError("统一登录授权对象无效")
        if nonce is not None and not secrets.compare_digest(str(claims.get("nonce", "")), nonce):
            raise ValueError("统一登录校验失败")
        if not self.allowed(claims, config):
            raise ValueError("该账号或用户组没有访问权限")
        return claims

    def callback(self, state, code, web_state=None):
        pending = self._flow(state, consume=False)
        if pending["client"] == "web" and not secrets.compare_digest(state, web_state or ""):
            raise ValueError("登录浏览器校验失败")
        pending = self._flow(state)
        config = self.config(True)
        if pending["issuer"] != config.get("issuer"):
            raise ValueError("统一登录配置已更改")
        discovery = self.discovery(config)
        tokens = self._token(
            config,
            discovery,
            {
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": pending["redirect"],
                "code_verifier": pending["verifier"],
            },
        )
        claims = self._claims(tokens.get("id_token", ""), config, discovery, pending["nonce"])
        identity = {
            "issuer": config["issuer"],
            "sub": claims["sub"],
            "claims": claims,
            "upstream_refresh": tokens.get("refresh_token"),
        }
        if pending["client"] == "web":
            return "web", self.auth._create_session(
                remember_device=True,
                auth_source="oidc",
                external_user_id=config["issuer"] + "#" + claims["sub"],
                external_username=claims.get("preferred_username"),
            )
        code = secrets.token_urlsafe(32)
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO oidc_flows(code_hash,payload,expires_at) VALUES(?,?,?)",
                (
                    self.auth._digest(code),
                    self.secrets.encrypt_json({"identity": identity, "app_challenge": pending["app_challenge"]}),
                    expiry(seconds=60),
                ),
            )
        return "app", code

    def exchange(self, code, verifier):
        pending = self._flow(code, consume=False)
        if not secrets.compare_digest(challenge(verifier), pending.get("app_challenge", "")):
            raise ValueError("App 登录校验失败")
        pending = self._flow(code)
        identity = pending["identity"]
        return self.create_device(auth_source="oidc", identity=identity)

    def create_device(self, *, password=None, remember=True, auth_source="local", identity=None, client_key="local"):
        if auth_source == "local":
            session, csrf, expires = self.auth.login(password, remember_device=False, client_key=client_key)
        else:
            session, csrf, expires = self.auth._create_session(
                remember_device=False,
                auth_source="oidc",
                external_user_id=identity["issuer"] + "#" + identity["sub"],
                external_username=identity["claims"].get("preferred_username"),
            )
        token, family = secrets.token_urlsafe(48), secrets.token_urlsafe(24)
        if remember:
            with self.db.transaction() as conn:
                conn.execute(
                    "INSERT INTO device_sessions(id,refresh_hash,session_hash,auth_source,identity_blob,"
                    "expires_at,absolute_expires_at) VALUES(?,?,?,?,?,?,?)",
                    (
                        family,
                        self.auth._digest(token),
                        self.auth._digest(session),
                        auth_source,
                        self.secrets.encrypt_json(identity or {}),
                        expiry(days=90),
                        expiry(days=365),
                    ),
                )
        return {
            "session_token": session,
            "csrf_token": csrf,
            "expires_at": expires.isoformat(),
            "refresh_token": token if remember else None,
            "device_id": family if remember else None,
        }

    def renew(self, token, request_id):
        if not token or not re.fullmatch(r"[A-Za-z0-9_-]{16,128}", request_id or ""):
            raise ValueError("设备登录凭证无效")
        digest, now = self.auth._digest(token), expiry()
        with self.db.transaction() as conn:
            row = conn.execute(
                "SELECT * FROM device_sessions WHERE (refresh_hash=? OR previous_hash=?) FOR UPDATE", (digest, digest)
            ).fetchone()
            if not row or row["expires_at"] < now or row["absolute_expires_at"] < now:
                raise ValueError("设备登录已过期，请重新登录")
            if row["refresh_hash"] != digest:
                if row["previous_request"] == request_id and (row["previous_until"] or "") >= now:
                    return self.secrets.decrypt_json(row["previous_response"])
                raise ValueError("设备登录凭证已更新，请重试")
            identity = self.secrets.decrypt_json(row["identity_blob"])
            if row["auth_source"] == "oidc":
                config = self.config(True)
                if (
                    not config.get("enabled")
                    or identity.get("issuer") != config.get("issuer")
                    or not identity.get("upstream_refresh")
                ):
                    raise ValueError("请重新使用统一登录")
                discovery = self.discovery(config)
                tokens = self._token(
                    config, discovery, {"grant_type": "refresh_token", "refresh_token": identity["upstream_refresh"]}
                )
                if tokens.get("id_token"):
                    claims = self._claims(tokens["id_token"], config, discovery)
                else:
                    endpoint = discovery.get("userinfo_endpoint", "")
                    if not endpoint or not tokens.get("access_token"):
                        raise ValueError("请重新使用统一登录")
                    if config["issuer"].startswith("https:") and not endpoint.startswith("https:"):
                        raise ValueError("用户信息端点不能降级到 HTTP")
                    with httpx.Client(verify=verified_context(), timeout=15, follow_redirects=False) as client:
                        response = client.get(endpoint, headers={"Authorization": "Bearer " + tokens["access_token"]})
                        response.raise_for_status()
                        claims = response.json()
                    if not self.allowed(claims, config):
                        raise ValueError("该账号或用户组没有访问权限")
                if claims["sub"] != identity["sub"]:
                    raise ValueError("统一登录账号已变化")
                identity.update(
                    claims=claims, upstream_refresh=tokens.get("refresh_token", identity["upstream_refresh"])
                )
            session, csrf, expires = self.auth._create_session(
                remember_device=False,
                auth_source=row["auth_source"],
                external_user_id=(identity.get("issuer", "") + "#" + identity.get("sub", "")) if identity else None,
                external_username=identity.get("claims", {}).get("preferred_username"),
            )
            refresh = secrets.token_urlsafe(48)
            result = {
                "session_token": session,
                "csrf_token": csrf,
                "expires_at": expires.isoformat(),
                "refresh_token": refresh,
                "device_id": row["id"],
            }
            conn.execute("DELETE FROM sessions WHERE token_hash=?", (row["session_hash"],))
            conn.execute(
                "UPDATE device_sessions SET refresh_hash=?,session_hash=?,identity_blob=?,expires_at=?,"
                "previous_hash=?,previous_request=?,previous_response=?,previous_until=? WHERE id=?",
                (
                    self.auth._digest(refresh),
                    self.auth._digest(session),
                    self.secrets.encrypt_json(identity),
                    min(expiry(days=90), row["absolute_expires_at"]),
                    digest,
                    request_id,
                    self.secrets.encrypt_json(result),
                    expiry(seconds=60),
                    row["id"],
                ),
            )
        self.auth.clear_auth_cache()
        return result

    def revoke(self, token):
        if not token:
            return
        with self.db.transaction() as conn:
            row = conn.execute(
                "DELETE FROM device_sessions WHERE refresh_hash=? OR previous_hash=? RETURNING session_hash",
                (self.auth._digest(token), self.auth._digest(token)),
            ).fetchone()
            if row:
                conn.execute("DELETE FROM sessions WHERE token_hash=?", (row["session_hash"],))
        self.auth.clear_auth_cache()
