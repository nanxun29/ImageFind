import json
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
        "CREATE TABLE oidc_flows(code_hash TEXT); "
        "CREATE TABLE settings(key TEXT PRIMARY KEY,value TEXT,updated_at TEXT);"
    )

    @contextmanager
    def transaction():
        with conn:
            yield conn

    def setting(key, fallback=None):
        row = conn.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        return json.loads(row[0]) if row else fallback

    db = SimpleNamespace(setting=setting, transaction=transaction)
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
        conn.execute("INSERT INTO sessions VALUES('oidc')")
        conn.execute("INSERT INTO sessions VALUES('local')")
        conn.commit()
        conn.executescript(
            "CREATE TRIGGER fail_cleanup BEFORE DELETE ON device_sessions "
            "BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END;"
        )
        conn.execute("INSERT INTO device_sessions VALUES('oidc')")
        conn.commit()
        with pytest.raises(sqlite3.IntegrityError, match="synthetic failure"):
            service.configure({**config, "name": "new configuration"})
        assert service.config().get("name") != "new configuration"
        assert conn.execute("SELECT count(*) FROM sessions WHERE auth_source='oidc'").fetchone()[0] == 1
        conn.execute("DROP TRIGGER fail_cleanup")
        service.configure({**config, "name": "new configuration"})
        assert service.config()["name"] == "new configuration"
        assert conn.execute("SELECT count(*) FROM sessions WHERE auth_source='oidc'").fetchone()[0] == 0
        assert conn.execute("SELECT count(*) FROM sessions WHERE auth_source='local'").fetchone()[0] == 1
        assert OidcConfigBody().scopes == "openid profile email offline_access"
        assert not service.allowed(
            {"sub": "other", "groups": [{"untrusted": "group"}]},
            {"allowed_subjects": [], "allowed_groups": ["admin"], "groups_claim": "groups"},
        )
    finally:
        conn.close()
