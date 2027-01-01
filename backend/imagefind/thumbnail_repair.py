import asyncio
import logging
import re
import shutil
import time
import uuid
from collections import deque
from pathlib import Path
from threading import Lock

from PIL import Image

from .media import MediaInput

log = logging.getLogger(__name__)


class ThumbnailRepair:
    """One low-priority decoder per application. Existing frames are the work list."""

    def __init__(self, app):
        self.app = app
        self.lock = Lock()
        self.visible = {}
        self.batch = deque()
        self.cursor = None
        self.next_scan = time.monotonic() + 60
        self.budgets = {}

    def request(self, frame):
        with self.lock:
            if len(self.visible) < 512:
                self.visible[frame["id"]] = dict(frame)

    def allow_range(self, token, requested, status, content_range):
        match = re.fullmatch(r"bytes (\d+)-(\d+)/(\d+)", content_range)
        if status != 206 or not match or not requested.startswith(f"bytes={match[1]}-"):
            return False
        return int(match[1]) <= int(match[2]) < int(match[3]) and token in self.budgets

    def consume(self, token, size):
        with self.lock:
            if self.budgets.get(token, 0) < size:
                return False
            self.budgets[token] -= size
            return True

    def step(self):
        app = self.app
        with self.lock:
            visible = bool(self.visible)
        if not visible and time.monotonic() < self.next_scan:
            return 1
        if app.resources.pressure_reason(lane="cover" if visible else "ai"):
            return 3
        with app.db.read() as conn:
            busy = conn.execute(
                "SELECT 1 FROM jobs WHERE (kind='search_request' AND status IN ('queued','running')) "
                "OR (status='running' AND ?=0) LIMIT 1",
                (int(visible),),
            ).fetchone()
            if busy:
                return 1
            if not visible and not self.batch:
                rows = conn.execute(
                    "SELECT id, video_id, timestamp_ms, thumbnail_path FROM frames "
                    + ("WHERE id>? " if self.cursor else "")
                    + "ORDER BY id LIMIT 128",
                    (self.cursor,) if self.cursor else (),
                ).fetchall()
                if not rows:
                    self.cursor = None
                    self.next_scan = time.monotonic() + 3600
                    return 1
                self.cursor = rows[-1]["id"]
                self.batch.extend(dict(row) for row in rows if not Path(row["thumbnail_path"]).is_file())
        with self.lock:
            if self.visible:
                frame = self.visible.pop(next(iter(self.visible)))
            elif self.batch:
                frame = self.batch.popleft()
            else:
                return 1
        self.restore(frame)
        return 0.05 if visible else 2

    def restore(self, frame):
        app = self.app
        root = app.settings.thumbnails_dir.resolve()
        target = Path(frame["thumbnail_path"])
        if target.is_file() or not target.resolve().is_relative_to(root):
            return
        if shutil.disk_usage(root).free < app.resources.policy().disk_reserve_gb * 1024**3:
            return
        video = app.covers.video(frame["video_id"])
        if not video["available"]:
            return
        source = app.media.input_for(video)
        token = uuid.uuid4().hex
        if video["source_kind"] == "webdav":
            cached = app.remote_cache._paths(video)[1]
            if cached.is_file():
                source = MediaInput(str(cached))
            else:
                source.headers = (source.headers or "") + f"X-Thumbnail-Read: {token}\r\n"
                self.budgets[token] = min(16 * 1024**2, max(0, int(video.get("size_bytes") or 0) - 1))
        tmp = target.with_name(token + ".webp")
        try:
            target.parent.mkdir(parents=True, exist_ok=True)
            args = [app.media.ffmpeg_path(), "-v", "error", "-threads", "1"]
            if frame["timestamp_ms"]:
                args += ["-ss", str(frame["timestamp_ms"] / 1000)]
            args += source.ffmpeg_args() + [
                "-frames:v",
                "1",
                "-vf",
                "scale=480:270:force_original_aspect_ratio=decrease",
                "-quality",
                "72",
                str(tmp),
            ]
            app.media._run(args, timeout=25)
            with Image.open(tmp) as image:
                image.load()
            with app.db.read() as conn:
                if (
                    conn.execute(
                        "SELECT 1 FROM frames WHERE id=? AND thumbnail_path=?",
                        (frame["id"], str(frame["thumbnail_path"])),
                    ).fetchone()
                    and not target.exists()
                ):
                    tmp.replace(target)
        finally:
            self.budgets.pop(token, None)
            tmp.unlink(missing_ok=True)

    async def run(self):
        while True:
            try:
                delay = await asyncio.to_thread(self.step)
            except Exception as exc:
                log.warning("Thumbnail repair deferred (%s)", type(exc).__name__)
                delay = 2
            await asyncio.sleep(delay)
