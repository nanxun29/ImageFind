from __future__ import annotations

import hashlib
import importlib.util
import io
import json
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[1]


def module(name):
    spec = importlib.util.spec_from_file_location(name, ROOT / "scripts" / "ci" / f"{name}.py")
    result = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(result)
    return result


def test_checksum_manifest_includes_nested_payload_and_source_identity(tmp_path, monkeypatch):
    payload = tmp_path / "nested" / "package.tar.gz"
    payload.parent.mkdir()
    payload.write_bytes(b"release content")
    monkeypatch.setenv("GITHUB_SHA", "a" * 40)
    monkeypatch.setenv("GITHUB_RUN_ID", "123")
    monkeypatch.setattr("sys.argv", ["checksums.py", str(tmp_path)])
    checksums = module("checksums")
    checksums.main()
    first = (tmp_path / "SHA256SUMS.txt").read_text()
    assert f"{hashlib.sha256(payload.read_bytes()).hexdigest()}  nested/package.tar.gz\n" in first
    assert json.loads((tmp_path / "BUILD.json").read_text())["commit"] == "a" * 40
    assert "  SHA256SUMS.txt" not in first
    checksums.main()
    assert (tmp_path / "SHA256SUMS.txt").read_text() == first


def test_failed_tool_verification_preserves_previous_file_and_removes_partial(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    monkeypatch.setattr(tools.urllib.request, "urlopen", lambda *_args, **_kwargs: io.BytesIO(b"wrong"))
    destination = tmp_path / "fnpack"
    destination.write_bytes(b"previous verified tool")
    with pytest.raises(ValueError, match="Checksum mismatch"):
        tools.download("https://example.com/fnpack", "0" * 64, destination)
    assert destination.read_bytes() == b"previous verified tool"
    assert not destination.with_suffix(".part").exists()


def test_verified_tool_download_is_committed_atomically(tmp_path, monkeypatch):
    tools = module("prepare-fnos-tools")
    payload = b"verified tool"
    monkeypatch.setattr(tools.urllib.request, "urlopen", lambda *_args, **_kwargs: io.BytesIO(payload))
    destination = tmp_path / "nested" / "fnpack"
    tools.download("https://example.com/fnpack", hashlib.sha256(payload).hexdigest(), destination)
    assert destination.read_bytes() == payload
    assert not destination.with_suffix(".part").exists()
