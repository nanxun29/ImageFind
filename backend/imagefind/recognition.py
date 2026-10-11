from __future__ import annotations

COMPONENTS = ("visual", "ocr", "faces")


def recognition_config(db) -> dict[str, bool]:
    value = db.setting("recognition_enabled", {}) if db is not None else {}
    if not isinstance(value, dict):
        value = {}
    return {key: value.get(key, True) is not False for key in COMPONENTS}
