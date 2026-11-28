"""Fetch the pinned public tools needed for a clean Linux fnOS build."""
from __future__ import annotations

import hashlib
import http.client
import ssl
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOWNLOADS = (
    (
        "https://static2.fnnas.com/fnpack/fnpack-1.2.3-linux-amd64",
        "54b97fa7b70968c4d05c79840f5daeff508957d0bb2062fdb0376d00d9615c93",
        ".tools/fnpack",
    ),
    (
        "https://github.com/astral-sh/python-build-standalone/releases/download/20261124/"
        "cpython-3.12.16%2B20261124-x86_64-unknown-linux-gnu-install_only.tar.gz",
        "6774c7f49ee21c1723f7ac91961a5bf9f3ee3ae6e4d82ff58bd358958b546461",
        "vendor/python312-linux-x86_64.tar.gz",
    ),
)


def _download_once(url: str, expected: str, destination: Path) -> None:
    destination.parent.mkdir(parents=True, exist_ok=True)
    temporary = destination.with_suffix(destination.suffix + ".part")
    try:
        request = urllib.request.Request(url, headers={"User-Agent": "ImageFind-CI"})
        digest = hashlib.sha256()
        with urllib.request.urlopen(request, timeout=30) as response, temporary.open("wb") as output:
            while chunk := response.read(1024 * 1024):
                digest.update(chunk)
                output.write(chunk)
        if digest.hexdigest() != expected:
            raise ValueError(f"Checksum mismatch: {destination.name}")
        temporary.replace(destination)
    finally:
        temporary.unlink(missing_ok=True)


def download(url: str, expected: str, destination: Path) -> None:
    if destination.is_file():
        with destination.open("rb") as source:
            if hashlib.file_digest(source, "sha256").hexdigest() == expected:
                return
    for attempt in range(4):
        try:
            _download_once(url, expected, destination)
            return
        except (
            urllib.error.URLError, TimeoutError, ConnectionError, ssl.SSLError, http.client.IncompleteRead
        ) as error:
            if isinstance(error, urllib.error.HTTPError) and error.code not in {408, 429, 500, 502, 503, 504}:
                raise
            if attempt == 3:
                raise
            print(f"Transient download failure for {destination.name}; retrying ({attempt + 1}/3)", flush=True)
            time.sleep(2 ** attempt)


def main() -> None:
    for url, expected, relative in DOWNLOADS:
        path = ROOT / relative
        download(url, expected, path)
        if relative == ".tools/fnpack":
            path.chmod(0o755)
        print(f"Verified {relative}: {expected}")


if __name__ == "__main__":
    main()
