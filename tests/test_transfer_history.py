from pathlib import Path

import pytest
from imagefind.config import Settings
from imagefind.main import create_app


def test_download_history_cleanup_preserves_files_and_rejects_active(tmp_path: Path):
    settings = Settings(data_dir=tmp_path / "data", embedding_backend="hash", upload_reserve_gb=0)
    settings.prepare()
    app = create_app(settings)
    services = app.state.services
    media = tmp_path / "media"
    media.mkdir()
    source = services.sources.add_local("test", str(media))
    services.storage.set_writable(source, True)
    download = services.downloads.create("https://example.com/video.mp4", source)
    key = download["id"]
    with pytest.raises(ValueError, match="已结束"):
        services.downloads.clear_history(key)
    assert [task["id"] for task in services.downloads.list()] == [key]
    with services.db.read() as conn:
        staging = Path(conn.execute("SELECT staging_path FROM downloads WHERE id=?", (key,)).fetchone()["staging_path"])
    partial = staging / "video.mp4"
    partial.write_bytes(b"partial")
    final = media / "video.mp4"
    final.write_bytes(b"completed-media")
    services.downloads._set_status(key, "completed")
    services.downloads.clear_history(key)
    services.downloads.clear_history(key)  # idempotent
    assert services.downloads.list() == []
    assert services.downloads.get(key)["status"] == "completed"
    assert partial.read_bytes() == b"partial"
    assert final.read_bytes() == b"completed-media"
    services.db.initialize()  # upgrade/reopen must preserve hidden history
    assert services.downloads.list() == []
    assert final.read_bytes() == b"completed-media"
    services.downloads._set_status(key, "queued")
    assert [task["id"] for task in services.downloads.list()] == [key]
    services.db.close()
