import subprocess

import pytest
from imagefind.config import Settings
from imagefind.diagnostics import ObservabilityMiddleware
from imagefind.media import MediaInput, MediaService
from imagefind.runtime import AIDependencyManager


def test_decoder_error_survives_verbose_progress_and_job_truncation(tmp_path, monkeypatch):
    media = MediaService(Settings(data_dir=tmp_path))
    stderr = (
        "frame=1 progress\n" * 200
        + "Decode error rate 0.795 exceeds maximum 0.666\nConversion failed!\n"
        + "frame=24 progress\n" * 200
    ).encode()

    def fail(*args, **kwargs):
        raise subprocess.CalledProcessError(69, args[0], stderr=stderr)

    monkeypatch.setattr(subprocess, "run", fail)
    with pytest.raises(RuntimeError) as error:
        media._run(["ffmpeg"])
    assert "69" in str(error.value) and "Decode error rate" in str(error.value)
    assert len(str(error.value)) < 1000


def test_failed_frame_extraction_removes_only_its_temporary_directory(tmp_path, monkeypatch):
    media = MediaService(Settings(data_dir=tmp_path))
    frames = tmp_path / "frames"
    frames.mkdir()
    (frames / "frame-1.jpg").write_bytes(b"partial")
    original = tmp_path / "original.mp4"
    original.write_bytes(b"original")
    monkeypatch.setattr("imagefind.media.tempfile.mkdtemp", lambda **kwargs: str(frames))
    monkeypatch.setattr(media, "_run", lambda *_: (_ for _ in ()).throw(RuntimeError("decode failed")))
    with pytest.raises(RuntimeError):
        media.extract_frames(MediaInput(str(original)), 1000)
    assert not frames.exists()
    assert original.read_bytes() == b"original"


def test_runtime_validation_reports_import_failure(tmp_path, monkeypatch):
    manager = AIDependencyManager(Settings(data_dir=tmp_path))
    monkeypatch.setattr(
        subprocess,
        "run",
        lambda *args, **kwargs: subprocess.CompletedProcess(args[0], 1, "", "ImportError: missing dependency"),
    )
    with pytest.raises(RuntimeError, match="ImportError: missing dependency"):
        manager._validate(tmp_path, "visual", {})


def test_direct_https_media_allowed_without_external_scripts():
    policy = dict(ObservabilityMiddleware.SECURITY_HEADERS)[b"content-security-policy"].decode()
    assert "media-src 'self' blob: https:" in policy
    assert "connect-src 'self' https:" in policy
    assert "script-src 'self' 'unsafe-inline';" in policy
