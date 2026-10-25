"""Encrypted aria2 proxy preferences, independent from AI downloads."""

from urllib.parse import urlsplit


class DownloadProxy:
    def __init__(self, db, secrets):
        self.db, self.secrets = db, secrets

    def key(self, task_id=None):
        return "download_proxy:" + (task_id or "global")

    def read(self, task_id=None, private=False):
        raw = self.db.setting(self.key(task_id), {})
        value = {
            k: raw.get(k, default)
            for k, default in [("mode", "inherit"), ("enabled", False), ("url", ""), ("username", "")]
        }
        value["has_password"] = bool(raw.get("password_blob"))
        if private and raw.get("password_blob"):
            value["password"] = self.secrets.decrypt_json(raw.get("password_blob")).get("password", "")
        return value

    def save(self, body, task_id=None):
        previous = self.db.setting(self.key(task_id), {})
        value = {
            **previous,
            **{k: v for k, v in body.items() if k in {"mode", "enabled", "url", "username"} and v is not None},
        }
        mode = value.get("mode", "inherit")
        if mode not in {"inherit", "direct", "custom"}:
            raise ValueError("代理模式无效")
        url = str(value.get("url") or "").strip().rstrip("/")
        if url:
            parsed = urlsplit(url)
            try:
                valid = (
                    parsed.scheme == "http"
                    and parsed.hostname
                    and parsed.port is not None
                    and not parsed.username
                    and not parsed.password
                    and parsed.path in {"", "/"}
                    and not parsed.query
                    and not parsed.fragment
                )
            except ValueError:
                valid = False
            if not valid or any(c.isspace() for c in url):
                raise ValueError("请输入 http://主机:端口，用户名和密码请单独填写")
        if (mode == "custom" if task_id else value.get("enabled")) and not url:
            raise ValueError("启用代理时必须填写代理地址")
        value["url"] = url
        if body.get("clear_password"):
            value.pop("password_blob", None)
        if body.get("password") is not None:
            value["password_blob"] = (
                self.secrets.encrypt_json({"password": body["password"]}) if body["password"] else ""
            )
        self.db.set_setting(self.key(task_id), value)
        return self.read(task_id)

    def options(self, task_id):
        value = self.read(task_id, private=True)
        if value["mode"] == "inherit":
            value = self.read(private=True)
            enabled = value["enabled"]
        else:
            enabled = value["mode"] == "custom"
        return {
            "all-proxy": value["url"] if enabled else "",
            "all-proxy-user": value["username"] if enabled else "",
            "all-proxy-passwd": value.get("password", "") if enabled else "",
        }
