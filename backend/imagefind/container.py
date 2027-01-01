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
from .content_hashes import ContentHashes
from .covers import CoverService
from .database import Database, utcnow
from .deletion import VideoDeletionService
from .diagnostics import Diagnostics, MaintenanceState
from .direct_access import DirectAccessService
from .direct_transfers import DirectTransfers
from .downloads import DownloadService
from .duplicates import DuplicateSuggestions
from .events import EventBroker
from .identity import IdentityService
from .indexer import Indexer
from .inference import (
    InferenceSupervisor,
    IsolatedEmbeddingService,
    IsolatedFaceService,
    IsolatedOcrService,
)
from .jobs import JobQueue
from .media import MediaService
from .media_deletions import MediaDeletions
from .models import ModelManager
from .openlist_native import OpenListNativeService
from .playback_quality import PlaybackQualityService
from .preview import PreviewService
from .remote_cache import RemoteMediaCache
from .resources import ResourceGovernor
from .runtime import RuntimeToolManager
from .scanner import Scanner
from .search import SearchService
from .security import AuthService, SecretStore
from .server_uploads import ServerUploads
from .sources import SourceService
from .storage import StorageService
from .storage_locations import StorageGate, StorageLocations
from .tags import TagSuggestionService
from .upload_runtime import UploadRuntime
from .uploads import UploadService
from .usage import StorageUsageService
from .vectors import make_vector_store

logger = logging.getLogger(__name__)


