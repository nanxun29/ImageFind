/*
 * ImageFind 正式前端共享数据模型。
 *
 * 这些类型从 `App.tsx` 原样抽出，字段、可选性与字面量联合类型均未改动，
 * 目的是让页面、对话框与共享组件可以跨文件引用同一份契约。
 * 后端接口形状变化时只改这里。
 */

export type Page = "home" | "search" | "library" | "series" | "tags" | "actors" | "uploads" | "tasks" | "profile" | "settings" | "player";

export type Source = {
  id: string; kind: "local" | "webdav"; name: string; status: string; enabled: boolean;
  last_scan_at?: string; last_error?: string; has_password?: boolean; config: Record<string, string | boolean | number>;
};

export type Video = {
 media_type?: "image"|"video"; mime_type?:string; image_format?:string; preview_url?:string;
  id: string; source_id: string; display_name: string; title: string; source_key: string;
  source_name: string; source_kind: string; source_driver: string; source_mode?: string;
  size_bytes: number; modified_at?: string; duration_ms?: number; width?: number; height?: number;
  codec?: string; video_bitrate_bps?: number; container_bitrate_bps?: number;
  status: string; available: boolean; error?: string; catalog_code?: string; studio?: string;
  series?: string; release_date?: string; description?: string;
  /**
   * 演员与标签。
   *
   * 后端 `/videos` 返回的是对象数组（带 id/name），不是字符串数组 —— 这一点原先在类型里写错成
   * `string[]`，导致按字符串数组消费时把对象当 React 子节点渲染，整个播放器页白屏。
   * 类型放宽以描述真实契约；消费方用 `actorNames()` / `videoTagNames()` 归一化。
   */
  actors: Array<string | { id: string; name: string }>;
  tags: Array<string | { id: string; name: string }>;
  collection_id?: string; collection_name?: string; collection_position?: number;
  collection_item_id?: string; collection_parent_id?: string | null; collection_path?: string[];
  tag_items: TagItem[]; liked: boolean; favorited: boolean; favorited_at?: string|null; progress_ms: number; completed: boolean;
  last_played_at?: string|null; created_at?: string; updated_at?: string;
  thumbnail_url?: string; cover_version?:string; playback_url: string; download_url: string;
};

export type Result = {
 media_type?: "image"|"video"; preview_url?:string;
  frame_id: string; video_id: string; display_name: string; source_name: string; source_kind: string;
  timestamp_ms: number; segment_start_ms: number; segment_end_ms: number; thumbnail_url: string;
  playback_url: string; score: number; near_duplicate?: boolean; match_sources: string[];
  match_details?: Array<{ type: string; text: string; start_ms: number; end_ms: number }>;
  catalog_code?: string;
};

export type RecognitionType = "visual" | "ocr" | "person" | "subtitle" | "metadata";

export type UploadTask = {
  id: string; filename: string; title?: string; source_id: string; status: string; progress: number;
  bytes_received: number; size_bytes: number; message?: string; error?: string; created_at?: string; updated_at?: string; video_id?: string | null; thumbnail_url?: string | null;
  relative_path: string; chunk_size: number; total_chunks: number; received_chunks: number[];
  stage?: string; stage_label?: string; stages?: Array<{ key: string; state: "pending" | "active" | "completed" | "failed" | "cancelled"; progress: number; label: string }>; failure_stage?: "transfer" | "commit" | "catalog";
  can_cancel?: boolean; can_retry?: boolean; can_discard?: boolean; requires_reupload?: boolean;
  recovery_state?: "receiving" | "available" | "catalog" | "missing" | "released"; recovery_mode?: "original" | "encrypted" | "catalog";
  content_sha256?: string; deduplicated?: boolean; retry_count?: number; next_retry_at?: string;
  transferred_bytes?: number; resume_mode?: "restart" | "offset" | "deduplicated";
  phase?: "receiving" | "queued" | "encrypting" | "transferring" | "external_copying" | "external_verifying" | "indexing" | "completed" | "failed" | "cancelled";
  storage_backend?: "legacy_webdav" | "openlist_native"; receive_progress?: number;
  external_progress?: number; external_status?: string; external_task_ref?: string;
  collection_id?: string; collection_parent_id?: string; tag_ids?: string[]; origin?: "browser" | "webdav";
};

// purgeable 由 /v1/uploads 分页载荷给出（不依赖当前页），用来给「清理」按钮标数。
export type UploadPurgeable = { failed: number; cancelled: number; completed: number; will_free_bytes: number };
export type UploadPage = { items: UploadTask[]; status_items: UploadTask[]; active_count: number; failed_count: number; page: number; page_size: number; total: number; pages: number; terminal_count?: number; purgeable?: UploadPurgeable };
export type UploadFilters = { status: "all" | "active" | "failed" | "completed" | "cancelled"; source_id: string; query: string };

export type DownloadTask = {
  id: string; kind: "url" | "magnet" | "torrent"; display_name: string; source_id: string; relative_path: string;
  status: string; progress: number; total_bytes: number; completed_bytes: number; download_speed: number;
  error?: string; files: string[]; created_at: string;
};

