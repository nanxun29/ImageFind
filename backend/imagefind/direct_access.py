from __future__ import annotations

import base64
import math
import mimetypes
from pathlib import PurePosixPath

from .database import Database
from .openlist_native import OpenListNativeService
from .remote import AlistClient, safe_relative_path
from .sources import SourceService


class DirectAccessUnavailable(RuntimeError):
    pass


class DirectAccessService:
    """Resolve OpenList control-plane links without proxying media bytes."""

    def __init__(
        self,
        db: Database,
        sources: SourceService,
        openlist_native: OpenListNativeService,
    ):
        self.db = db
        self.sources = sources
        self.openlist_native = openlist_native

    @staticmethod
    def _encrypted_size(plain_size: int) -> int:
        return 32 + plain_size + math.ceil(plain_size / 65536) * 16

    def _video(self, video_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT id,source_id,source_key,display_name,size_bytes,content_sha256,available,"
                "storage_backend,physical_path,physical_size_bytes FROM videos WHERE id=?",
                (video_id,),
            ).fetchone()
        if not row or not row["available"]:
            raise KeyError(video_id)
        return dict(row)

    @staticmethod
    def _client(source: dict, *, root_path: str) -> AlistClient:
        config = source.get("config", {})
        base_url = str(config.get("base_url") or "")
        if not base_url:
            raise RuntimeError("OpenList API 地址为空")
        return AlistClient(
            base_url,
            config.get("username", ""),
            source.get("secrets", {}).get("password", ""),
            root_path=root_path,
            verify_tls=config.get("verify_tls", True),
        )

    def resolve(self, video_id: str, purpose: str) -> dict:
        if purpose not in {"playback", "download"}:
            raise ValueError("不支持的直连用途")
        video = self._video(video_id)
        try:
            source = self.sources.get(video["source_id"])
        except KeyError as exc:
            raise DirectAccessUnavailable("视频来源不存在") from exc
        config = source.get("config", {})
        if source.get("kind") != "webdav" or config.get("driver") != "alist":
            raise DirectAccessUnavailable("该视频来源不支持云盘直连")
        mode = config.get("mode")
        if mode not in {"direct", "encrypted"}:
            raise DirectAccessUnavailable("该 OpenList 来源未启用直连模式")

        native = video.get("storage_backend") == "openlist_native" and video.get("physical_path")
        if native:
            key = safe_relative_path(str(video["physical_path"]), allow_empty=False)
            access = self.openlist_native.client(video["source_id"], source).raw_access(key)
        else:
            key = safe_relative_path(str(video["source_key"]), allow_empty=False)
            if mode == "encrypted":
                key = self.sources.rclone.encode_crypt_path(source, key)
            if mode == "encrypted":
                root_path = config.get("openlist_target_path") or config.get("root_path") or ""
            else:
                root_path = config.get("root_path") or ""
            client = self._client(source, root_path=str(root_path))
            try:
                access = client.raw_access(key)
            finally:
                client.close()

        plain_size = int(video.get("size_bytes") or 0)
        if plain_size <= 0:
            raise DirectAccessUnavailable("视频长度无效，无法建立直连")
        content_type = mimetypes.guess_type(str(video["display_name"]))[0] or "application/octet-stream"
        physical_size = int(video.get("physical_size_bytes") or 0)
        upstream_size = int(access.get("size") or 0)
        if mode == "encrypted":
            expected = self._encrypted_size(plain_size)
            if not native and physical_size == plain_size:
                physical_size = 0
            if any(size and size != expected for size in (physical_size, upstream_size)):
                raise DirectAccessUnavailable("加密媒体密文大小与目录记录不一致，请刷新来源后重试")
            physical_size = expected
        result = {
            "transport": "direct",
            "purpose": purpose,
            "encoding": "identity" if mode == "direct" else "rclone-crypt-v1",
            "url": access["url"],
            "headers": access.get("headers") or {},
            "file_name": PurePosixPath(str(video["display_name"])).name,
            "content_type": content_type,
            "plaintext_size": plain_size,
            "ciphertext_size": physical_size or upstream_size or plain_size,
            "sha256": video.get("content_sha256") or None,
            "refreshable": True,
            "crypt": None,
        }
        if mode == "encrypted":
            secret = source.get("secrets", {})
            data_key = self.sources.rclone.crypt_data_key(
                str(secret.get("crypt_password") or ""),
                str(secret.get("crypt_salt") or ""),
            )
            result["crypt"] = {
                "data_key_b64": base64.b64encode(data_key).decode("ascii"),
                "header_bytes": 32,
                "plaintext_chunk_bytes": 65536,
                "ciphertext_overhead_bytes": 16,
            }
        return result
