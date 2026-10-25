"""Stable logical directories for newly created upload tasks."""

import posixpath
from datetime import UTC, datetime

from .remote import safe_relative_path


def upload_directory(directory: str, created_at: str, content_sha256: str) -> str:
    digest = content_sha256.lower()
    if len(digest) != 64 or any(c not in "0123456789abcdef" for c in digest):
        raise ValueError("文件 SHA-256 格式无效")
    created = datetime.fromisoformat(created_at.replace("Z", "+00:00")).astimezone(UTC)
    return posixpath.join(safe_relative_path(directory), created.strftime("%Y/%m"), digest[:2])
