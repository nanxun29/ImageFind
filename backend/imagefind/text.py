from __future__ import annotations

import re
import unicodedata

try:
    from zhconv import convert as _zh_convert
except ImportError:  # pragma: no cover - source checkouts may omit release-only wheels
    _zh_convert = None

_WORD = re.compile(r"[a-z0-9]+(?:['_-][a-z0-9]+)*", re.IGNORECASE)
_CJK = re.compile(r"[\u3400-\u4dbf\u4e00-\u9fff]+")


def normalize_text(value: str) -> str:
    return unicodedata.normalize("NFKC", value).strip().lower()


def search_tokens(value: str) -> list[str]:
    """Generate stable English tokens and overlapping CJK 1-3 grams.

    FTS5's stock tokenizer does not segment Chinese. Overlapping grams keep the
    package self-contained and make names/OCR searchable without a native tokenizer.
    """
    normalized = normalize_text(value)
    tokens: list[str] = []
    tokens.extend(match.group(0) for match in _WORD.finditer(normalized))
    for match in _CJK.finditer(normalized):
        chunk = match.group(0)
        if len(chunk) == 1:
            tokens.append(chunk)
            continue
        for width in (2, 3):
            tokens.extend(chunk[i : i + width] for i in range(len(chunk) - width + 1))
    return list(dict.fromkeys(tokens))


def chinese_variants(value: str) -> list[str]:
    """Return normalized simplified/traditional query variants.

    Conversion happens at query time so existing indexed text becomes
    searchable immediately after an upgrade and never needs an expensive AI
    re-index.
    """
    normalized = normalize_text(value)
    variants = [normalized]
    if normalized and _zh_convert is not None:
        variants.extend((_zh_convert(normalized, "zh-cn"), _zh_convert(normalized, "zh-tw")))
    return list(dict.fromkeys(item for item in variants if item))


def fts_query(value: str) -> str:
    tokens = search_tokens(value)
    return " OR ".join(f'"{token.replace(chr(34), chr(34) * 2)}"' for token in tokens)
