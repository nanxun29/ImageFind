"""Shared discovery and transport media types; decoding validates image contents."""

import mimetypes
from pathlib import Path

IMAGE_MIMES = {
    ".jpg": "image/jpeg",
    ".jpeg": "image/jpeg",
    ".png": "image/png",
    ".webp": "image/webp",
    ".gif": "image/gif",
    ".bmp": "image/bmp",
    ".tif": "image/tiff",
    ".tiff": "image/tiff",
    ".heic": "image/heic",
    ".heif": "image/heif",
}
IMAGE_EXTENSIONS = frozenset(IMAGE_MIMES)


def media_type(filename: str) -> str:
    return "image" if Path(filename).suffix.lower() in IMAGE_EXTENSIONS else "video"


def content_type(filename: str) -> str:
    return (
        IMAGE_MIMES.get(Path(filename).suffix.lower())
        or mimetypes.guess_type(filename)[0]
        or "application/octet-stream"
    )
