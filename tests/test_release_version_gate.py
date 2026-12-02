"""The package preflight must fail before assembling an unusable FPK."""
from pathlib import Path
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]


def test_release_version_gate_rejects_stale_backend(tmp_path):
    files = ["scripts/ci/check-release-versions.py", "pyproject.toml", "backend/imagefind/__init__.py", "frontend/package.json", "fnos/manifest"]
    for name in files:
        target = tmp_path / name
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(ROOT / name, target)
    command = [sys.executable, str(tmp_path / files[0])]
    valid = subprocess.run(command, capture_output=True, text=True)
    assert valid.returncode == 0, valid.stderr
    (tmp_path / "backend/imagefind/__init__.py").write_text('__version__ = "0.5.75"\n', encoding="utf-8")
    stale = subprocess.run(command, capture_output=True, text=True)
    assert stale.returncode != 0
    assert "Release version mismatch" in stale.stderr
