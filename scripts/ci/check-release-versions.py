"""Reject a release whose runtime would fail fnOS' version check."""
import ast
import json
from pathlib import Path
import re
import tomllib

root = Path(__file__).resolve().parents[2]
expected = tomllib.loads(
    (root / "pyproject.toml").read_text(encoding="utf-8")
)["project"]["version"]
tree = ast.parse((root / "backend/imagefind/__init__.py").read_text(encoding="utf-8"))
backend = next(
    ast.literal_eval(node.value)
    for node in tree.body
    if isinstance(node, ast.Assign)
    and any(
        isinstance(target, ast.Name) and target.id == "__version__"
        for target in node.targets
    )
)
versions = {
    "backend": backend,
    "frontend": json.loads((root / "frontend/package.json").read_text(encoding="utf-8"))["version"],
}
if any(value != expected for value in versions.values()):
    raise SystemExit(f"Release version mismatch: project={expected}, components={versions}")
manifest = re.search(
    r"^version\s*=\s*(\S+)",
    (root / "fnos/manifest").read_text(encoding="utf-8"),
    re.MULTILINE,
)[1]
major, minor, patch = expected.split('.')
encoded = f"{major}.{minor}.{int(patch) * 100000}"
if manifest not in {expected, encoded}:
    raise SystemExit(f"fnOS base version mismatch: {manifest}; expected {expected} or {encoded}")
print(f"Release versions verified: {expected}")
