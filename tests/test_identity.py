from __future__ import annotations

import json
import secrets
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import parse_qs, urlsplit

import httpx
import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from imagefind.identity import challenge
from test_uploads_and_storage import _app


@pytest.fixture
def services(tmp_path):
    app, _, _, _ = _app(tmp_path)
    app.state.services.auth.setup("synthetic-password-123")
    return app.state.services


def test_device_rotation_retry_revoke_and_password_change(services):
    identity, auth = services.identity, services.auth
    first = identity.create_device(password="synthetic-password-123")
    assert auth.session(first["session_token"])["auth_source"] == "local"
    request = secrets.token_urlsafe(24)
    with ThreadPoolExecutor(max_workers=2) as pool:
        renewed = list(pool.map(lambda _: identity.renew(first["refresh_token"], request), range(2)))
    assert renewed[0] == renewed[1]
    assert renewed[0]["refresh_token"] != first["refresh_token"]
    assert auth.session(first["session_token"]) is None
    assert auth.session(renewed[0]["session_token"]) is not None
    with pytest.raises(ValueError):
        identity.renew(first["refresh_token"], secrets.token_urlsafe(24))
    identity.revoke(renewed[0]["refresh_token"])
    assert auth.session(renewed[0]["session_token"]) is None
    with pytest.raises(ValueError):
        identity.renew(renewed[0]["refresh_token"], request)
    next_device = identity.create_device(password="synthetic-password-123")
    auth.change_password("synthetic-password-123", "replacement-password-123")
    with pytest.raises(ValueError):
        identity.renew(next_device["refresh_token"], request)
    assert identity.create_device(password="replacement-password-123", remember=False)["refresh_token"] is None


def test_device_idle_and_absolute_expiry(services):
    for column in ("expires_at", "absolute_expires_at"):
        device = services.identity.create_device(password="synthetic-password-123")
        with services.db.transaction() as conn:
            conn.execute(
                f"UPDATE device_sessions SET {column}='2000-01-01T00:00:00+00:00' WHERE id=?", (device["device_id"],)
            )
        with pytest.raises(ValueError, match="过期"):
            services.identity.renew(device["refresh_token"], secrets.token_urlsafe(24))


@pytest.fixture
def provider(services, monkeypatch):
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    public = json.loads(jwt.algorithms.RSAAlgorithm.to_jwk(key.public_key()))
    public.update(kid="signing-key", use="sig", alg="RS256")
    config = {
        "enabled": True,
        "name": "测试统一登录",
        "issuer": "https://identity.test",
        "external_url": "http://192.168.5.100:8765",
        "client_id": "imagefind",
        "client_secret": "client-secret",
        "allowed_subjects": ["admin-subject"],
        "allowed_groups": ["media-admin"],
        "groups_claim": "groups",
    }
    state = {"sub": "admin-subject", "nonce": "", "groups": [], "issuer": config["issuer"], "aud": "imagefind"}

    def signed(**overrides):
        import time

        return jwt.encode(
            {
                "iss": state["issuer"],
                "aud": state["aud"],
                "sub": state["sub"],
                "nonce": state["nonce"],
                "groups": state["groups"],
                "iat": int(time.time()),
                "exp": int(time.time()) + 300,
                **overrides,
            },
            key,
            algorithm="RS256",
            headers={"kid": "signing-key"},
        )

    def handle(request):
        path = request.url.path
        if path.endswith("openid-configuration"):
            return httpx.Response(
                200,
                json={
                    "issuer": config["issuer"],
                    "authorization_endpoint": config["issuer"] + "/authorize",
                    "token_endpoint": config["issuer"] + "/token",
                    "jwks_uri": config["issuer"] + "/jwks",
                },
            )
        if path == "/jwks":
            return httpx.Response(200, json={"keys": [public]})
        if path == "/token":
            body = parse_qs(request.content.decode())
            assert request.headers["authorization"].startswith("Basic ")
            if body["grant_type"] == ["authorization_code"]:
                assert body.get("code_verifier")
            return httpx.Response(200, json={"id_token": signed(), "refresh_token": "upstream-refresh"})
        return httpx.Response(404)

    original = httpx.Client
    monkeypatch.setattr(httpx, "Client", lambda **kwargs: original(transport=httpx.MockTransport(handle), **kwargs))
    services.identity.configure(config)
    return config, state, signed


def start(services, state, client="app", verifier=None):
    verifier = verifier or secrets.token_urlsafe(32)
    result = services.identity.start(client, challenge(verifier) if client == "app" else None)
    query = parse_qs(urlsplit(result["authorization_url"]).query)
    state["nonce"] = query["nonce"][0]
    assert query["code_challenge_method"] == ["S256"]
    return query["state"][0], verifier


