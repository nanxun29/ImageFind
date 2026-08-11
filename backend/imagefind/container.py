from __future__ import annotations

import asyncio
import contextlib
import json
import logging
import time
from pathlib import Path

import httpx
from watchfiles import awatch

from .accelerator import AcceleratorService
from .backups import BackupService
from .config import Settings
from .database import Database, utcnow
from .deletion import VideoDeletionService
from .diagnostics import Diagnostics
from .downloads import DownloadService
from .events import EventBroker
from .indexer import Indexer
from .inference import (
    InferenceSupervisor,
    IsolatedEmbeddingService,
    IsolatedFaceService,
    IsolatedOcrService,
)
from .jobs import JobQueue
from .media import MediaService
from .models import ModelManager
from .openlist_native import OpenListNativeService
from .preview import PreviewService
from .remote_cache import RemoteMediaCache
from .resources import ResourceGovernor
from .runtime import RuntimeToolManager
from .scanner import Scanner
from .search import SearchService
from .security import AuthService, SecretStore
from .sources import SourceService
from .speech import SPEECH_INDEX_REVISION, AudioIndexer, SpeechService
from .speech_quality import normalize_language, transcript_quality
from .storage import StorageService
from .tags import TagSuggestionService
from .uploads import UploadService
from .usage import StorageUsageService
from .vectors import make_vector_store

logger = logging.getLogger(__name__)


