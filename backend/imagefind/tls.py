"""Stable CA contexts, independent of dynamically replaced AI dependencies."""

from __future__ import annotations

import logging
import ssl
import sysconfig
from functools import lru_cache
from pathlib import Path

log = logging.getLogger(__name__)


class TLSInitializationError(RuntimeError):
    def __init__(self):
        super().__init__("服务端 CA 证书不可用，请检查核心运行环境后重试")


def core_ca_path() -> Path:
    # Do not import certifi: an optional AI layer can shadow that package, and
    # certifi.where() may retain a path removed during a runtime replacement.
    return Path(sysconfig.get_path("purelib")) / "certifi" / "cacert.pem"


@lru_cache(maxsize=1)
def verified_context() -> ssl.SSLContext:
    path = core_ca_path()
    try:
        # Load the bytes now. A later directory rename/unlink cannot invalidate
        # the certificates already owned by this context.
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        context.load_verify_locations(cadata=path.read_text(encoding="ascii"))
        return context
    except (OSError, UnicodeError, ssl.SSLError) as exc:
        log.error("Core CA initialization failed: path=%s type=%s", path, type(exc).__name__)
        raise TLSInitializationError() from exc


def tls_verify(enabled: bool = True) -> ssl.SSLContext | bool:
    return verified_context() if enabled else False