def test_oidc_app_web_allowlist_and_replay(services, provider):
    config, state, _ = provider
    identity = services.identity
    flow, verifier = start(services, state)
    client, code = identity.callback(flow, "provider-code")
    assert client == "app"
    with pytest.raises(ValueError, match="校验"):
        identity.exchange(code, secrets.token_urlsafe(32))
    device = identity.exchange(code, verifier)
    assert services.auth.session(device["session_token"])["auth_source"] == "oidc"
    with pytest.raises(ValueError, match="已使用"):
        identity.exchange(code, verifier)
    renewed = identity.renew(device["refresh_token"], secrets.token_urlsafe(24))
    assert renewed["device_id"] == device["device_id"]
    state["sub"] = "outsider"
    flow, _ = start(services, state)
    with pytest.raises(ValueError, match="访问权限"):
        identity.callback(flow, "provider-code")
    state["groups"] = ["media-admin"]
    flow, _ = start(services, state, "web")
    with pytest.raises(ValueError, match="浏览器"):
        identity.callback(flow, "provider-code", "wrong-cookie")
    client, session = identity.callback(flow, "provider-code", flow)
    assert client == "web"
    assert services.auth.session(session[0])["external_user_id"] == config["issuer"] + "#outsider"
    with pytest.raises(ValueError):
        identity.callback(flow, "provider-code", flow)
    state["groups"] = []
    with pytest.raises(ValueError, match="访问权限"):
        identity.renew(renewed["refresh_token"], secrets.token_urlsafe(24))


def test_oidc_claim_validation_and_config_secrets(services, provider):
    config, state, signed = provider
    identity = services.identity
    private = identity.config(True)
    discovery = identity.discovery()
    assert "client_secret" not in identity.config()
    assert "secret_blob" not in identity.config()
    assert "client-secret" not in services.db.setting("oidc_config")["secret_blob"]
    for overrides in (
        {"iss": "https://wrong.test"},
        {"aud": "other"},
        {"exp": 1},
        {"nonce": "wrong"},
        {"aud": ["imagefind", "other"]},
        {"azp": "other"},
    ):
        with pytest.raises(ValueError):
            identity._claims(signed(**overrides), private, discovery, state["nonce"])
    with pytest.raises(ValueError):
        identity._claims("malformed-token", private, discovery, state["nonce"])
    other_key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    forged = jwt.encode(
        {"iss": config["issuer"], "aud": config["client_id"], "sub": "admin-subject"},
        other_key,
        algorithm="RS256",
        headers={"kid": "signing-key"},
    )
    with pytest.raises(ValueError):
        identity._claims(forged, private, discovery, state["nonce"])
    with pytest.raises(ValueError):
        identity.configure({**config, "allowed_subjects": [], "allowed_groups": []})
    with pytest.raises(ValueError):
        identity.start("app", "bad-challenge")
    device = identity.create_device(password="synthetic-password-123")
    identity.configure({**config, "enabled": False, "client_secret": None})
    assert identity.config(True)["client_secret"] == "client-secret"
    assert services.auth.session(device["session_token"]) is not None


def test_device_http_contract_and_protected_settings(tmp_path):
    import asyncio

    app, _, _, _ = _app(tmp_path)
    app.state.services.auth.setup("synthetic-password-123")

    async def scenario():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            methods = await client.get("/api/v1/auth/methods")
            assert methods.json() == {"password": True, "oidc": {"enabled": False, "name": "统一登录"}}
            assert (await client.get("/api/v1/auth/oidc/config")).status_code == 401
            login = await client.post(
                "/api/v1/auth/device/login", json={"password": "synthetic-password-123", "remember_device": True}
            )
            assert login.status_code == 200
            device = login.json()
            assert "HttpOnly" in login.headers["set-cookie"]
            headers = {"X-CSRF-Token": device["csrf_token"]}
            assert (await client.get("/api/v1/auth/oidc/config")).status_code == 200
            assert (await client.put("/api/v1/auth/oidc/config", json={"enabled": False})).status_code == 403
            saved = await client.put("/api/v1/auth/oidc/config", headers=headers, json={"enabled": False})
            assert saved.status_code == 200
            response = await client.post(
                "/api/v1/auth/device/refresh",
                json={"refresh_token": device["refresh_token"], "request_id": secrets.token_urlsafe(24)},
            )
            assert response.status_code == 200
            refreshed = response.json()
            assert (await client.get("/api/v1/auth/me")).json()["authenticated"] is True
            revoked = await client.post(
                "/api/v1/auth/device/revoke", json={"refresh_token": refreshed["refresh_token"]}
            )
            assert revoked.status_code == 200
            assert (await client.get("/api/v1/auth/oidc/config")).status_code == 401

    asyncio.run(scenario())
