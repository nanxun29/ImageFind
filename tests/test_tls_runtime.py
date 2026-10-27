import ssl
from types import SimpleNamespace

import pytest
from fastapi import HTTPException
from imagefind import tls
from imagefind.api import OidcConfigBody, oidc_config_save
from imagefind.config import Settings
from imagefind.remote_cache import RemoteMediaCache


@pytest.fixture(autouse=True)
def clear_context():
    tls.verified_context.cache_clear()
    yield
    tls.verified_context.cache_clear()


def test_context_survives_ca_file_removal_and_does_not_import_shadow_certifi(tmp_path, monkeypatch):
    ca = tmp_path / "cacert.pem"
    ca.write_bytes(tls.core_ca_path().read_bytes())
    monkeypatch.setattr(tls, "core_ca_path", lambda: ca)
    context = tls.verified_context()
    assert context.verify_mode == ssl.CERT_REQUIRED and context.check_hostname
    ca.unlink()
    assert tls.verified_context() is context
    assert context.cert_store_stats()["x509_ca"] > 0


@pytest.mark.parametrize("content", [None, "invalid certificate"])
def test_missing_or_invalid_ca_returns_clear_error(tmp_path, monkeypatch, content):
    ca = tmp_path / "cacert.pem"
    if content is not None:
        ca.write_text(content)
    monkeypatch.setattr(tls, "core_ca_path", lambda: ca)
    with pytest.raises(tls.TLSInitializationError, match="CA 证书"):
        tls.verified_context()


def test_oidc_local_certificate_error_is_503():
    def configure(_):
        raise tls.TLSInitializationError()

    app = SimpleNamespace(identity=SimpleNamespace(configure=configure))
    with pytest.raises(HTTPException) as error:
        oidc_config_save(OidcConfigBody(), app, {})
    assert error.value.status_code == 503
    assert "CA 证书" in error.value.detail


def test_remote_cache_does_not_retry_certificate_initialization(tmp_path, monkeypatch):
    settings = Settings(data_dir=tmp_path / "data", resource_disk_reserve_gb=0.5)
    settings.prepare()
    source = SimpleNamespace(remote_access=lambda *_: ("https://media.test/video.mp4", "", "", True))
    cache = RemoteMediaCache(settings, source)
    monkeypatch.setattr(tls, "core_ca_path", lambda: tmp_path / "missing.pem")

    def no_retry(_):
        pytest.fail("certificate errors must not sleep/retry")

    monkeypatch.setattr("imagefind.remote_cache.time.sleep", no_retry)
    with pytest.raises(tls.TLSInitializationError):
        cache.acquire({"id": "v", "source_id": "s", "source_key": "video.mp4", "size_bytes": 1})
    assert not cache._pins
