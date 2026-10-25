from copy import deepcopy

import pytest
from imagefind.download_proxy import DownloadProxy
from imagefind.security import SecretStore


class SettingsDB:
    def __init__(self):
        self.data = {}

    def setting(self, key, default=None):
        return deepcopy(self.data.get(key, default))

    def set_setting(self, key, value):
        self.data[key] = deepcopy(value)


def test_proxy_inheritance_credentials_and_switches(tmp_path):
    db = SettingsDB()
    proxy = DownloadProxy(db, SecretStore(tmp_path / "secret"))
    assert proxy.options("task")["all-proxy"] == ""
    proxy.save({"enabled": True, "url": "http://proxy.test:8080", "username": "u", "password": "private"})
    assert "private" not in str(db.data)
    assert "password" not in proxy.read()
    assert proxy.options("task")["all-proxy-passwd"] == "private"
    proxy.save({"mode": "direct"}, "task")
    assert set(proxy.options("task").values()) == {""}
    proxy.save({"mode": "custom", "url": "http://other.test:3128", "password": "task-secret"}, "task")
    proxy.save({"username": "changed"}, "task")
    assert proxy.options("task")["all-proxy-passwd"] == "task-secret"
    proxy.save({"clear_password": True}, "task")
    assert not proxy.read("task")["has_password"]
    proxy.save({"enabled": False})
    proxy.save({"mode": "inherit"}, "task")
    assert proxy.options("task")["all-proxy"] == ""
    proxy.save({"enabled": True})
    assert proxy.options("task")["all-proxy-passwd"] == "private"


@pytest.mark.parametrize(
    "url",
    ["socks5://proxy:1080", "http://u:p@proxy:8080", "http://proxy:99999", "http://proxy:80/path", "http://proxy :80"],
)
def test_reject_unsupported_proxy_urls(tmp_path, url):
    proxy = DownloadProxy(SettingsDB(), SecretStore(tmp_path / "secret"))
    with pytest.raises(ValueError):
        proxy.save({"mode": "custom", "url": url}, "task")
