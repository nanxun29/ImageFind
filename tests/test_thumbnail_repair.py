import shutil
import subprocess
from contextlib import nullcontext
from types import SimpleNamespace as NS

import pytest
from imagefind.media import MediaInput
from imagefind.thumbnail_repair import ThumbnailRepair
from PIL import Image


def test_range_budget():
    repair = ThumbnailRepair(None)
    repair.budgets["x"] = 100
    assert not repair.allow_range("x", "bytes=0-", 200, "")
    assert not repair.allow_range("x", "bytes=1-", 206, "bytes 0-99/500")
    assert repair.allow_range("x", "bytes=0-", 206, "bytes 0-99/500")
    assert repair.consume("x", 80)
    assert not repair.consume("x", 21)
    assert not repair.consume("expired", 1)


@pytest.mark.skipif(not shutil.which("ffmpeg"), reason="requires ffmpeg")
def test_restore_existing_frame(tmp_path):
    source = tmp_path / "video.mp4"
    subprocess.run(["ffmpeg", "-v", "error", "-f", "lavfi", "-i", "color=red:s=640x360:d=2", str(source)], check=True)
    target = tmp_path / "v" / "frame.webp"
    frame = dict(id="f", video_id="v", timestamp_ms=900, thumbnail_path=str(target))
    app = NS(
        settings=NS(thumbnails_dir=tmp_path),
        resources=NS(policy=lambda: NS(disk_reserve_gb=0)),
        covers=NS(video=lambda _: dict(available=True, source_kind="local")),
        media=NS(
            input_for=lambda _: MediaInput(str(source)),
            ffmpeg_path=lambda: "ffmpeg",
            _run=lambda args, timeout: subprocess.run(args, timeout=timeout, check=True),
        ),
        db=NS(read=lambda: nullcontext(NS(execute=lambda *_: NS(fetchone=lambda: True)))),
    )
    repair = ThumbnailRepair(app)
    repair.request(frame)
    repair.request(frame)
    assert len(repair.visible) == 1
    repair.restore(frame)
    with Image.open(target) as result:
        assert result.size == (480, 270)
        assert result.format == "WEBP"
    source.unlink()
    repair.restore(frame)
