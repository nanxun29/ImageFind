from __future__ import annotations

import asyncio
import io
import logging
import uuid
from pathlib import Path

from PIL import Image, ImageOps

MAX_COVER_BYTES = 10 * 1024 * 1024
MAX_COVER_PIXELS = 40_000_000


class CoverService:
    def __init__(self, db, jobs, media, settings):
        self.db, self.jobs, self.media = db, jobs, media
        self.root = settings.covers_dir
        self.root.mkdir(parents=True, exist_ok=True)

    def video(self, video_id):
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT v.*,s.kind AS source_kind FROM videos v JOIN sources s ON s.id=v.source_id WHERE v.id=?",
                (video_id,),
            ).fetchone()
        if not row:
            raise KeyError("视频不存在")
        return dict(row)

    @staticmethod
    def normalize(data: bytes) -> bytes:
        if len(data) > MAX_COVER_BYTES:
            raise ValueError("封面图片不能超过 10 MB")
        try:
            with Image.open(io.BytesIO(data)) as image:
                if image.format not in {"JPEG", "PNG", "WEBP"} or image.width * image.height > MAX_COVER_PIXELS:
                    raise ValueError("请选择不超过 4000 万像素的 JPG、PNG 或 WebP 图片")
                image = ImageOps.exif_transpose(image)
                if image.mode in {"RGBA", "LA"} or "transparency" in image.info:
                    rgba = image.convert("RGBA")
                    image = Image.new("RGB", rgba.size, "#f1f5f9")
                    image.paste(rgba, mask=rgba.getchannel("A"))
                else:
                    image = image.convert("RGB")
                image.thumbnail((1920, 1920))
                output = io.BytesIO()
                image.save(output, "WEBP", quality=88)
                return output.getvalue()
        except (Image.DecompressionBombError, OSError) as exc:
            raise ValueError("无法读取封面图片") from exc

    def submit(self, video_id, data=None, timestamp_ms=None):
        video = self.video(video_id)
        if (data is None) == (timestamp_ms is None):
            raise ValueError("请选择图片或一个播放时间点")
        if timestamp_ms is not None and (
            timestamp_ms < 0 or (video.get("duration_ms") and timestamp_ms >= video["duration_ms"])
        ):
            raise ValueError("播放时间点超出视频范围")
        version = uuid.uuid4().hex
        if data is not None:
            (self.root / f"{version}.upload").write_bytes(self.normalize(data))
        with self.db.transaction() as conn:
            conn.execute(
                "INSERT INTO video_covers(video_id,pending_version) VALUES(?,?) "
                "ON CONFLICT(video_id) DO UPDATE SET pending_version=excluded.pending_version",
                (video_id, version),
            )
        try:
            job_id = self.jobs.enqueue(
                "set_video_cover", {"video_id": video_id, "version": version, "timestamp_ms": timestamp_ms}
            )
        except Exception:
            (self.root / f"{version}.upload").unlink(missing_ok=True)
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE video_covers SET pending_version=NULL WHERE video_id=? AND pending_version=?",
                    (video_id, version),
                )
            raise
        return {"job_id": job_id, "version": version}

    def preview(self, video_id, timestamp_ms):
        video = self.video(video_id)
        if timestamp_ms < 0 or (video.get("duration_ms") and timestamp_ms >= video["duration_ms"]):
            raise ValueError("播放时间点超出视频范围")
        raw = self.root / f"preview-{uuid.uuid4().hex}.png"
        lease = None
        try:
            lease = self.media.acquire_input(video)
            args = [self.media.ffmpeg_path(), "-v", "error", "-ss", str(timestamp_ms / 1000)]
            args += lease.input.ffmpeg_args() + ["-frames:v", "1", "-vf", "scale='min(1920,iw)':-2", "-y", str(raw)]
            self.media._run(args, timeout=120)
            return self.normalize(raw.read_bytes())
        finally:
            raw.unlink(missing_ok=True)
            if lease:
                lease.close()

    async def handle(self, job_id, payload):
        await asyncio.to_thread(self.generate, job_id, payload)

    def generate(self, job_id, payload):
        version, video_id = payload["version"], payload["video_id"]
        target = self.root / f"{version}.webp"
        upload = self.root / f"{version}.upload"
        raw = self.root / f"{version}.png"
        lease = None
        committed = False
        resolved = False
        try:
            self.jobs.checkpoint(job_id, "准备视频封面")
            with self.db.read() as conn:
                current = conn.execute(
                    "SELECT pending_version FROM video_covers WHERE video_id=?", (video_id,)
                ).fetchone()
            if not current or current["pending_version"] != version:
                resolved = True
                self.jobs.update(job_id, 1, "封面请求已被更新的操作替代")
                return
            if upload.exists():
                target.write_bytes(upload.read_bytes())
            else:
                video = self.video(video_id)
                lease = self.media.acquire_input(video, cancelled=lambda: self.jobs._cancel_requested(job_id))
                args = [self.media.ffmpeg_path(), "-v", "error", "-ss", str(payload["timestamp_ms"] / 1000)]
                args += lease.input.ffmpeg_args() + ["-frames:v", "1", "-vf", "scale='min(1920,iw)':-2", "-y", str(raw)]
                self.media._run(args, timeout=120)
                target.write_bytes(self.normalize(raw.read_bytes()))
            self.jobs.checkpoint(job_id, "保存视频封面")
            with self.db.transaction() as conn:
                old = conn.execute("SELECT path FROM video_covers WHERE video_id=? FOR UPDATE", (video_id,)).fetchone()
                changed = conn.execute(
                    "UPDATE video_covers SET path=?,version=?,pending_version=NULL "
                    "WHERE video_id=? AND pending_version=?",
                    (str(target), version, video_id, version),
                ).rowcount
            committed = bool(changed)
            resolved = True
            if not changed:
                target.unlink(missing_ok=True)
            elif old and old["path"]:
                try:
                    Path(old["path"]).unlink(missing_ok=True)
                except OSError:
                    logging.getLogger(__name__).warning("Unable to remove retired cover", exc_info=True)
            self.jobs.update(job_id, 1, "封面已更新" if changed else "封面请求已被更新的操作替代")
        except BaseException:
            if not committed:
                target.unlink(missing_ok=True)
            raise
        finally:
            if resolved:
                upload.unlink(missing_ok=True)
            raw.unlink(missing_ok=True)
            if lease:
                lease.close()

    def restore(self, video_id):
        self.video(video_id)
        with self.db.transaction() as conn:
            row = conn.execute("DELETE FROM video_covers WHERE video_id=? RETURNING path", (video_id,)).fetchone()
        if row and row["path"]:
            Path(row["path"]).unlink(missing_ok=True)

    def read(self, video_id):
        with self.db.read() as conn:
            row = conn.execute("SELECT path FROM video_covers WHERE video_id=?", (video_id,)).fetchone()
        return Path(row["path"]) if row and row["path"] else None