export type Person = { id: string; name: string; face_count: number; thumbnail_url?: string; is_named: boolean; hidden?: boolean; actor_id?: string };
export type Actor = { id: string; name: string; video_count: number; thumbnail_url?: string; person_id?: string; aliases?: string[] };
export type JobLane = "ai" | "transfer" | "download" | "scan";
export type InferenceDiagnostics = { requested_device?: string; actual_device?: string; primary_backend?: string; language_candidates?: string[]; selected_language?: string; fallback_scope?: "job" | "component" | null; fallback_reason?: string | null; gpu_quality_score?: number | null; cpu_verification_quality?: number | null };
export type Job = { id: string; kind: string; lane?: JobLane; status: string; progress: number; message?: string; error?: string; attempts: number; created_at: string; started_at?: string; finished_at?: string; heartbeat_at?: string; pause_reason?: string; cancel_requested?: number; inference_diagnostics?: InferenceDiagnostics; video_id?: string | null; video_title?: string | null };
export type JobPage = { items: Job[]; page: number; page_size: number; total: number; pages: number; retryable_failed_count: number; terminal_count?: number };
// 后端契约：POST /v1/jobs/purge 与 POST /v1/uploads/purge 的回执形状。
export type PurgeResult = { matched: number; removed: number; skipped_active: number; freed_bytes: number; will_free_bytes?: number; job_ids?: string[]; upload_ids?: string[] };
export type JobSort = "recent" | "oldest" | "failed_first";

export type FileItem = { key: string; name: string; is_dir: boolean; size_bytes: number; modified_at?: string };
export type TrashItem = { id: string; source_id: string; display_name: string; original_key: string; size_bytes: number; deleted_at: string; expires_at: string };
export type TagItem = { id: string; name: string; group_id: string; group_name: string; selection_mode: "single" | "multi" };
export type Tag = TagItem & { ai_enabled: boolean; ai_method: "visual" | "text" | "examples"; example_threshold?:number; ai_description: string; ai_threshold: number; match_terms: string[]; video_count: number };
export type TagGroup = { id: string; name: string; selection_mode: "single" | "multi"; sort_order: number; tag_count: number; video_count: number; tags: Tag[] };
export type Suggestion = { id: string; video_id: string; video_title?: string; tag_id: string; tag_name: string; group_id: string; group_name: string; selection_mode: "single" | "multi"; confidence: number; status: string; evidence: Array<{ kind: string; text?: string; frame_id?: string; thumbnail_url?: string; timestamp_ms?: number; start_ms?: number; score?: number }> };

export type ThemePreference = "system" | "light" | "dark";
export type CollectionViewMode = "index" | "detail" | "manage";
export type CollectionRoute = { mode: CollectionViewMode; id?: string };
export type Preferences = { autoplay: boolean; mask_covers: boolean; theme: ThemePreference; home_video_columns: 1 | 2; upload_paths: Record<string, string>; notifications_seen_at?: string };
export type ActivityItem = { id: string; type: string; kind: string; status: string; message?: string; error?: string; timestamp: string; progress?: number };

export type BackupStatus = { empty: boolean; can_restore: boolean; blockers: Record<string, number>; business_counts: Record<string, number>; supported_format_versions: number[]; max_upload_bytes: number; max_extract_bytes: number };
export type BackupResult = { scope: "keys" | "full"; created_at: string; source_app_version: string; counts: Record<string, number>; scan_jobs: Array<{ source_id: string; job_id: string }>; warnings: string[] };
export type BackupExport = { id: string; job_id?: string; scope: "keys" | "full"; status: "queued" | "running" | "completed" | "failed"; filename?: string; size_bytes?: number; error?: string; created_at?: string; finished_at?: string; expires_at?: string };

export type Profile = { nickname: string; avatar: { text: string; color: string; accent?: string }; role: string; created_at?: string; counts: { favorites: number; likes: number; history: number; continue_watching: number } };
export type CollectionItem = { id: string; name: string; description: string; cover_video_id?: string; video_count: number; duration_ms: number; thumbnail_url?: string; created_at?: string; updated_at?: string };
export type HomeVideoSection = { id: string; title: string; total: number; items: Video[]; tag_id?: string; group_name?: string };
export type HomeFeed = { video_count: number; updated_at?: string; recent: HomeVideoSection; collections: { total: number; items: CollectionItem[] }; categories: HomeVideoSection[]; people: Actor[]; unorganized: HomeVideoSection | null };
export type CollectionTreeItem = { id: string; collection_id: string; parent_id?: string | null; kind: "group" | "video"; name?: string; video_id?: string; position: number; path: string[]; duration_ms: number; video_count?: number; children?: CollectionTreeItem[]; video?: Video };
export type CollectionDetail = CollectionItem & { videos: Video[]; items: CollectionTreeItem[] };
export type VideoMarker = { id: string; video_id: string; position_ms: number; title?: string; created_at: string; updated_at: string };

