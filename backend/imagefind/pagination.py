"""Small versioned cursors; never accept SQL fragments from a client."""

import base64
import json


def encode_cursor(kind: str, values: list) -> str:
    return base64.urlsafe_b64encode(json.dumps([1, kind, values], separators=(",", ":")).encode()).decode().rstrip("=")


def decode_cursor(cursor: str, kind: str, length: int) -> list:
    try:
        if len(cursor) > 2048:
            raise ValueError
        version, stored_kind, values = json.loads(base64.urlsafe_b64decode(cursor + "=" * (-len(cursor) % 4)))
        if version != 1 or stored_kind != kind or not isinstance(values, list) or len(values) != length:
            raise ValueError
        return values
    except (ValueError, TypeError, UnicodeError) as exc:
        raise ValueError("分页游标无效，请刷新") from exc
