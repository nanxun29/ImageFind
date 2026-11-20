from __future__ import annotations

import asyncio
import gc
import json
import logging
import shutil
import time
import uuid
from pathlib import Path

from PIL import Image

from .ai import EmbeddingService, FaceService, OcrService, difference_hash
from .database import Database, utcnow
from .inference import InferenceResourceBusy
from .jobs import JobCancelled, JobQueue, JobRetry
from .media import MediaService
from .person_corrections import assign_identity
from .recognition import recognition_config
from .remote_cache import RemoteMediaSpaceUnavailable
from .text import search_tokens
from .vectors import normalize, pack_vector, unpack_vector

logger = logging.getLogger(__name__)


class Indexer:
    def __init__(
        self,
        db: Database,
        jobs: JobQueue,
        media: MediaService,
        embeddings: EmbeddingService,
        ocr: OcrService,
        faces: FaceService,
        vectors,
        thumbnails_dir: Path,
        face_threshold: float,
        models=None,
    ):
        self.db = db
        self.jobs = jobs
        self.media = media
        self.embeddings = embeddings
        self.ocr = ocr
        self.faces = faces
        self.vectors = vectors
        self.thumbnails_dir = thumbnails_dir
        self.face_threshold = face_threshold
        self.models = models

    async def handle(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.index, job_id, payload["video_id"])

    def _video(self, video_id: str) -> dict:
        with self.db.read() as conn:
            row = conn.execute(
                "SELECT v.*,s.kind AS source_kind,s.name AS source_name FROM videos v "
                "JOIN sources s ON s.id=v.source_id WHERE v.id=?",
                (video_id,),
            ).fetchone()
        if not row:
            raise KeyError(f"视频不存在：{video_id}")
        return dict(row)

    @staticmethod
    def _text_entry(
        video_id: str, kind: str, text: str, start: int = 0, end: int = 0, frame_id: str | None = None
    ) -> dict:
        return {
            "id": str(uuid.uuid4()),
            "video_id": video_id,
            "frame_id": frame_id,
            "kind": kind,
            "start_ms": start,
            "end_ms": end,
            "raw_text": text,
            "tokens": " ".join(search_tokens(text)),
        }

    def _update_person_centroid(self, person_id: str, vector: list[float]) -> None:
        with self.db.critical_transaction() as conn:
            row = conn.execute("SELECT centroid_blob,face_count FROM people WHERE id=?", (person_id,)).fetchone()
            if not row:
                return
            count = row["face_count"]
            old = unpack_vector(row["centroid_blob"]) if row else []
            centroid = (
                vector
                if not old or len(old) != len(vector)
                else normalize([(old[i] * count + vector[i]) / (count + 1) for i in range(len(vector))])
            )
            conn.execute(
                "UPDATE people SET centroid_blob=?,face_count=face_count+1,updated_at=? WHERE id=?",
                (pack_vector(centroid), utcnow(), person_id),
            )

    def index(self, job_id: str, video_id: str) -> None:
        enabled = recognition_config(self.db)
        versions = (
            self.models.runnable_component_versions()
            if self.models is not None
            else {
                "visual": "hash-v1" if self.embeddings.status()["visual_ready"] else None,
                "ocr": "installed" if self.ocr.ready() else None,
                "faces": "installed" if self.faces.ready() else None,
            }
        )
        video = self._video(video_id)
        if not video["available"]:
            return
        with self.db.critical_transaction() as conn:
            conn.execute("UPDATE videos SET status='indexing',error=NULL,updated_at=? WHERE id=?", (utcnow(), video_id))
        temporary: Path | None = None
        media_lease = None
        partial_messages: list[str] = []
        component_labels = {"visual": "画面", "ocr": "OCR", "faces": "人物"}
        for name, label in component_labels.items():
            if enabled[name] and not versions[name]:
                partial_messages.append(f"{label}分析未运行：模型或运行依赖未就绪")
        phase = "缓存远程媒体"
        phase_started = time.monotonic()

        def stage(next_phase: str) -> None:
            nonlocal phase, phase_started
            now = time.monotonic()
            logger.info("index_stage job=%s stage=%s elapsed_ms=%.1f", job_id, phase, (now - phase_started) * 1000)
            phase, phase_started = next_phase, now

        try:

            def cache_progress(received: int, total: int) -> None:
                value = received / total if total else 0
                self.jobs.update(job_id, 0.01 + value * 0.02, f"缓存远程媒体 {value:.0%}")

            media_lease = self.media.acquire_input(
                video,
                progress=cache_progress,
                cancelled=lambda: self.jobs._cancel_requested(job_id),
            )
            stage("解析视频资料")
            media_input = media_lease.input
            self.jobs.update(job_id, 0.03, "解析视频资料")
            if video.get("media_type") == "image":
                temporary, extracted, probe = self.media.extract_image(media_input, self.thumbnails_dir / video_id)
                subtitle_cues = []
                with self.db.critical_transaction() as conn:
                    conn.execute("UPDATE videos SET image_format=?,mime_type=? WHERE id=?",
                                 (probe["container"], probe["mime_type"], video_id))
            else:
                probe = self.media.probe(media_input)
                subtitle_cues = self.media.extract_embedded_subtitles(media_input, probe) if enabled["ocr"] else []
                if enabled["ocr"]:
                    subtitle_cues.extend(self.media.sidecar_subtitles(video))
                self.jobs.update(job_id, 0.08, "提取关键帧")
                stage("提取关键帧")
                temporary, extracted = self.media.extract_frames(media_input, probe["duration_ms"])

            if not extracted:
                raise RuntimeError("未能从视频中提取关键帧")

            staged_frames: list[dict] = []
            text_entries = [
                self._text_entry(video_id, "filename", video["display_name"]),
                self._text_entry(video_id, "path", video["source_key"]),
            ]
            text_entries.extend(
                self._text_entry(video_id, "subtitle", cue.text, cue.start_ms, cue.end_ms) for cue in subtitle_cues
            )
            destination = self.thumbnails_dir / video_id
            destination.mkdir(parents=True, exist_ok=True)
            # Run AI components in phases. Keeping CLIP, OCR and face models
            # resident together can exhaust a small NAS even when CPU usage is
            # moderate, so each phase is unloaded before the next begins.
            visual_ready = enabled["visual"] and bool(versions["visual"])
            ocr_ready = enabled["ocr"] and bool(versions["ocr"])
            faces_ready = enabled["faces"] and bool(versions["faces"])
            stage("生成封面")
            for index, frame in enumerate(extracted):
                self.jobs.checkpoint(job_id, f"生成封面 {index + 1}/{len(extracted)}")
                frame_id = str(uuid.uuid4())
                target = destination / f"{frame_id}.webp"
                with Image.open(frame.path) as opened:
                    rgb = opened.convert("RGB")
                    rgb.thumbnail((480, 480) if video.get("media_type") == "image" else (480, 270))
                    rgb.save(target, "WEBP", quality=72, method=4)
                    frame_hash = difference_hash(rgb)
                staged_frames.append(
                    {
                        "id": frame_id,
                        "timestamp_ms": frame.timestamp_ms,
                        "segment_start_ms": frame.segment_start_ms,
                        "segment_end_ms": frame.segment_end_ms,
                        "thumbnail_path": str(target),
                        "perceptual_hash": frame_hash,
                        "source_path": frame.path,
                        "vector": None,
                        "faces": [],
                    }
                )
                self.jobs.update(
                    job_id,
                    0.1 + 0.1 * (index + 1) / len(extracted),
                    f"生成封面 {index + 1}/{len(extracted)}",
                )

            stage("画面语义")
            if visual_ready:
                try:
                    profile = self.embeddings.accelerator.gpu_profile()
                    batch_size = (
                        int(profile["batch_size"]) if self.embeddings.accelerator.device_for("visual") != "CPU" else 1
                    )
                    for offset in range(0, len(staged_frames), max(1, batch_size)):
                        batch = staged_frames[offset : offset + max(1, batch_size)]
                        self.jobs.checkpoint(job_id, f"画面语义 {offset + 1}/{len(staged_frames)}")
                        vectors = self.embeddings.encode_images([frame["source_path"] for frame in batch])
                        for frame, vector in zip(batch, vectors, strict=True):
                            frame["vector"] = vector
                        completed = min(len(staged_frames), offset + len(batch))
                        self.jobs.update(
                            job_id,
                            0.2 + 0.25 * completed / len(staged_frames),
                            f"画面语义 {completed}/{len(staged_frames)}",
                        )
                except (InferenceResourceBusy, JobCancelled):
                    raise
                except Exception as exc:
                    logger.warning("visual indexing failed for video %s", video_id, exc_info=True)
                    visual_ready = False
                    partial_messages.append(f"画面分析失败：{str(exc)[:160]}")
                finally:
                    self.embeddings.reset()
                    gc.collect()

            stage("OCR")
            if ocr_ready:
                try:
                    profile = self.ocr.accelerator.gpu_profile()
                    batch_size = int(profile["batch_size"]) if self.ocr.accelerator.device_for("ocr") != "CPU" else 1
                    for offset in range(0, len(staged_frames), max(1, batch_size)):
                        batch = staged_frames[offset : offset + max(1, batch_size)]
                        self.jobs.checkpoint(job_id, f"OCR 文字 {offset + 1}/{len(staged_frames)}")
                        results = self.ocr.recognize_batch([frame["source_path"] for frame in batch])
                        for frame, ocr_lines in zip(batch, results, strict=True):
                            for text, confidence in ocr_lines:
                                if confidence >= 0.45 and text.strip():
                                    text_entries.append(
                                        self._text_entry(
                                            video_id,
                                            "ocr",
                                            text.strip(),
                                            frame["segment_start_ms"],
                                            frame["segment_end_ms"],
                                            frame["id"],
                                        )
                                    )
                        completed = min(len(staged_frames), offset + len(batch))
                        self.jobs.update(
                            job_id,
                            0.45 + 0.2 * completed / len(staged_frames),
                            f"OCR 文字 {completed}/{len(staged_frames)}",
                        )
                except (InferenceResourceBusy, JobCancelled):
                    raise
                except Exception as exc:
                    logger.warning("OCR indexing failed for video %s", video_id, exc_info=True)
                    ocr_ready = False
                    partial_messages.append(f"OCR 分析失败：{str(exc)[:160]}")
                finally:
                    self.ocr.reset()
                    gc.collect()

            stage("人物识别")
            if faces_ready:
                try:
                    profile = self.faces.accelerator.gpu_profile()
                    batch_size = (
                        int(profile["batch_size"]) if self.faces.accelerator.device_for("faces") != "CPU" else 1
                    )
                    for offset in range(0, len(staged_frames), max(1, batch_size)):
                        batch = staged_frames[offset : offset + max(1, batch_size)]
                        self.jobs.checkpoint(job_id, f"人物识别 {offset + 1}/{len(staged_frames)}")
                        results = self.faces.detect_and_embed_batch([frame["source_path"] for frame in batch])
                        for frame, faces in zip(batch, results, strict=True):
                            frame["faces"] = faces
                        completed = min(len(staged_frames), offset + len(batch))
                        self.jobs.update(
                            job_id,
                            0.65 + 0.15 * completed / len(staged_frames),
                            f"人物识别 {completed}/{len(staged_frames)}",
                        )
                except (InferenceResourceBusy, JobCancelled):
                    raise
                except Exception as exc:
                    logger.warning("face indexing failed for video %s", video_id, exc_info=True)
                    faces_ready = False
                    partial_messages.append(f"人物分析失败：{str(exc)[:160]}")
                finally:
                    self.faces.reset()
                    gc.collect()

            stage("写入索引")
            # Replace only successful, enabled capabilities. Retained capabilities
            # keep their original frames and relationships across partial reindexing.
            replace_kinds = ["filename", "path"]
            if enabled["ocr"]:
                replace_kinds.append("subtitle")
            if ocr_ready:
                replace_kinds.append("ocr")
            text_entries = [entry for entry in text_entries if entry["kind"] in replace_kinds]
            with self.db.critical_transaction() as conn:
                marks = ",".join("?" for _ in replace_kinds)
                old_entries = conn.execute(
                    f"SELECT id FROM text_entries WHERE video_id=? AND kind IN ({marks})",
                    (video_id, *replace_kinds),
                ).fetchall()
                for row in old_entries:
                    conn.execute("DELETE FROM text_fts WHERE entry_id=?", (row["id"],))
                conn.execute(
                    f"DELETE FROM text_entries WHERE video_id=? AND kind IN ({marks})", (video_id, *replace_kinds)
                )
                if visual_ready:
                    conn.execute("UPDATE frames SET embedding=NULL,vector_blob=NULL WHERE video_id=?", (video_id,))
                if faces_ready:
                    affected = conn.execute(
                        "SELECT p.id FROM people p WHERE EXISTS(SELECT 1 FROM faces f WHERE "
                        "f.person_id=p.id AND f.video_id=?) ORDER BY p.id FOR UPDATE",
                        (video_id,),
                    ).fetchall()
                    conn.execute("DELETE FROM faces WHERE video_id=?", (video_id,))
                    for person in affected:
                        conn.execute(
                            "UPDATE people SET face_count=(SELECT count(*) FROM faces WHERE "
                            "person_id=people.id) WHERE id=?",
                            (person["id"],),
                        )
                        conn.execute(
                            "DELETE FROM people WHERE id=? AND face_count=0 AND is_named=0 AND NOT "
                            "EXISTS(SELECT 1 FROM person_reference_samples r WHERE r.person_id=people.id)",
                            (person["id"],),
                        )
                conn.execute(
                    "DELETE FROM frames WHERE video_id=? AND embedding IS NULL AND vector_blob IS NULL "
                    "AND NOT EXISTS(SELECT 1 FROM faces WHERE frame_id=frames.id) "
                    "AND NOT EXISTS(SELECT 1 FROM text_entries WHERE frame_id=frames.id)",
                    (video_id,),
                )
                for frame in staged_frames:
                    conn.execute(
                        "INSERT INTO frames(id,video_id,timestamp_ms,segment_start_ms,segment_end_ms,"
                        "thumbnail_path,perceptual_hash,created_at) VALUES(?,?,?,?,?,?,?,?)",
                        (
                            frame["id"],
                            video_id,
                            frame["timestamp_ms"],
                            frame["segment_start_ms"],
                            frame["segment_end_ms"],
                            frame["thumbnail_path"],
                            frame["perceptual_hash"],
                            utcnow(),
                        ),
                    )
                for entry in text_entries:
                    conn.execute(
                        "INSERT INTO text_entries("
                        "id,video_id,frame_id,kind,start_ms,end_ms,raw_text,tokens,created_at"
                        ") "
                        "VALUES(?,?,?,?,?,?,?,?,?)",
                        (
                            entry["id"],
                            video_id,
                            entry["frame_id"],
                            entry["kind"],
                            entry["start_ms"],
                            entry["end_ms"],
                            entry["raw_text"],
                            entry["tokens"],
                            utcnow(),
                        ),
                    )
                    if entry["tokens"]:
                        conn.execute(
                            "INSERT INTO text_fts(entry_id,tokens) VALUES(?,?)", (entry["id"], entry["tokens"])
                        )
                conn.execute(
                    "UPDATE videos SET duration_ms=?,width=?,height=?,codec=?,container=?,"
                    "video_bitrate_bps=?,container_bitrate_bps=?,"
                    "status=?,indexed_fingerprint=fingerprint,basic_fingerprint=fingerprint,"
                    "visual_model_version=?,ocr_model_version=?,faces_model_version=?,"
                    "error=?,updated_at=? WHERE id=?",
                    (
                        probe["duration_ms"],
                        probe["width"],
                        probe["height"],
                        probe["codec"],
                        probe["container"],
                        probe.get("video_bitrate_bps"),
                        probe.get("container_bitrate_bps"),
                        "partial" if partial_messages else "indexed",
                        versions["visual"] if visual_ready else video.get("visual_model_version"),
                        versions["ocr"] if ocr_ready else video.get("ocr_model_version"),
                        versions["faces"] if faces_ready else video.get("faces_model_version"),
                        "; ".join(partial_messages) or None,
                        utcnow(),
                        video_id,
                    ),
                )

            if visual_ready:
                self.vectors.ensure("frames", self.embeddings.dimensions)
            for frame in staged_frames:
                if visual_ready and frame["vector"]:
                    self.vectors.upsert(
                        "frames",
                        frame["id"],
                        frame["vector"],
                        {"video_id": video_id, "source_id": video["source_id"], "timestamp_ms": frame["timestamp_ms"]},
                    )
                for detected in frame["faces"] if faces_ready else []:
                    vector = detected["vector"]
                    self.vectors.ensure("faces", len(vector))
                    face_id = str(uuid.uuid4())
                    with self.db.critical_transaction() as conn:
                        person_id = assign_identity(conn, vector, versions["faces"], self.face_threshold)
                        conn.execute(
                            "INSERT INTO faces("
                            "id,frame_id,video_id,person_id,bbox_json,confidence,thumbnail_path,vector_blob,created_at"
                            ") "
                            "VALUES(?,?,?,?,?,?,?,?,?)",
                            (
                                face_id,
                                frame["id"],
                                video_id,
                                person_id,
                                json.dumps(detected["bbox"]),
                                detected["confidence"],
                                frame["thumbnail_path"],
                                pack_vector(vector),
                                utcnow(),
                            ),
                        )
                    self.vectors.upsert(
                        "faces",
                        face_id,
                        vector,
                        {"video_id": video_id, "source_id": video["source_id"], "person_id": person_id},
                    )
                    self._update_person_centroid(person_id, vector)
            if video.get("media_type") != "image" and getattr(self, "covers", None) is not None:
                self.covers.select_automatic(video_id)
            capabilities = [
                name for name, ready in (("画面", visual_ready), ("OCR", ocr_ready), ("人物", faces_ready)) if ready
            ]
            results = [f"{name}分析完成" for name in capabilities]
            results.extend(partial_messages)
            results.extend(f"{label}识别已关闭" for name, label in component_labels.items() if not enabled[name])
            suffix = "；" + "；".join(results)
            self.jobs.update(job_id, 0.98, f"已解析 {len(staged_frames)} 个关键帧{suffix}")
            with self.db.read() as conn:
                enabled_tag_methods = {
                    row["ai_method"]
                    for row in conn.execute("SELECT DISTINCT ai_method FROM tags WHERE ai_enabled=1").fetchall()
                }
            if "text" in enabled_tag_methods or ("visual" in enabled_tag_methods and visual_ready):
                self.jobs.enqueue(
                    "suggest_tags",
                    {"video_ids": [video_id], "force": False},
                    dedupe_key=f"tag-suggestions:{video_id}",
                )
        except (RemoteMediaSpaceUnavailable, InferenceResourceBusy) as exc:
            with self.db.critical_transaction() as conn:
                conn.execute("UPDATE videos SET status=?,error=?,updated_at=? WHERE id=?",
                             (video["status"], video.get("error"), utcnow(), video_id))
            raise JobRetry(str(exc), delay_seconds=60) from exc
        except JobCancelled:
            raise
        except Exception as exc:
            with self.db.critical_transaction() as conn:
                conn.execute(
                    "UPDATE videos SET status='error',error=?,updated_at=? WHERE id=? AND available=1",
                    (str(exc)[:4000], utcnow(), video_id),
                )
            raise
        finally:
            stage("结束")
            if temporary:
                shutil.rmtree(temporary, ignore_errors=True)
            if media_lease is not None:
                media_lease.close()
