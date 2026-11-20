import shutil

import pytest
from imagefind.config import Settings
from imagefind.media import MediaInput, MediaService
from imagefind.media_types import content_type, media_type
from imagefind.sources import LocalConnector
from PIL import Image, UnidentifiedImageError


@pytest.mark.parametrize("suffix", ["jpg", "png", "webp", "gif", "bmp", "tiff"])
def test_still_preview_and_source_preservation(tmp_path, suffix):
    source = tmp_path / f"original.{suffix}"
    Image.new("RGB", (80, 160), "red").save(source)
    original = source.read_bytes()
    service = MediaService(Settings(data_dir=tmp_path / "data"))
    temporary, frames, probe = service.extract_image(MediaInput(str(source)), tmp_path / "preview")
    try:
        assert probe["duration_ms"] is None
        assert (probe["width"], probe["height"]) == (80, 160)
        assert len(frames) == 1 and frames[0].timestamp_ms == 0
        assert (tmp_path / "preview/image-preview.webp").is_file()
        assert source.read_bytes() == original
    finally:
        shutil.rmtree(temporary)


def test_scanning_mixed_media_and_rejecting_unknown_files(tmp_path):
    for name in ["photo.HEIC", "picture.jpg", "movie.mp4", "notes.txt"]:
        (tmp_path / name).write_bytes(b"fixture")
    assert {item.display_name for item in LocalConnector(str(tmp_path)).items()} == {
        "photo.HEIC",
        "picture.jpg",
        "movie.mp4",
    }
    assert media_type("photo.HEIC") == "image"
    assert content_type("photo.HEIC") == "image/heic"


def test_invalid_image_does_not_publish_preview(tmp_path):
    source = tmp_path / "bad.jpg"
    source.write_bytes(b"not an image")
    with pytest.raises(UnidentifiedImageError):
        MediaService(Settings(data_dir=tmp_path / "data")).extract_image(MediaInput(str(source)), tmp_path / "preview")
    assert not (tmp_path / "preview/image-preview.webp").exists()


def test_preview_applies_orientation(tmp_path):
    source = tmp_path / "rotated.jpg"
    exif = Image.Exif()
    exif[274] = 6
    Image.new("RGB", (80, 160)).save(source, exif=exif)
    temporary, _, probe = MediaService(Settings(data_dir=tmp_path / "data")).extract_image(
        MediaInput(str(source)), tmp_path / "preview"
    )
    try:
        assert (probe["width"], probe["height"]) == (160, 80)
    finally:
        shutil.rmtree(temporary)


def test_heif_decode_preserves_original(tmp_path):
    import pillow_heif

    pillow_heif.register_heif_opener()
    source = tmp_path / "photo.heic"
    Image.new("RGB", (96, 64), "blue").save(source, format="HEIF")
    original = source.read_bytes()
    temporary, frames, probe = MediaService(Settings(data_dir=tmp_path / "data")).extract_image(
        MediaInput(str(source)), tmp_path / "preview"
    )
    try:
        assert probe["container"] == "HEIF"
        assert len(frames) == 1 and source.read_bytes() == original
    finally:
        shutil.rmtree(temporary)


def test_media_routes_opt_in_without_changing_video_defaults(monkeypatch):
    import asyncio

    import httpx
    from fastapi import FastAPI
    from imagefind import api

    app = FastAPI()
    app.include_router(api.router)
    app.dependency_overrides[api.services] = lambda: object()
    app.dependency_overrides[api.require_auth] = lambda: {"kind": "admin"}

    def rows(**kwargs):
        return [{"id": kwargs["media_type"]}]

    monkeypatch.setattr(api, "_videos", rows)

    async def run():
        async with httpx.AsyncClient(transport=httpx.ASGITransport(app=app), base_url="http://test") as client:
            assert (await client.get("/api/v1/media")).json() == [{"id": "all"}]
            assert (await client.get("/api/v1/media?media_type=image")).json() == [{"id": "image"}]
            assert (await client.get("/api/v1/videos")).json() == [{"id": "video"}]
            assert (await client.get("/api/v1/media?media_type=unknown")).status_code == 422

    asyncio.run(run())