export type StorageEntry = { bytes: number | null; available: boolean; mode?: string; reason?: string; active_bytes?: number; reclaimable_bytes?: number; entries?: number; children?: Record<string, StorageEntry>; locations?: Array<{ source_id: string; name: string; path: string; bytes: number; available: boolean; reason?: string }>; instances?: Array<{ source_id: string; instance_id: string; state: string; active_refs: number; cache_bytes: number; runtime_bytes: number; last_access_at?: string | null }> };
export type StorageUsage = { schema_version?: number; collected_at?: string; disk: { total_bytes: number; used_bytes: number; available_bytes: number }; app_bytes: number; categories: Record<string, StorageEntry>; cached_seconds?: number };
export type SourceCapacity = { source_id: string; scope: "local" | "remote"; status: "available" | "unsupported" | "unreachable"; total_bytes: number; used_bytes: number; available_bytes: number; provider: "local" | "rclone" | "webdav" | "manual"; collected_at: string; cached_seconds: number; reason?: string };

export type ResourceLaneStatus = { limit: number; running: number; queued: number; paused: number; pressure_reason?: string };
export type DatabaseResourceStatus = { engine: "postgresql"; journal_mode: "server"; writer_queue_depth: number; writer_active: boolean; last_wait_ms: number; max_wait_ms: number; lock_retry_count: number; slow_transaction_count: number; pool_size?: number; pool_in_use?: number; pool_idle?: number; pool_waiters?: number };
export type ResourceProfile = "quiet" | "balanced" | "turbo";
export type ResourceIoStatus = { supported: boolean; state: "normal" | "paused" | "emergency"; scope?: "data_volume" | "system"; some_avg10: number; some_avg60: number; full_avg10: number; full_avg60: number; effective_limit_bytes: number; volume_supported?: boolean; volume_sampled?: boolean; volume_device?: string; volume_mount_point?: string; volume_in_flight?: number; volume_utilization_percent?: number };
export type AiGpuMode = "low" | "balanced" | "throughput";
export type ResourceStatus = { profile: ResourceProfile; ai_gpu_mode?: AiGpuMode; ai_gpu_profile?: { mode: AiGpuMode; selected_mode?: AiGpuMode; degraded?: boolean; hint: string; streams: number; batch_size: number }; gpu?: { supported: boolean; utilization_percent?: number | null; engines: Record<string, number | null>; memory_supported: boolean; memory_total_bytes?: number | null; memory_used_bytes?: number | null; collector?: string | null; reason?: string | null; collected_at: string }; manual_pause: boolean; manual_transfer_pause?: boolean; pressure_reason?: string; running_jobs: number; paused_jobs: number; cpu_percent: number; memory_total_bytes: number; memory_available_bytes: number; disk_available_bytes: number; database?: DatabaseResourceStatus; lanes?: Record<JobLane, ResourceLaneStatus>; policy: { cpu_pause_percent: number; cpu_resume_percent: number; memory_reserve_mb: number; memory_reserve_percent: number; disk_reserve_gb: number }; io?: ResourceIoStatus; remote_cache?: { limit_bytes: number; used_bytes: number; active_bytes: number; evictable_bytes: number; entries: number; downloading: number }; rclone?: { managed: number; orphaned: number; draining: number; verifying: number; unresolved: number; reclaimed: number; last_checked_at?: string; next_check_seconds: number; reasons: Record<string, number>; cache_bytes: number; vfs_cache_bytes?: number; active_cache_bytes?: number; reclaimable_cache_bytes?: number; runtime_bytes?: number; encryption_staging_bytes?: number; instances?: StorageEntry["instances"] } };

export type WebDavServerConfig = { enabled: boolean; source_id: string | null; relative_path: string; url: string; username: string; direct_access: boolean; direct_port: number; gateway_supported: false };

export type PullRefreshPhase = "idle" | "pulling" | "ready" | "refreshing" | "settling";
export type PlayerPointerState = { id: number; x: number; y: number; position: number; preview: number; axis: "pending" | "horizontal" | "vertical"; held: boolean; priorRate: number; pointerType: string; controlsVisibleAtStart: boolean };

export type AccessMode = "direct" | "gateway";
export type ModelComponent = "visual" | "ocr" | "faces";
export type ModelInstallation = { job_id: string; status: "queued" | "running" | "failed" | "completed"; progress: number; message?: string; error?: string };
export type LoadStatus = { phase: "idle" | "loading" | "ready" | "error"; refreshing: boolean; error?: string };
export type AppResource = "home" | "sources" | "videos" | "uploads" | "downloads" | "people" | "actors" | "groups" | "preferences" | "activity" | "profile" | "collections";

export type AppHistoryState =
  | { kind: "page"; page: Page; scrollY: number; videoId?: string; position?: number; homeSection?: string; collectionId?: string; collectionMode?: CollectionViewMode }
  | { kind: "more"; page: Page; scrollY: number };

export type DialogRequest = {
  kind: "confirm" | "input" | "choice"; title: string; message?: string; defaultValue?: string; danger?: boolean;
  confirmLabel?: string; cancelLabel?: string;
  resolve: (value: boolean | string | null) => void;
};