class Services:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.diagnostics = Diagnostics()
        self.db = Database(settings.database_path)
        self.db.initialize()
        configured_hf_endpoint = self.db.setting("model_hf_endpoint", settings.model_hf_endpoint)
        if isinstance(configured_hf_endpoint, str) and configured_hf_endpoint:
            # Move the former overseas default to the domestic mirror. Explicit
            # custom mirrors are preserved.
            if configured_hf_endpoint.rstrip("/") == "https://huggingface.co":
                configured_hf_endpoint = "https://hf-mirror.com"
                self.db.set_setting("model_hf_endpoint", configured_hf_endpoint)
            self.settings.model_hf_endpoint = configured_hf_endpoint
        configured_pip_index = self.db.setting("pip_index_url", settings.pip_index_url)
        if isinstance(configured_pip_index, str) and configured_pip_index:
            self.settings.pip_index_url = configured_pip_index
        configured_pytorch_index = self.db.setting("pytorch_index_url", settings.pytorch_index_url)
        if isinstance(configured_pytorch_index, str):
            self.settings.pytorch_index_url = configured_pytorch_index
        speech_config = self.db.setting("speech_config", {})
        if isinstance(speech_config, dict):
            language_policy = speech_config.get("language_policy")
            quality_profile = speech_config.get("quality_profile")
            model_variant = speech_config.get("model_variant")
            if language_policy in {"zh_priority", "auto", "zh"}:
                self.settings.audio_language_policy = language_policy
            if quality_profile in {"speed", "balanced", "accuracy"}:
                self.settings.audio_quality_profile = quality_profile
            if model_variant in {"small", "medium"}:
                self.settings.audio_model_variant = model_variant
        self.secrets = SecretStore(settings.data_dir / ".secret-key")
        self.auth = AuthService(self.db, settings.session_days)
        self.runtime_tools = RuntimeToolManager(settings)
        self.sources = SourceService(self.db, settings, self.secrets, self.runtime_tools)
        self.resources = ResourceGovernor(self.db, settings)
        self.remote_cache = RemoteMediaCache(settings, self.sources, self.resources)
        self.storage = StorageService(self.db, settings, self.sources, self.resources)
        self.openlist_native = OpenListNativeService(self.db, settings, self.sources, self.secrets)
        self.storage.openlist_native = self.openlist_native
        self.vectors = make_vector_store(self.db)
        self.events = EventBroker()
        self.jobs = JobQueue(self.db, settings.job_poll_seconds, self.resources, self.events)
        self.backups = BackupService(self.db, settings, self.secrets, self.jobs)
        self.uploads = UploadService(self.db, settings, self.jobs, self.storage, self.openlist_native)
        self.downloads = DownloadService(self.db, settings, self.jobs, self.storage)
        self.storage_usage = StorageUsageService(
            self.db,
            settings,
            self.sources.rclone,
            self.remote_cache,
            self.sources,
        )
        self.uploads.storage_usage = self.storage_usage
        self.accelerator = AcceleratorService(settings)
        self.inference = InferenceSupervisor(settings, self.accelerator)
        self.embeddings = IsolatedEmbeddingService(settings, self.accelerator, self.inference)
        self.ocr = IsolatedOcrService(settings, self.accelerator, self.inference)
        self.faces = IsolatedFaceService(settings, self.accelerator, self.inference)
        self.speech = SpeechService(settings, self.accelerator, self.runtime_tools)
        self.models = ModelManager(
            settings,
            self.embeddings,
            self.ocr,
            self.faces,
            self.db,
            self.secrets,
            speech=self.speech,
        )
        variants = self.models.audio_variants()
        active_medium = variants.get("medium") or {}
        available_small = variants.get("small") or {}
        if (
            self.settings.audio_model_variant == "medium"
            and active_medium.get("needs_update")
            and available_small.get("installed")
        ):
            # 0.5.22 used a much larger FP16 Medium export. Keep the old files
            # available for atomic replacement, but never start new jobs with
            # that stale variant after the INT8 upgrade.
            self.settings.audio_model_variant = "small"
            value = dict(speech_config) if isinstance(speech_config, dict) else {}
            value.update(
                {
                    "language_policy": self.settings.audio_language_policy,
                    "quality_profile": self.settings.audio_quality_profile,
                    "model_variant": "small",
                }
            )
            self.db.set_setting("speech_config", value)
            logger.warning("Whisper Medium FP16 需要更新为 INT8，已暂时切回 Small")
        self.runtime_tools.set_client_factory(self.models._client)
        self.media = MediaService(settings, self.runtime_tools, self.remote_cache)
        self.preview = PreviewService(self.db, settings, self.media)
        self.deletions = VideoDeletionService(
            self.db, self.jobs, self.storage, self.vectors, self.preview, settings, self.remote_cache
        )
        self.scanner = Scanner(self.db, self.sources, self.jobs, self.vectors, self.openlist_native)
        self.indexer = Indexer(
            self.db,
            self.jobs,
            self.media,
            self.embeddings,
            self.ocr,
            self.faces,
            self.vectors,
            settings.thumbnails_dir,
            settings.face_match_threshold,
            self.models,
        )
        self.audio_indexer = AudioIndexer(self.db, self.jobs, self.media, self.speech, self.models)
        self.search = SearchService(self.db, self.embeddings, self.vectors)
        self.tag_suggestions = TagSuggestionService(self.db, self.embeddings, self.vectors, self.jobs)
        self.remote_semaphore = asyncio.Semaphore(max(1, settings.remote_max_connections))
        remote_timeout = httpx.Timeout(
            connect=max(10.0, settings.remote_timeout_seconds),
            read=None,
            write=30.0,
            pool=30.0,
        )
        remote_limits = httpx.Limits(
            max_connections=max(1, settings.remote_max_connections),
            max_keepalive_connections=max(1, settings.remote_max_connections),
            keepalive_expiry=30.0,
        )
        self.remote_http = httpx.AsyncClient(
            verify=True,
            timeout=remote_timeout,
            follow_redirects=True,
            trust_env=False,
            limits=remote_limits,
        )
        self.remote_http_insecure = httpx.AsyncClient(
            verify=False,
            timeout=remote_timeout,
            follow_redirects=True,
            trust_env=False,
            limits=remote_limits,
        )
        self.jobs.register("scan_source", self.scanner.handle)
        self.jobs.register("refresh_path", self.scanner.handle_refresh)
        self.jobs.register("index_video", self.indexer.handle)
        self.jobs.register("transcribe_audio", self.audio_indexer.handle)
        self.jobs.register("transfer_upload", self.uploads.handle)
        self.jobs.register("install_models", self._install_models)
        self.jobs.register("prepare_ai_runtime", self._prepare_ai_runtime)
        self.jobs.register("suggest_tags", self.tag_suggestions.handle)
        self.jobs.register("aria2_download", self.downloads.handle)
        self.jobs.register("backup_export", self._backup_export)
        self._background: list[asyncio.Task] = []
        self._stop = asyncio.Event()

    async def _backup_export(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.backups.run_export, job_id, str(payload["backup_id"]))

    async def _install_models(self, job_id: str, payload: dict) -> None:
        archive_path = Path(payload["archive_path"]) if payload.get("archive_path") else None
        component = str(payload.get("component") or "all")
        labels = {"visual": "画面语义", "ocr": "OCR 文字", "faces": "人物识别", "audio": "音频识别", "all": "完整"}

        def progress(value: float, message: str) -> None:
            self.jobs.update(job_id, value, message)

        self.jobs.update(job_id, 0.02, f"准备安装{labels.get(component, component)}模型")
        try:
            result = await asyncio.to_thread(
                self.models.install,
                payload.get("url"),
                payload.get("sha256"),
                archive_path=archive_path,
                progress=progress,
                component=component,
                variant=payload.get("variant"),
            )
            queued = await asyncio.to_thread(self.reconcile_ai)
            warnings = result["manifest"].get("warnings") or []
            suffix = f"；{warnings[0]}" if warnings else ""
            self.jobs.update(
                job_id,
                1,
                f"{labels.get(component, component)}模型安装完成，已排队补齐 {len(queued)} 部影片{suffix}",
            )
        finally:
            if archive_path is not None:
                archive_path.unlink(missing_ok=True)

    async def _prepare_ai_runtime(self, job_id: str, payload: dict) -> None:
        requested = payload.get("components") or []
        components = [component for component in ("visual", "ocr", "faces", "audio") if component in requested]
        if not components:
            return
        labels = {"visual": "画面语义", "ocr": "OCR 文字", "faces": "人物识别", "audio": "音频识别"}
        for index, component in enumerate(components):

            def runtime_progress(value: float, message: str, *, offset: int = index) -> None:
                self.jobs.update(job_id, (offset + value * 0.65) / len(components), message)

            def repair_progress(value: float, message: str, *, offset: int = index) -> None:
                self.jobs.update(job_id, (offset + 0.65 + value * 0.35) / len(components), message)

            self.jobs.update(job_id, index / len(components), f"修复{labels[component]}运行环境")
            health = await asyncio.to_thread(self.models.component_health)
            if health.get(component, {}).get("state") in {"outdated", "damaged"}:
                self.jobs.update(job_id, index / len(components), f"重新安装{labels[component]}模型")
                await asyncio.to_thread(
                    self.models.install,
                    progress=repair_progress,
                    component=component,
                )
            else:
                await asyncio.to_thread(self.models.ensure_runtime, component, runtime_progress)
                await asyncio.to_thread(self.models.repair_component, component, repair_progress)
            status = await asyncio.to_thread(self.models.status, summary=True)
            if not status.get("operational_components", {}).get(component):
                component_health = status.get("component_health", {}).get(component, {})
                detail = component_health.get("error") or "运行环境验证未通过"
                raise RuntimeError(f"{labels[component]}修复后仍不可用：{detail}")
        queued = await asyncio.to_thread(self.reconcile_ai)
        self.jobs.update(job_id, 1, f"AI 运行环境已就绪，已排队补齐 {len(queued)} 部影片")

    def _migrate_legacy_deletes(self) -> None:
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT id,payload_json FROM jobs WHERE kind='delete_video' "
                "AND status IN ('queued','running') ORDER BY created_at"
            ).fetchall()
        for row in rows:
            try:
                payload = json.loads(row["payload_json"])
                video_id = str(payload["video_id"])
                result = self.deletions.delete(
                    video_id,
                    allow_deleting=True,
                    exclude_job_ids={row["id"]},
                )
            except Exception as exc:
                logger.exception("legacy delete job %s failed during migration", row["id"])
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE jobs SET status='failed',error=?,finished_at=?,lease_owner=NULL,"
                        "heartbeat_at=?,pause_reason=NULL WHERE id=?",
                        (str(exc)[:1000] or "旧版删除任务迁移失败", utcnow(), utcnow(), row["id"]),
                    )
            else:
                with self.db.transaction() as conn:
                    conn.execute(
                        "UPDATE jobs SET status='completed',progress=1,message=?,finished_at=?,"
                        "lease_owner=NULL,heartbeat_at=?,pause_reason=NULL WHERE id=?",
                        (
                            f"视频已移入回收站，已取消 {result['cancelled_jobs']} 个关联任务",
                            utcnow(),
                            utcnow(),
                            row["id"],
                        ),
                    )

    def _cancel_audio_for_pending_model_install(self) -> int:
        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT payload_json FROM jobs WHERE kind='install_models' AND status IN ('queued','running')"
            ).fetchall()
            prepare_rows = conn.execute(
                "SELECT payload_json FROM jobs WHERE kind='prepare_ai_runtime' AND status IN ('queued','running')"
            ).fetchall()
        pending_audio = False
        for row in rows:
            try:
                payload = json.loads(row["payload_json"])
            except (TypeError, json.JSONDecodeError):
                payload = {}
            component = str(payload.get("component") or "all")
            if component in {"audio", "all"} or payload.get("archive_path"):
                pending_audio = True
                break
        if not pending_audio:
            for row in prepare_rows:
                try:
                    payload = json.loads(row["payload_json"])
                except (TypeError, json.JSONDecodeError):
                    payload = {}
                components = payload.get("components")
                if isinstance(components, list) and "audio" in components:
                    pending_audio = True
                    break
        if not pending_audio:
            return 0
        cancelled = self.jobs.cancel_by_kind("transcribe_audio")
        if cancelled:
            logger.warning("cancelled %s audio transcription jobs blocked by model installation", len(cancelled))
        return len(cancelled)

    def queue_missing_ai_runtime(self) -> str | None:
        components = self.models.missing_runtime_components()
        health = self.models.component_health()
        outdated_audio = health.get("audio", {}).get("state") == "outdated"
        if not components and not outdated_audio:
            return None
        job_ids = []
        if outdated_audio:
            job_ids.append(
                self.jobs.enqueue(
                    "install_models",
                    {"component": "audio"},
                    dedupe_key="install-model:audio",
                )
            )
        job_ids.extend(
            self.jobs.enqueue(
                "prepare_ai_runtime",
                {"components": [component]},
                dedupe_key=f"prepare-ai-runtime:{component}",
            )
            for component in components
            if not (component == "audio" and outdated_audio)
        )
        return job_ids[0]

    def reconcile_ai(self) -> list[str]:
        versions = self.models.runnable_component_versions()
        if not any(versions.values()):
            return []
        with self.db.read() as conn:
            transient_index_video_ids: set[str] = set()
            for failed in conn.execute(
                "SELECT payload_json FROM jobs WHERE kind='index_video' AND status='failed' "
                "AND (lower(coalesce(error,'')) LIKE '%serialization failure%' "
                "OR lower(coalesce(error,'')) LIKE '%deadlock detected%' "
                "OR lower(coalesce(error,'')) LIKE '%could not obtain lock%' "
                "OR lower(coalesce(error,'')) LIKE '%数据库事务冲突%')"
            ).fetchall():
                try:
                    payload = json.loads(failed["payload_json"])
                except (TypeError, json.JSONDecodeError):
                    continue
                if isinstance(payload, dict) and payload.get("video_id"):
                    transient_index_video_ids.add(str(payload["video_id"]))
            rows = conn.execute(
                "SELECT id,status,fingerprint,indexed_fingerprint,basic_fingerprint,visual_model_version,"
                "ocr_model_version,faces_model_version,audio_model_version "
                "FROM videos WHERE available=1 ORDER BY created_at"
            ).fetchall()
        queued: list[str] = []
        for row in rows:
            basic_ready = row["basic_fingerprint"] == row["fingerprint"]
            if row["status"] == "pending" or not row["basic_fingerprint"]:
                queued.append(
                    self.jobs.enqueue(
                        "index_video",
                        {"video_id": row["id"], "reconcile": True},
                        dedupe_key=f"index:{row['id']}",
                    )
                )
                continue
            recovering_transient_index = (
                row["id"] in transient_index_video_ids and row["indexed_fingerprint"] != row["fingerprint"]
            )
            if not basic_ready and not recovering_transient_index:
                continue
            frame_missing = recovering_transient_index or any(
                versions[name] and row[f"{name}_model_version"] != versions[name] for name in ("visual", "ocr", "faces")
            )
            if frame_missing:
                queued.append(
                    self.jobs.enqueue(
                        "index_video",
                        {"video_id": row["id"], "reconcile": True},
                        dedupe_key=f"index:{row['id']}",
                    )
                )
            elif basic_ready and versions.get("audio") and row["audio_model_version"] != versions["audio"]:
                queued.append(
                    self.jobs.enqueue(
                        "transcribe_audio",
                        {"video_id": row["id"]},
                        dedupe_key=f"audio:{row['id']}",
                    )
                )
        return queued

    def reconcile_audio_quality(self) -> dict[str, int]:
        """Keep legacy text searchable while scheduling the revised pipeline."""

        with self.db.read() as conn:
            rows = conn.execute(
                "SELECT v.id,v.audio_detected_language,v.audio_quality_score,v.audio_rejected_segments,"
                "e.id AS entry_id,e.start_ms,e.end_ms,e.raw_text "
                "FROM videos v LEFT JOIN text_entries e ON e.video_id=v.id AND e.kind='audio' "
                "WHERE v.available=1 AND v.audio_model_version IS NOT NULL AND v.audio_index_revision<? "
                "ORDER BY v.id,e.start_ms,e.id",
                (SPEECH_INDEX_REVISION,),
            ).fetchall()
        grouped: dict[str, list] = {}
        languages: dict[str, str | None] = {}
        prior_quality: dict[str, float | None] = {}
        prior_rejected: dict[str, int] = {}
        for row in rows:
            grouped.setdefault(row["id"], []).append(row)
            languages[row["id"]] = row["audio_detected_language"]
            prior_quality[row["id"]] = row["audio_quality_score"]
            prior_rejected[row["id"]] = int(row["audio_rejected_segments"] or 0)
        flagged = current = 0
        for video_id, entries in grouped.items():
            scored = []
            bad_ids: list[str] = []
            flags: list[str] = []
            language = normalize_language(languages.get(video_id))
            suspicious_language = language in {"nn", "jw"} or (
                self.settings.audio_language_policy == "zh_priority" and language not in {None, "zh"}
            )
            legacy_low_quality = (
                prior_quality.get(video_id) is not None and float(prior_quality[video_id]) < 0.55
            ) or prior_rejected.get(video_id, 0) > 0
            if suspicious_language:
                flags.append("untrusted_language")
            if legacy_low_quality:
                flags.append("legacy_low_quality")
            for entry in entries:
                if not entry["entry_id"]:
                    continue
                quality = transcript_quality(
                    entry["raw_text"],
                    max(1, int(entry["end_ms"] or 1) - int(entry["start_ms"] or 0)),
                    expected_language=languages.get(video_id),
                )
                scored.append(quality.score)
                flags.extend(quality.flags)
                if not quality.accepted:
                    bad_ids.append(entry["entry_id"])
            # Revision 4 changes language selection, segmentation and decoding.
            # Structural checks cannot prove old words were heard correctly,
            # therefore every prior revision is stale. Existing entries remain
            # searchable until the replacement transaction succeeds.
            flags.append("legacy_speech_pipeline")
            with self.db.transaction() as conn:
                conn.execute(
                    "UPDATE videos SET audio_model_version=NULL,audio_quality_score=?,"
                    "audio_rejected_segments=?,audio_quality_flags_json=?,updated_at=? WHERE id=?",
                    (
                        min(scored) if scored else float(prior_quality.get(video_id) or 0),
                        max(len(bad_ids), prior_rejected.get(video_id, 0)),
                        json.dumps(list(dict.fromkeys(flags)), ensure_ascii=False, separators=(",", ":")),
                        utcnow(),
                        video_id,
                    ),
                )
                flagged += 1
        return {"scanned": len(grouped), "flagged": flagged, "current": current}

    async def start(self) -> None:
        self.events.bind()
        recovered_jobs = await asyncio.to_thread(self.jobs.recover_stale)
        if recovered_jobs:
            logger.warning("recovered %s jobs left by a previous process", recovered_jobs)
        recovered_uploads = await asyncio.to_thread(self.uploads.recover_pending)
        if recovered_uploads:
            logger.warning("reconnected %s unfinished uploads", recovered_uploads)
        cleaned_audio_workers = await asyncio.to_thread(self.speech.cleanup_orphaned_workers)
        if cleaned_audio_workers:
            logger.warning("cleaned %s orphaned audio workers during startup", cleaned_audio_workers)
        cleaned_audio_workdirs = await asyncio.to_thread(self.speech.cleanup_stale_workdirs)
        if cleaned_audio_workdirs:
            logger.warning("cleaned %s stale audio work directories during startup", cleaned_audio_workdirs)
        recovered_deleting = await asyncio.to_thread(self.deletions.recover_stale_deleting)
        if recovered_deleting:
            logger.warning("recovered %s stale visible deleting videos", recovered_deleting)
        await asyncio.to_thread(self._migrate_legacy_deletes)
        self.queue_missing_ai_runtime()
        await asyncio.to_thread(self._cancel_audio_for_pending_model_install)
        # Reconcile already-operational components after upgrades as well as
        # immediately after an install. Active dedupe keys make this idempotent.
        reconciled_ai = await asyncio.to_thread(self.reconcile_ai)
        if reconciled_ai:
            logger.warning(
                "queued %s safe AI reconciliation jobs, including recoverable lock failures",
                len(reconciled_ai),
            )
        self._background = [
            # Each resource class gets one worker. Compute remains strictly
            # serial while user-visible transfers and downloads can progress
            # independently; per-source write locking protects destinations.
            asyncio.create_task(self.jobs.run(lane="ai"), name="imagefind-ai-worker"),
            asyncio.create_task(self.jobs.run(lane="transfer"), name="imagefind-transfer-worker"),
            asyncio.create_task(self.jobs.run(lane="download"), name="imagefind-download-worker"),
            asyncio.create_task(self.jobs.run(lane="scan"), name="imagefind-scan-worker"),
            asyncio.create_task(self._recover_uploads(), name="imagefind-upload-recovery"),
            asyncio.create_task(self._scheduled_scans(), name="imagefind-periodic-scanner"),
            asyncio.create_task(self._watch_manager(), name="imagefind-watch-manager"),
            asyncio.create_task(self._maintenance(), name="imagefind-maintenance"),
            asyncio.create_task(self._repair_legacy_audio_quality(), name="imagefind-speech-quality-repair"),
            asyncio.create_task(self.diagnostics.monitor(self._stop), name="imagefind-loop-monitor"),
        ]

    async def _repair_legacy_audio_quality(self) -> None:
        """Audit legacy transcripts after the API and workers are available."""

        try:
            result = await asyncio.to_thread(self.reconcile_audio_quality)
            if result["flagged"]:
                queued = await asyncio.to_thread(self.reconcile_ai)
                logger.warning(
                    "flagged %s legacy audio transcripts and queued %s repair jobs",
                    result["flagged"],
                    len(queued),
                )
        except asyncio.CancelledError:
            raise
        except Exception:
            logger.exception("legacy audio quality reconciliation failed")

    async def stop(self) -> None:
        self._stop.set()
        self.jobs.stop()
        for task in self._background:
            task.cancel()
        await asyncio.to_thread(self.speech.close)
        await asyncio.to_thread(self.inference.close)
        for task in self._background:
            with contextlib.suppress(asyncio.CancelledError):
                await task
        try:
            await asyncio.to_thread(self.auth.flush_api_token_usage)
        except Exception:
            logger.exception("final API token usage flush failed during shutdown")
        await asyncio.to_thread(self.preview.close)
        await asyncio.to_thread(self.downloads.close)
        await asyncio.to_thread(self.openlist_native.close)
        await asyncio.to_thread(self.sources.close)
        await self.remote_http.aclose()
        await self.remote_http_insecure.aclose()
        await asyncio.to_thread(self.db.close)

    async def _recover_uploads(self) -> None:
        """Continuously reconnect upload rows whose worker job terminated.

        Startup recovery alone cannot repair a database-lock race that occurs
        after the service is already running.  ``recover_pending`` ignores
        healthy queued/running jobs, so this lightweight sweep is safe while
        browser and WebDAV transfers are active.
        """

        while not self._stop.is_set():
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=15)
                continue
            except TimeoutError:
                pass
            try:
                recovered = await asyncio.to_thread(self.uploads.recover_pending)
                if recovered:
                    logger.warning("reconnected %s orphaned uploads while running", recovered)
            except Exception:
                logger.exception("periodic upload recovery failed; the next sweep will retry")
            try:
                await asyncio.to_thread(self.auth.flush_api_token_usage)
            except Exception:
                logger.exception("periodic API token usage flush failed; the next sweep will retry")

    async def _scheduled_scans(self) -> None:
        while not self._stop.is_set():
            await asyncio.to_thread(self.uploads.cleanup)
            await asyncio.to_thread(self.storage.purge_expired)
            for source in self.sources.list_sources():
                if source["enabled"]:
                    self.jobs.enqueue(
                        "scan_source",
                        {"source_id": source["id"]},
                        dedupe_key=f"scan:{source['id']}",
                    )
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=max(300, self.settings.scan_interval_seconds))
            except TimeoutError:
                pass

    async def _maintenance(self) -> None:
        last_history_cleanup = 0.0
        while not self._stop.is_set():
            now = time.monotonic()
            try:
                await asyncio.to_thread(self._cleanup_expired_state)
                await asyncio.to_thread(self.backups.cleanup_exports)
                if now - last_history_cleanup >= 3600:
                    await asyncio.to_thread(self.jobs.cleanup_history)
                    last_history_cleanup = now
            except Exception:
                logger.exception("periodic lifecycle cleanup failed")
            try:
                await asyncio.to_thread(self.sources.rclone.reconcile_orphans)
            except Exception:
                logger.exception("periodic rclone reconciliation failed")
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=60)
            except TimeoutError:
                pass

    def _cleanup_expired_state(self) -> None:
        now = utcnow()
        with self.db.transaction() as conn:
            rows = conn.execute("DELETE FROM query_images WHERE expires_at<? RETURNING path", (now,)).fetchall()
            conn.execute("DELETE FROM gateway_media_tokens WHERE expires_at<?", (now,))
            conn.execute("DELETE FROM sessions WHERE expires_at<?", (now,))
        for row in rows:
            try:
                Path(row["path"]).unlink(missing_ok=True)
            except OSError:
                logger.warning("unable to remove expired query image", exc_info=True)

    async def _watch_one(self, source_id: str, path: str) -> None:
        try:
            async for changes in awatch(path, recursive=True, debounce=2000, stop_event=self._stop):
                if changes:
                    self.jobs.enqueue(
                        "scan_source",
                        {"source_id": source_id},
                        dedupe_key=f"scan:{source_id}",
                        delay_seconds=2,
                    )
        except (FileNotFoundError, PermissionError, OSError):
            logger.warning("Unable to watch source %s at %s", source_id, path, exc_info=True)

    async def _watch_manager(self) -> None:
        watchers: dict[str, tuple[str, asyncio.Task]] = {}
        while not self._stop.is_set():
            current: dict[str, str] = {}
            for source in self.sources.list_sources():
                if source["enabled"] and source["kind"] == "local":
                    current[source["id"]] = source["config"]["path"]
            for source_id, (path, task) in list(watchers.items()):
                if source_id not in current or current[source_id] != path:
                    task.cancel()
                    watchers.pop(source_id)
            for source_id, path in current.items():
                if source_id not in watchers:
                    watchers[source_id] = (
                        path,
                        asyncio.create_task(self._watch_one(source_id, path), name=f"watch-{source_id}"),
                    )
            try:
                await asyncio.wait_for(self._stop.wait(), timeout=30)
            except TimeoutError:
                pass
        for _, task in watchers.values():
            task.cancel()
