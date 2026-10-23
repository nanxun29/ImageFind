import sqlite3
from contextlib import contextmanager
from types import SimpleNamespace

import pytest
from imagefind.api import OidcConfigBody
from imagefind.identity import IdentityService
from imagefind.security import SecretStore


def test_oidc_options_preserve_issuer_and_allow_optional_scopes(tmp_path, monkeypatch):
    conn = sqlite3.connect(":memory:")
    conn.executescript(
        "CREATE TABLE sessions(auth_source TEXT); CREATE TABLE device_sessions(auth_source TEXT); "
        "CREATE TABLE oidc_flows(code_hash TEXT);"
    )
    values = {}

    @contextmanager
    def transaction():
        with conn:
            yield conn

    db = SimpleNamespace(
        setting=lambda key, fallback=None: values.get(key, fallback),
        set_setting=lambda key, value: values.update({key: value}),
        transaction=transaction,
    )
    service = IdentityService(db, SimpleNamespace(clear_auth_cache=lambda: None), SecretStore(tmp_path / "key"))
    monkeypatch.setattr(service, "discovery", lambda config: {})
    config = OidcConfigBody(
        enabled=True,
        issuer="https://identity.test/",
        external_url="http://127.0.0.1:8765/",
        client_id="imagefind",
        allowed_subjects=["admin"],
        scopes="openid profile",
    ).model_dump()
    try:
        saved = service.configure(config)
        assert saved["issuer"] == "https://identity.test/"
        assert saved["external_url"] == "http://127.0.0.1:8765"
        assert saved["scopes"] == "openid profile"
        assert "client_secret" not in saved
        with pytest.raises(ValueError, match="openid"):
            service.configure({**config, "scopes": "profile email"})
        assert OidcConfigBody().scopes == "openid profile email offline_access"
        assert not service.allowed(
            {"sub": "other", "groups": [{"untrusted": "group"}]},
            {"allowed_subjects": [], "allowed_groups": ["admin"], "groups_claim": "groups"},
        )
    finally:
        conn.close()
