from __future__ import annotations

import asyncio
import io
import json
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

    def submit(self, video_id, data=None, timestamp_ms=None, frame_id=None):
        video = self.video(video_id)
        if frame_id is not None:
            if data is not None or timestamp_ms is not None:
                raise ValueError("请选择一种封面来源")
            with self.db.read() as conn:
                frame = conn.execute(
                    "SELECT thumbnail_path FROM frames WHERE id=? AND video_id=? AND "
                    "EXISTS(SELECT 1 FROM faces WHERE frame_id=frames.id)",
                    (frame_id, video_id),
                ).fetchone()
            if not frame or not Path(frame["thumbnail_path"]).is_file():
                raise ValueError("人物画面已失效，请刷新候选")
            data = Path(frame["thumbnail_path"]).read_bytes()
        if (data is None) == (timestamp_ms is None):
            raise ValueError("请选择图片或一个播放时间点")
        if timestamp_ms is not None and (
            timestamp_ms < 0 or (video.get("duration_ms") and timestamp_ms >= video["duration_ms"])
        ):
            raise ValueError("播放时间点超出视频范围")
        version = uuid.uuid4().hex
        try:
            if data is not None:
                (self.root / f"{version}.upload").write_bytes(self.normalize(data))
            with self.db.transaction() as conn:
                conn.execute(
                    "INSERT INTO video_covers(video_id,pending_version) VALUES(?,?) "
                    "ON CONFLICT(video_id) DO UPDATE SET pending_version=excluded.pending_version",
                    (video_id, version),
                )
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
        if 'collection_id' in payload:
            from .collection_covers import CollectionCovers
            return CollectionCovers(self).generate(job_id, payload)
        version, video_id = payload["version"], payload["video_id"]
        target = self.root / f"{version}.webp"
        upload = self.root / f"{version}.upload"
        raw = self.root / f"{version}.png"
        lease = None
        committed = False
        try:
            self.jobs.checkpoint(job_id, "准备保存封面")
            with self.db.read() as conn:
                current = conn.execute(
                    "SELECT pending_version FROM video_covers WHERE video_id=?", (video_id,)
                ).fetchone()
            if not current or current["pending_version"] != version:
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
            upload.unlink(missing_ok=True)
            if not committed:
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE video_covers SET pending_version=NULL WHERE video_id=? AND pending_version=?",
                        (video_id, version),
                    )
            raw.unlink(missing_ok=True)
            if lease:
                lease.close()

    def restore(self, video_id):
        self.video(video_id)
        with self.db.transaction() as conn:
            row = conn.execute(
                "DELETE FROM video_covers WHERE video_id=? RETURNING path,pending_version", (video_id,)
            ).fetchone()
        if row and row["pending_version"]:
            (self.root / f"{row['pending_version']}.upload").unlink(missing_ok=True)
        if row and row["path"]:
            Path(row["path"]).unlink(missing_ok=True)

    def read(self, video_id):
        with self.db.read() as conn:
            row = conn.execute("SELECT path FROM video_covers WHERE video_id=?", (video_id,)).fetchone()
        return Path(row["path"]) if row and row["path"] else None

    def candidates(self, video_id, after_ms=-1, limit=24):
        self.video(video_id)
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT DISTINCT ON (fr.timestamp_ms) fr.id AS frame_id,fr.timestamp_ms,count(f.id) AS person_count "
                "FROM frames fr JOIN faces f ON f.frame_id=fr.id WHERE fr.video_id=? AND fr.timestamp_ms>? "
                "GROUP BY fr.id,fr.timestamp_ms ORDER BY fr.timestamp_ms,fr.id LIMIT ?",
                (video_id, after_ms, limit + 1),
            ).fetchall()
        # Collapse equal timestamps so the time cursor cannot skip a candidate.
        items = []
        seen = set()
        for row in rows:
            if row["timestamp_ms"] in seen:
                continue
            seen.add(row["timestamp_ms"])
            items.append({**dict(row), "thumbnail_url": f"/api/v1/frames/{row['frame_id']}/thumbnail"})
        return {
            "items": items[:limit],
            "next_after_ms": items[limit - 1]["timestamp_ms"] if len(rows) > limit and len(items) >= limit else None,
        }

    def select_automatic(self, video_id):
        video = self.video(video_id)
        if video.get("auto_cover_policy") != "people_v1":
            return
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT fr.id,fr.thumbnail_path,f.confidence,f.bbox_json FROM frames fr JOIN "
                "faces f ON f.frame_id=fr.id WHERE fr.video_id=? ORDER BY f.confidence DESC "
                "LIMIT 96",
                (video_id,),
            ).fetchall()
        best, score = None, -1.0
        for row in rows:
            try:
                box = json.loads(row["bbox_json"])
                confidence = float(row["confidence"])
                # Face coordinates refer to MediaService's 640px extraction,
                # not the original video's dimensions (which may be 4K).
                width = min(640, video.get("width") or 640)
                height = max(2, (video.get("height") or 360) * width / (video.get("width") or 640))
                area = (
                    max(0, min(width, box[2]) - max(0, box[0]))
                    * max(0, min(height, box[3]) - max(0, box[1]))
                    / (width * height)
                )
                if confidence < 0.65 or area < 0.002:
                    continue
                from PIL import ImageFilter, ImageStat

                with Image.open(row["thumbnail_path"]) as image:
                    gray = image.convert("L").resize((160, 90))
                    sharpness = min(1.0, ImageStat.Stat(gray.filter(ImageFilter.FIND_EDGES)).stddev[0] / 50)
                value = confidence * 0.5 + min(1.0, area * 5) * 0.3 + sharpness * 0.2
                if value > score:
                    best, score = row["id"], value
            except (OSError, ValueError, TypeError, IndexError):
                continue
        with self.db.transaction() as conn:
            conn.execute("UPDATE videos SET auto_cover_frame_id=? WHERE id=?", (best, video_id))

    def cancel_queued(self, job_id):
        with self.db.transaction() as conn:
            row = conn.execute(
                "SELECT payload_json FROM jobs WHERE id=? AND kind='set_video_cover' AND status='cancelled'", (job_id,)
            ).fetchone()
            if not row:
                return
            payload = json.loads(row["payload_json"])
            if 'collection_id' in payload:
                conn.execute(
                    'UPDATE collection_covers SET pending_version=NULL WHERE target_id=? AND pending_version=?',
                    (payload.get('group_id') or payload['collection_id'], payload['version']),
                )
                (self.root / f"{payload['version']}.upload").unlink(missing_ok=True)
                return
            conn.execute(
                "UPDATE video_covers SET pending_version=NULL WHERE video_id=? AND pending_version=?",
                (payload["video_id"], payload["version"]),
            )
        (self.root / f"{payload['version']}.upload").unlink(missing_ok=True)