class Services:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.diagnostics = Diagnostics()
        self.maintenance = MaintenanceState()
        self.db = Database(settings.database_path)
        self.db.initialize()
        self.settings.storage_paths = self.db.setting("storage_paths", {}) or {}
        self.settings.prepare()
        self.storage_gate = StorageGate()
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
        self.secrets = SecretStore(settings.data_dir / ".secret-key")
        self.auth = AuthService(self.db, settings.session_days)
        self.identity = IdentityService(self.db, self.auth, self.secrets)
        self.runtime_tools = RuntimeToolManager(settings)
        self.sources = SourceService(self.db, settings, self.secrets, self.runtime_tools)
        self.resources = ResourceGovernor(self.db, settings)
        self.remote_cache = RemoteMediaCache(settings, self.sources, self.resources)
        self.storage = StorageService(self.db, settings, self.sources, self.resources)
        self.openlist_native = OpenListNativeService(self.db, settings, self.sources, self.secrets)
        self.storage.openlist_native = self.openlist_native
        self.direct_access = DirectAccessService(self.db, self.sources, self.openlist_native)
        self.vectors = make_vector_store(self.db)
        self.events = EventBroker()
        self.jobs = JobQueue(self.db, settings.job_poll_seconds, self.resources, self.events, settings=settings)
        self.backups = BackupService(self.db, settings, self.secrets, self.jobs)
        self.upload_runtime = UploadRuntime(settings)
        self.uploads = UploadService(self.db, settings, self.jobs, self.storage, self.openlist_native)
        self.downloads = DownloadService(self.db, settings, self.jobs, self.storage, self.secrets)
        self.server_uploads = ServerUploads(self)
        self.jobs.register("server_directory_upload", self.server_uploads.handle)
        self.direct_transfers = DirectTransfers(self)
        self.storage_usage = StorageUsageService(
            self.db,
            settings,
            self.sources.rclone,
            self.remote_cache,
            self.sources,
        )
        self.uploads.storage_usage = self.storage_usage
        self.resources.gpu_mode()
        self.resources.gpu_device()
        self.accelerator = AcceleratorService(settings)
        self.inference = InferenceSupervisor(settings, self.accelerator, governor=self.resources)
        self.embeddings = IsolatedEmbeddingService(settings, self.accelerator, self.inference)
        self.ocr = IsolatedOcrService(settings, self.accelerator, self.inference)
        self.faces = IsolatedFaceService(settings, self.accelerator, self.inference)
        self.models = ModelManager(
            settings,
            self.embeddings,
            self.ocr,
            self.faces,
            self.db,
            self.secrets,
        )
        self.runtime_tools.set_client_factory(self.models._client)
        self.media = MediaService(settings, self.runtime_tools, self.remote_cache)
        self.duplicates = DuplicateSuggestions(self.db, self.jobs)
        self.jobs.register("suggest_duplicates", self.duplicates.handle)
        from .thumbnail_repair import ThumbnailRepair
        self.thumbnail_repair = ThumbnailRepair(self)
        self.covers = CoverService(self.db, self.jobs, self.media, settings)
        self.jobs.register("set_video_cover", self.covers.handle)
        self.jobs.cover_cancelled = self.covers.cancel_queued
        self.preview = PreviewService(self.db, settings, self.media)
        self.playback_quality = PlaybackQualityService(self.preview)
        self.deletions = VideoDeletionService(
            self.db, self.jobs, self.storage, self.vectors, self.preview, settings, self.remote_cache
        )
        self.media_deletions = MediaDeletions(self)
        self.jobs.register('media_delete', self.media_deletions.handle)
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
        self.indexer.covers = self.covers
        self.search = SearchService(self.db, self.embeddings, self.vectors)
        from .search_tasks import KIND, SearchTasks

        self.search_tasks = SearchTasks(self.db, self.jobs, self.search, self.embeddings)
        self.jobs.register(KIND, self.search_tasks.handle)
        self.tag_suggestions = TagSuggestionService(
            self.db,
            self.embeddings,
            self.vectors,
            self.jobs,
            model_version=lambda: self.models.component_versions().get("visual") or "",
        )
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
        self.jobs.register("transfer_upload", self.uploads.handle)
        self.jobs.register("install_models", self._install_models)
        self.jobs.register("prepare_ai_runtime", self._prepare_ai_runtime)
        self.jobs.register("suggest_tags", self.tag_suggestions.handle)
        self.jobs.register("aria2_download", self.downloads.handle)
        self.jobs.register("backup_export", self._backup_export)
        self.content_hashes = ContentHashes(self)
        self.jobs.register("hash_media", self.content_hashes.handle)
        self.storage_locations = StorageLocations(self)
        self.jobs.storage_gate = self.storage_gate
        self._background: list[asyncio.Task] = []
        self._stop = asyncio.Event()

    async def _backup_export(self, job_id: str, payload: dict) -> None:
        await asyncio.to_thread(self.backups.run_export, job_id, str(payload["backup_id"]))

    async def _install_models(self, job_id: str, payload: dict) -> None:
        archive_path = Path(payload["archive_path"]) if payload.get("archive_path") else None
        component = str(payload.get("component") or "all")
        labels = {"visual": "画面语义", "ocr": "OCR 文字", "faces": "人物识别", "all": "完整"}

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
        components = [component for component in ("visual", "ocr", "faces") if component in requested]
        if not components:
            return
        labels = {"visual": "画面语义", "ocr": "OCR 文字", "faces": "人物识别"}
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

    def queue_missing_ai_runtime(self) -> str | None:
        from .recognition import recognition_config

        enabled = recognition_config(self.db)
        components = [
            component for component in self.models.missing_runtime_components() if enabled.get(component, True)
        ]
        if not components:
            return None
        job_ids = [
            self.jobs.enqueue(
                "prepare_ai_runtime",
                {"components": [component]},
                dedupe_key=f"prepare-ai-runtime:{component}",
            )
            for component in components
        ]
        return job_ids[0]

    def reconcile_ai(self, manual: bool = True) -> list[str]:
        versions = self.models.runnable_component_versions()
        if manual:
            self.db.set_setting("recognition_manual_pending", [])
        else:
            for component in self.db.setting("recognition_manual_pending", []):
                if component in versions:
                    versions[component] = None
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
                "ocr_model_version,faces_model_version "
                "FROM videos WHERE available=1 ORDER BY created_at"
            ).fetchall()
        queued: list[str] = []
        for row in rows:
            basic_ready = row["basic_fingerprint"] == row["fingerprint"]
            if not basic_ready or not row["basic_fingerprint"]:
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
        return queued

    async def start(self) -> None:
        self.events.bind()
        recovered_jobs = await asyncio.to_thread(self.jobs.recover_stale)
        if recovered_jobs:
            logger.warning("recovered %s jobs left by a previous process", recovered_jobs)
        recovered_uploads = await asyncio.to_thread(self.uploads.recover_pending)
        if recovered_uploads:
            logger.warning("reconnected %s unfinished uploads", recovered_uploads)
        await asyncio.to_thread(self.models.cleanup_audio_artifacts)
        recovered_deleting = await asyncio.to_thread(self.deletions.recover_stale_deleting)
        if recovered_deleting:
            logger.warning("recovered %s stale visible deleting videos", recovered_deleting)
        await asyncio.to_thread(self._migrate_legacy_deletes)
        self.queue_missing_ai_runtime()
        # Reconcile already-operational components after upgrades as well as
        # immediately after an install. Active dedupe keys make this idempotent.
        reconciled_ai = await asyncio.to_thread(self.reconcile_ai, False)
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
            asyncio.create_task(self.jobs.run(lane="cover"), name="imagefind-cover-worker"),
            asyncio.create_task(self.jobs.run(lane="search"), name="imagefind-search-worker"),
            asyncio.create_task(self.thumbnail_repair.run(), name="thumbnail-repair"),
            asyncio.create_task(self._recover_uploads(), name="imagefind-upload-recovery"),
            asyncio.create_task(self._scheduled_scans(), name="imagefind-periodic-scanner"),
            asyncio.create_task(self._watch_manager(), name="imagefind-watch-manager"),
            asyncio.create_task(self._maintenance(), name="imagefind-maintenance"),
            asyncio.create_task(self.diagnostics.monitor(self._stop), name="imagefind-loop-monitor"),
        ]

    async def stop(self) -> None:
        await asyncio.to_thread(self.upload_runtime.pool.shutdown)
        self._stop.set()
        self.jobs.stop()
        for task in self._background:
            task.cancel()
        await asyncio.to_thread(self.inference.close)
        for task in self._background:
            with contextlib.suppress(asyncio.CancelledError):
                await task
        try:
            await asyncio.to_thread(self.auth.flush_api_token_usage)
        except Exception:
            logger.exception("final API token usage flush failed during shutdown")
        await asyncio.to_thread(self.playback_quality.close)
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
                if self.storage_gate.enter():
                    try:
                        recovered = await asyncio.to_thread(self.uploads.recover_pending)
                    finally:
                        self.storage_gate.leave()
                else:
                    recovered = 0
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
            # 上传清理与终态任务清理都跑在这里：线上的僵尸 running 行也由这一趟顺手修掉。
            try:
                if self.storage_gate.enter():
                    try:
                        cleaned = await asyncio.to_thread(self.uploads.cleanup)
                    finally:
                        self.storage_gate.leave()
                else:
                    cleaned = 0
                self.maintenance.record_upload_cleanup(int(cleaned or 0))
            except Exception:
                logger.exception("periodic upload cleanup failed; the next sweep will retry")
            try:
                purged = await asyncio.to_thread(self.jobs.purge_expired)
                self.maintenance.record_job_purge(int((purged or {}).get("removed", 0)))
            except Exception:
                logger.exception("periodic job purge failed; the next sweep will retry")
            try:
                lost = await asyncio.to_thread(self.jobs.recover_lost_heartbeats)
                self.maintenance.record_lost_process_recovery(
                    int((lost or {}).get("requeued", 0)), int((lost or {}).get("failed", 0))
                )
            except Exception:
                logger.exception("lost-process recovery failed; the next sweep will retry")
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
                if self.storage_gate.enter():
                    try:
                        await asyncio.to_thread(self._cleanup_expired_state)
                        await asyncio.to_thread(self.backups.cleanup_exports)
                    finally:
                        self.storage_gate.leave()
                if now - last_history_cleanup >= 3600:
                    await asyncio.to_thread(self.jobs.cleanup_history)
                    last_history_cleanup = now
            except Exception:
                logger.exception("periodic lifecycle cleanup failed")
            try:
                await asyncio.to_thread(self.inference.cleanup_compile_cache)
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
            self.search_tasks.cleanup(conn, now)
            rows = conn.execute(
                "DELETE FROM query_images i WHERE i.expires_at<? "
                "AND NOT EXISTS (SELECT 1 FROM search_tasks s WHERE s.image_id=i.id) RETURNING i.path",
                (now,),
            ).fetchall()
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