def test_image_index_skips_video_tools_and_keeps_browsable_preview(tmp_path, monkeypatch):
    from contextlib import contextmanager
    from types import SimpleNamespace

    from imagefind import indexer as module

    source = tmp_path / "still.png"
    Image.new("RGB", (100, 200)).save(source)
    video = dict(
        id="photo",
        source_id="source",
        source_key="still.png",
        source_kind="local",
        display_name="still.png",
        location=str(source),
        available=1,
        media_type="image",
    )
    statements = []

    class Connection:
        def execute(self, sql, args=()):
            statements.append((sql, args))
            return SimpleNamespace(fetchone=lambda: video, fetchall=lambda: [])

    @contextmanager
    def connection():
        yield Connection()

    db = SimpleNamespace(read=connection, critical_transaction=connection)
    jobs = SimpleNamespace(update=lambda *a: None, checkpoint=lambda *a: None, _cancel_requested=lambda *a: False)
    media = MediaService(Settings(data_dir=tmp_path / "data"))

    def forbidden(*args, **kwargs):
        raise AssertionError("Images must not use FFmpeg or subtitle extraction")

    media.probe = media.extract_frames = media.extract_embedded_subtitles = forbidden
    monkeypatch.setattr(module, "recognition_config", lambda _: dict(visual=False, ocr=False, faces=False))
    engine = module.Indexer(
        db,
        jobs,
        media,
        SimpleNamespace(status=lambda: {"visual_ready": False}),
        SimpleNamespace(ready=lambda: False),
        SimpleNamespace(ready=lambda: False),
        None,
        tmp_path / "previews",
        0.5,
    )
    engine.index("job", "photo")
    assert (tmp_path / "previews/photo/image-preview.webp").is_file()
    assert any("INSERT INTO frames" in sql for sql, _ in statements)
    updates = [args for sql, args in statements if "UPDATE videos SET duration_ms=" in sql]
    assert updates and updates[0][0] is None


@pytest.mark.parametrize("valid", [False, True])
def test_source_removal_proof_requires_remote_full_hash(tmp_path, valid):
    import hashlib
    from contextlib import contextmanager
    from types import SimpleNamespace

    from fastapi import HTTPException
    from imagefind.direct_transfer_api import verify_transfer_content

    source = tmp_path / "remote-original"
    source.write_bytes(b"remote verified original")
    expected = hashlib.sha256(source.read_bytes()).hexdigest()
    writes = []
    video = dict(
        id="media",
        source_id="source",
        source_key="photo.jpg",
        source_kind="local",
        fingerprint="version",
        storage_backend="legacy_webdav",
    )

    class Connection:
        def execute(self, sql, args=()):
            if sql.startswith("UPDATE"):
                writes.append(args)
            return SimpleNamespace(fetchone=lambda: video, rowcount=1)

    @contextmanager
    def connection():
        yield Connection()

    app = SimpleNamespace(
        db=SimpleNamespace(read=connection, transaction=connection),
        openlist_native=None,
        sources=SimpleNamespace(
            connector=lambda _: SimpleNamespace(item=lambda _: SimpleNamespace(fingerprint="version"))
        ),
        media=SimpleNamespace(
            acquire_input=lambda _: SimpleNamespace(input=MediaInput(str(source)), close=lambda: None)
        ),
    )
    service = SimpleNamespace(
        app=app,
        row=lambda *_: dict(plaintext_size=source.stat().st_size, plaintext_sha256=expected if valid else "0" * 64),
        status=lambda *_: dict(organization_status="completed", video_id="media"),
    )
    if valid:
        proof = verify_transfer_content("task", service, {})
        assert proof["verified"] and proof["sha256"] == expected and proof["fingerprint"] == "version"
        assert len(writes) == 1
    else:
        with pytest.raises(HTTPException) as error:
            verify_transfer_content("task", service, {})
        assert error.value.status_code == 409 and not writes
