# App.tsx Structural Map (pre-split)

Snapshot: `imagefind/frontend/src/App.tsx`, **2327 lines** (77 of them blank), 371,563 bytes, CRLF.
Line numbers below are from the file as-is (read-tool numbering, blank lines included) and were
verified one by one — they are the authority for mechanical moves.

Companion files read for context: `frontend/src/api.ts` (178 lines), `frontend/src/main.tsx` (20 lines),
`frontend/src/styles.css` (used only for the CSS-side facts in §7/§8).

Everything in this file lives in **one module**. There are no imports between App.tsx's own
declarations, so line ranges are also dependency boundaries — but note the two module-level
mutable singletons in §9 (`showAppDialog`, `showToast`) and the `imagefind-search` custom event,
which are the only cross-module communication channels inside the file.

---

## 0. How the module is wired

| Piece | Location | Notes |
|---|---|---|
| Entry | `main.tsx:18-20` | `ReactDOM.createRoot(#root).render(<React.StrictMode><App/></React.StrictMode>)`. **StrictMode double-invokes effects in dev** — any extracted hook must stay idempotent (App's `check()`/`reloadAll()` already are). |
| API base | `api.ts:12` | `appBase = normaliseBase(window.__IMAGEFIND_BASE__)`; `"/"` means direct mode, otherwise gateway mode under `/<base>/`. |
| API prefix | `api.ts:93` | every `api(path)` call becomes `fetch(appUrl(\`/api/v1${path}\`))` — so all paths in §3 are **relative to `/api/v1`**. |
| GET de-duplication | `api.ts:111-125` | concurrent GETs with the same path share one promise (`inflightReads`). |
| Auth | `api.ts:85-109` | `X-CSRF-Token`, `X-ImageFind-Gateway-Session`; a 401 on gateway retries once after `POST /api/v1/auth/gateway`. |
| Access flags on `<html>` | `main.tsx:7`, `App.tsx:2158-2162` | `documentElement.dataset.imagefindAccess = appBase==="/"?"direct":"gateway"`; `document.body.classList.toggle("access-gateway-body", …)`. |
| Viewport vars | `main.tsx:9-16` | resize/visualViewport handler sets `--imagefind-visual-height` and `--imagefind-sheet-height` (used by mobile sheets/dialogs in CSS). |

---

## 1. Every top-level declaration, in line order

Kind legend: **type** = type alias, **const** = module constant, **fn** = plain function,
**hook** = custom hook, **cmp** = React component.

| Line | Kind | Name | Purpose |
|---:|---|---|---|
| 17 | type | `Page` | Union of the 11 routable pages: `home,search,library,series,tags,actors,uploads,tasks,profile,settings,player`. |
| 18 | type | `Source` | A media source (local / webdav / alist / openlist) + its `config` bag, status and password flag. |
| 22 | type | `Video` | Core video record: identity, source fields, catalog metadata, actors/tags, collection fields, per-user flags (`liked`,`favorited`,`progress_ms`,`completed`), `thumbnail_url`/`playback_url`/`download_url`. |
| 34 | type | `Result` | One search hit: frame id, timestamp, thumbnail/playback URL, score, `near_duplicate`, `match_sources`, `match_details`. |
| 41 | type | `RecognitionType` | Search channel union: `visual,ocr,person,subtitle,metadata`. |
| 42 | type | `UploadTask` | Upload job: chunk protocol fields, `stage`/`stages` progress, failure/recovery state, phase, storage backend, collection/tag assignment. |
| 57 | type | `UploadPurgeable` | Purge preview counters shipped with the `/uploads` page payload. |
| 58 | type | `UploadPage` | Paginated upload payload (`items`, `status_items`, counts, page info). |
| 59 | type | `UploadFilters` | Upload list filter shape (`status`,`source_id`,`query`). |
| 62 | const | `UPLOAD_STATUS_TEXT` | Single status→Chinese label table shared by the status pill and the status filter. |
| 63 | fn | `uploadStatusText` | Label lookup with `"上传中"` fallback. |
| 65 | type | `DownloadTask` | Background download record (url/magnet/torrent, progress, files, speed). |
| 70 | type | `Person` | Face cluster (`face_count`, `is_named`, optional `actor_id`). |
| 71 | type | `Actor` | Actor record (video_count, thumbnail, person link, aliases). |
| 72 | type | `JobLane` | Job lane union `ai,transfer,download,scan`. |
| 73 | type | `InferenceDiagnostics` | AI device/language/fallback diagnostics attached to a job. |
| 74 | type | `Job` | Background job record (status, progress, lane, attempts, heartbeat, pause reason, diagnostics). |
| 75 | type | `JobPage` | Paginated jobs payload + `retryable_failed_count`. |
| 77 | type | `PurgeResult` | Receipt shape of `POST /jobs/purge` and `POST /uploads/purge`. |
| 78 | type | `JobSort` | Job sort union `recent,oldest,failed_first`. |
| 79 | const | `JOB_SORTS` | Sort options with Chinese labels. |
| 80 | type | `FileItem` | Source file/dir entry (`key`,`name`,`is_dir`,`size_bytes`). |
| 81 | type | `TrashItem` | Trashed source file with delete/expiry timestamps. |
| 82 | type | `TagItem` | Minimal tag (id, name, group, selection mode) used on videos. |
| 83 | type | `Tag` | `TagItem` + AI config (`ai_enabled`,`ai_method`,`ai_description`,`ai_threshold`,`match_terms`) + `video_count`. |
| 84 | type | `TagGroup` | Tag group with its tags and counts. |
| 85 | type | `Suggestion` | AI tag suggestion + `evidence[]` frames. |
| 86 | type | `ThemePreference` | `system,light,dark`. |
| 87 | type | `CollectionViewMode` | `index,detail,manage`. |
| 88 | type | `CollectionRoute` | `{mode, id?}` — the collection sub-route payload. |
| 89 | type | `Preferences` | User preferences payload (autoplay, mask_covers, theme, home_video_columns, upload_paths, notifications_seen_at). |
| 90 | type | `ActivityItem` | One entry of the activity/notification feed. |
| 91 | type | `BackupStatus` | Backup capability + blockers + size limits. |
| 92 | type | `BackupResult` | Restore outcome (scope, counts, scan jobs, warnings). |
| 93 | type | `BackupExport` | A generated backup archive and its job status. |
| 94 | type | `Profile` | Profile (nickname, generated avatar, role) + counts (favorites/likes/history/continue_watching). |
| 95 | type | `CollectionItem` | Collection summary (name, cover, counts, duration). |
| 96 | type | `HomeVideoSection` | A home-feed rail (`id`,`title`,`total`,`items`,`tag_id`,`group_name`). |
| 97 | type | `HomeFeed` | `/home` payload: counts, recent rail, collections, categories, people, unorganized rail. |
| 98 | type | `CollectionTreeItem` | Node of a collection tree (group or video), with depth `path` and children. |
| 99 | type | `CollectionDetail` | `CollectionItem` + flat `videos` + tree `items`. |
| 100 | type | `VideoMarker` | A player bookmark/marker (position_ms, title). |
| 101 | type | `StorageEntry` | Recursive storage category entry (bytes, availability, locations, instances). |
| 102 | type | `StorageUsage` | `/storage/usage` payload (disk + per-category breakdown). |
| 103 | type | `SourceCapacity` | Per-source capacity probe result. |
| 104 | type | `ResourceLaneStatus` | Per-lane limit/running/queued/paused. |
| 105 | type | `DatabaseResourceStatus` | PostgreSQL writer/pool/lock status. |
| 106 | type | `ResourceProfile` | `quiet,balanced,turbo`. |
| 107 | type | `ResourceIoStatus` | I/O pressure state (normal/paused/emergency) + volume sampling. |
| 108 | type | `AiGpuMode` | `low,balanced,throughput`. |
| 109 | type | `ResourceStatus` | `/system/resources` payload: profile, GPU, manual pause, CPU/memory/disk, lanes, policy, io, remote cache, rclone. |
| 110 | type | `WebDavServerConfig` | WebDAV server config (enabled, source, url, direct access/port). |
| 111 | type | `PullRefreshPhase` | `idle,pulling,ready,refreshing,settling`. |
| 112 | type | `PlayerPointerState` | Mutable gesture state for the player (pointer id/pos, axis, prior rate…). |
| 113 | type | `AccessMode` | `direct,gateway`. |
| 114 | type | `ModelComponent` | `visual,ocr,faces`. |
| 115 | type | `ModelInstallation` | Model install job status. |
| 116 | type | `LoadStatus` | Generic async resource state (`phase`,`refreshing`,`error`) used by every loader. |
| 117 | type | `AppResource` | Keys of the `loadStatus` map (12 resources). |
| 118 | type | `AppHistoryState` | `history.state.imagefindNavigation` union: `{kind:"page", …}` / `{kind:"more", …}` — see §6. |
| 122 | type | `DialogRequest` | Imperative dialog request: `kind:"confirm"\|"input"\|"choice"`, title/message/labels/danger + `resolve` callback. |
| 127 | fn | `normalizeCollectionDetail` | Fills `videos[]`/`items[]` for legacy `/collections/{id}` payloads. |
| 132 | const (mutable) | `showAppDialog` | Module-level slot the dialog host registers into; **module singleton**. |
| 133 | const (mutable) | `showToast` | Module-level slot the toast host registers into; **module singleton**. |
| 134 | fn | `appConfirm` | Promise-based confirm dialog via `showAppDialog`. |
| 135 | fn | `appPrompt` | Promise-based text input dialog. |
| 136 | fn | `appChoice` | Promise-based two-button choice dialog. |
| 137 | fn | `toast` | Fire-and-forget toast through `showToast`. |
| 139 | const | `idleLoad` | Factory for the idle `LoadStatus`. |
| 140 | fn | `mergeLoadStatus` | Combines several `LoadStatus` into one (loading > error > ready) for `AsyncBoundary`. |
| 148 | cmp | `SkeletonRows` | Skeleton placeholder rows. |
| 152 | cmp | `AsyncNotice` | Spinner + label loading notice. |
| 156 | cmp | `AsyncBoundary` | Loading/error/refresh wrapper around a page; renders retry button. |
| 161 | fn | `mobileScrollContainer` | Returns the `.content` element **only when ≤720 px**, else `null` — the switch for mobile scroll ownership. |
| 165 | fn | `scrollPosition` | Current scroll offset (mobile `.content` or `window.scrollY`). |
| 166 | fn | `scrollToPosition` | Scroll top with behavior on the right container. |
| 171 | fn | `scrollInstant` | Scroll with animation suppressed. |
| 176 | const | `THEME_STORAGE_KEY` | `"imagefind:theme"`. |
| 177 | fn | `storedTheme` | Reads theme from `documentElement.dataset.themePreference` or localStorage. |
| 181 | fn | `applyTheme` | Writes dataset/colorScheme/theme-color meta and persists to localStorage. |
| 190 | cmp | `AppDialogHost` | Renders the current `DialogRequest` as a modal (confirm/input/choice). |
| 200 | cmp | `ToastHost` | Renders transient toasts (auto-dismiss 2600 ms). |
| 206 | fn | `formatTime` | ms → `m:ss` / `h:mm:ss`. |
| 212 | fn | `formatSize` | bytes → human units. |
| 219 | const | `mediaExtensionPattern` | Regex fragment of media extensions. |
| 220 | fn | `cleanMediaTitle` | Strips hashes/extensions/path from a file name; produces `未命名影片 · xxxxxxxx`. |
| 236 | fn | `mediaTitle` | Prefers `title`, else `cleanMediaTitle(display_name)`. |
| 241 | fn | `resourceIoSummary` | Human sentence for `ResourceIoStatus`. |
| 252 | const | `storageLabels` | storage key → Chinese label table (single source of truth). |
| 253 | fn | `storageLabel` | Label lookup. |
| 254 | fn | `storageEntryNote` | "活动 X · 可清理 Y" note for a storage entry. |
| 260 | fn | `storageCategorySum` | Sums countable bytes of a category map. |
| 264 | cmp | `StorageBreakdown` | Storage category table + reconciliation against `app_bytes`. |
| 276 | cmp | `AvatarMark` | Generated gradient avatar (loading state included). |
| 282 | fn | `jobLabel` | Job kind → Chinese label. |
| 286 | const | `jobLaneLabels` | Lane → Chinese label. |
| 287 | fn | `jobLaneForKind` | Maps job kind to lane. |
| 294 | fn | `sourceLabel` | Source driver/mode → Chinese label (OpenList/AList/本地/WebDAV). |
| 304 | fn | `normalizeUploadPage` | Converts a legacy bare `UploadTask[]` to an `UploadPage`; also used for client-side filtered pages. |
| 315 | cmp | `UploadStatusButton` | Upload/badge button with mode (loading/failed/active/success/idle), subject + count text, a11y hint. |
| 336 | cmp | `PreferenceSwitch` | Labelled switch row. |
| 343 | const | `JOB_BADGE_INTERVAL_MS` | 15000 — badge poll period. |
| 344 | hook | `useJobFailureCounts` | Polls owned (`ai,scan`) and external (`transfer,download`) failed job counts every 15 s; returns `{owned,external}`. |
| 371 | cmp | `NavCountBadge` | Nav-item count badge (`99+` cap). |
| 376 | cmp | `ThemeSelector` | Theme radio group (system/light/dark). |
| 381 | cmp | `AuthScreen` | Login/setup screen (`POST /auth/login` or `/setup`); sets CSRF. |
| 415 | cmp | `GatewayAccessScreen` | Full-screen gateway access failure notice. |
| 424 | cmp | `Thumb` | `<img>` with load-error fallback state. |
| 434 | cmp | `VideoCard` | Library video tile; optional selection checkbox. |
| 452 | hook | `useRailState` | Rail scroll-edge state (`start`/`end`) via ResizeObserver + scroll listener. |
| 460 | cmp | `HomeVideoRail` | Home rail of videos with layout toggle (1/2 columns). |
| 466 | cmp | `HomeCollectionRail` | Home rail of collections. |
| 471 | cmp | `ContinueCard` | "Continue watching" card. |
| 477 | cmp | `PlayerPage` | Full player page: HLS/fallback preview, gestures, keyboard, markers, collection membership, like/favorite/progress save, delete. |
| 707 | cmp | `CollectionPickerDialog` | Modal to assign/move a video inside a collection tree. |
| 723 | cmp | `DirectoryPicker` | Source directory browser input (directories + manual entry). |
| 735 | cmp | `UploadDialog` | Chunked upload dialog: source/path, conflict mode, per-file title, collection+tags, progress. |
| 829 | cmp | `MetadataDialog` | Edit catalog metadata, actors, tags; load/decide/analyze tag suggestions. |
| 858 | cmp | `TagsPage` | Tag groups + pending AI suggestions page. |
| 879 | cmp | `TagEditor` | Tag create/edit dialog (incl. AI method/threshold/match terms). |
| 885 | cmp | `TrashDialog` | Full-screen source trash browser (restore / purge), rendered through a portal. |
| 933 | cmp | `LibraryPage` | Library page: sources CRUD (local/webdav/alist/openlist), file browser, trash, scan, upload. |
| 1024 | cmp | `UploadThumb` | Upload-task thumbnail with 404 fallback. |
| 1035 | type | `UploadPurgeScope` | `failed,cancelled,completed,terminal`. |
| 1036 | const | `UPLOAD_PURGE_SCOPES` | Purge scope options with labels. |
| 1037 | cmp | `UploadPurgeDialog` | Purge uploads with server-side preview (debounced) then execute. |
| 1098 | type | `JobPurgeScope` | `failed,completed,terminal`. |
| 1099 | const | `JOB_PURGE_SCOPES` | Purge scope options with labels. |
| 1100 | cmp | `JobCleanupDialog` | Purge jobs with preview then execute. |
| 1152 | cmp | `UploadsPage` | Transfer centre: uploads tab + downloads tab, filtering, paging, row actions, torrent/url add. |
| 1268 | cmp | `ActorsPage` | Actors / people tabs with editors. |
| 1276 | cmp | `ActorEditor` | Actor create/edit/merge dialog. |
| 1284 | cmp | `PersonEditor` | Person edit: rename, hide, merge, split, face list. |
| 1294 | cmp | `ProfilePage` | Profile page: overview/favorites/likes/history/account, bulk state changes, password change. |
| 1311 | fn | `collectionGroups` | Flattens a collection tree into `{item,depth}` rows. |
| 1316 | fn | `collectionItemById` | Finds a tree node by id. |
| 1319 | fn | `collectionSiblings` | Children of a parent node. |
| 1323 | cmp | `CollectionsPage` | Collections index/detail/manage: tree editing, drag-move, tag rules, cover, add/remove videos. |
| 1458 | cmp | `BackupPanel` | Backup/restore panel used inside Settings (export jobs, download, restore upload). |
| 1511 | cmp | `SettingsPage` | Settings with sections `ai,storage,backup,account,playback`: models/tokens/storage/resources/webdav/capacity. |
| 1716 | const | `OWNED_JOB_LANES` | `[["ai",…],["scan",…]]` — lanes the task centre owns. |
| 1717 | const | `EXTERNAL_JOB_LANES` | `["transfer","download"]`. |
| 1718 | const | `JOB_GROUP_PRIORITY` | Group sort order (failed→active→waiting→ended). |
| 1719 | const | `JOB_STATUS_TEXT` | Job status → Chinese label. |
| 1720 | const | `JOB_STATUS_SEGMENTS` | Status filter segments (key/label/query fragment). |
| 1727 | fn | `jobSegment` | Looks up a segment by key. |
| 1729 | fn | `jobGroupOf` | Job → group key (`failed/active/waiting/ended`). |
| 1730 | fn | `jobResourceWait` | True when a queued job is waiting for memory. |
| 1731 | fn | `jobStatusText` | Status text incl. "状态待回收" / "资源等待". |
| 1732 | fn | `jobChipTone` | CSS tone for the status chip. |
| 1733 | fn | `relativeTime` | Relative time string for timestamps. |
| 1745 | fn | `jobTerminal` | True when completed or cancelled. |
| 1746 | fn | `jobLaneGlyph` | Lane icon element. |
| 1749 | const | `JOB_SHORT_ID_LENGTH` | 6. |
| 1752 | fn | `jobShortId` | Shortens a job id for display. |
| 1759 | fn | `jobPrimary` | Primary label of a job (video title/id/kind label). |
| 1760 | fn | `jobSecondary` | Secondary label line. |
| 1765 | fn | `jobSummaryLine` | One-line job summary. |
| 1770 | fn | `groupFailedJobs` | Buckets rows for the task list, incl. stale/grouped failed jobs. |
| 1791 | fn | `moveSegment` | Arrow-key navigation across a segment/button strip. |
| 1802 | cmp | `TaskRow` | Single job row with retry/cancel/copy/select. |
| 1836 | cmp | `TaskGroupRow` | Collapsible group of failed jobs. |
| 1860 | cmp | `TaskCentrePage` | Task centre: lanes, status segments, search, sort, selection, batch retry, cleanup, resource panel, polling. |
| 2060 | cmp | `App` (**default export**) | Root: auth/status gate, resource loading, routing/history, polling/SSE, shell (topbar + sidebar + mobile sheet), page dispatch, dialog hosts. |

---

## 2. `App` component inventory (line 2060 – 2327)

`export default function App()` at **line 2060**. Body order: state → refs → custom hook → effects →
callbacks → plain functions → derived consts → early returns → JSX.

### 2.1 `useState`

| Line | Variable | Holds |
|---:|---|---|
| 2061 | `configured` / `setConfigured` | `boolean\|null` — `null` = still checking (`/status`). |
| 2061 | `authenticated` / `setAuthenticated` | Auth gate for the whole app. |
| 2062 | `liveEvents` / `setLiveEvents` | SSE (`/api/v1/events`) connection is open → slows polling. |
| 2063 | `accessMode` / `setAccessMode` | `direct` \| `gateway`, initialised from `appBase==="/"`. |
| 2063 | `gatewayError` / `setGatewayError` | Fatal gateway/auth message shown by `GatewayAccessScreen`. |
| 2064 | `page` / `setPage` | **Current page** (`Page`); written from `commitPage` and the popstate handler. |
| 2064 | `sidebarMini` / `setSidebarMini` | Desktop sidebar collapsed state (adds `.mini` to `.app-shell`). |
| 2065 | `sources` / `setSources` | `Source[]`. |
| 2065 | `videos` / `setVideos` | `Video[]` (library + home browse source of truth). |
| 2065 | `uploads` / `setUploads` | `UploadTask[]` — the *status_items* slice (active+failed) used for badges. |
| 2065 | `uploadPage` / `setUploadPage` | Full `UploadPage` (paged list + counts + purgeable). |
| 2065 | `downloads` / `setDownloads` | `DownloadTask[]`. |
| 2066 | `people` / `setPeople` | `Person[]`. |
| 2066 | `actors` / `setActors` | `Actor[]`. |
| 2066 | `groups` / `setGroups` | `TagGroup[]`. |
| 2067 | `profile` / `setProfile` | `Profile\|null`. |
| 2067 | `collections` / `setCollections` | `CollectionItem[]`. |
| 2068 | `loadStatus` / `setLoadStatus` | `Record<AppResource,LoadStatus>` — per-resource phase/refreshing/error, drives every `AsyncBoundary`. |
| 2069 | `homeFeed` / `setHomeFeed` | `HomeFeed\|null`. |
| 2069 | `homeBrowseKey` / `setHomeBrowseKey` | Which home rail is expanded ("浏览更多"); also encoded in history as `homeSection`. |
| 2069 | `homeBrowseItems` / `setHomeBrowseItems` | Accumulated videos of the expanded rail. |
| 2069 | `homeBrowseBusy` / `setHomeBrowseBusy` | "load more" in flight. |
| 2069 | `homeBrowseDone` / `setHomeBrowseDone` | All items of the expanded rail loaded. |
| 2069 | `collectionRoute` / `setCollectionRoute` | `CollectionRoute` (`index`/`detail`/`manage` + id) — second-level route for the series page. |
| 2070 | `preferences` / `setPreferences` | `Preferences`; seeded with `storedTheme()`. |
| 2070 | `activity` / `setActivity` | `ActivityItem[]` for the notifications popover. |
| 2070 | `unread` / `setUnread` | Unread notification count (badge). |
| 2071 | `query` / `setQuery` | Search box text (global topbar + search page). |
| 2071 | `results` / `setResults` | `Result[]` search hits. |
| 2071 | `searchBusy` / `setSearchBusy` | Initial search in flight. |
| 2071 | `searchMoreBusy` / `setSearchMoreBusy` | "load more" search in flight. |
| 2071 | `searchCursor` / `setSearchCursor` | Server cursor for `/search` pagination. |
| 2071 | `searchTotal` / `setSearchTotal` | Total candidate count. |
| 2071 | `error` / `setError` | Global/search error banner text. |
| 2071 | `searchNotice` / `setSearchNotice` | `query_notice` warning from `/search`. |
| 2072 | `activeVideo` / `setActiveVideo` | Video open in the player. |
| 2072 | `startMs` / `setStartMs` | Resume position passed to `PlayerPage`. |
| 2072 | `previousPage` / `setPreviousPage` | Page to return to from the player. |
| 2073 | `uploadOpen` / `setUploadOpen` | `UploadDialog` visibility. |
| 2073 | `editVideo` / `setEditVideo` | `MetadataDialog` target. |
| 2073 | `masked` / `setMasked` | Cover masking (mirrors `preferences.mask_covers`). |
| 2073 | `appearanceOpen` / `setAppearanceOpen` | Appearance/privacy popover. |
| 2073 | `resolvedDark` / `setResolvedDark` | Effective dark mode for the popover label. |
| 2073 | `notificationsOpen` / `setNotificationsOpen` | Activity popover. |
| 2073 | `accountOpen` / `setAccountOpen` | Account popover. |
| 2073 | `mobileMore` / `setMobileMore` | Mobile "更多" sheet open intent. |
| 2073 | `mobileMoreMounted` / `setMobileMoreMounted` | Sheet stays mounted for the 220 ms closing animation. |
| 2073 | `mobileMoreClosing` / `setMobileMoreClosing` | Adds `.closing`. |
| 2074 | `searchFilters` / `setSearchFilters` | `{source_ids,recognition_types,min_width?,has_people?,min_duration_ms?,tag_ids,sort}`. |
| 2075 | `pullDistance` / `setPullDistance` | Pull-to-refresh distance px (drives CSS vars). |
| 2075 | `pullPhase` / `setPullPhase` | `PullRefreshPhase`. |

### 2.2 `useRef`

| Line | Ref | Holds |
|---:|---|---|
| 2075 | `pullGesture` | `{active,x,y}` touch start for pull-to-refresh. |
| 2075 | `pullDistanceRef` | Numeric distance without re-render (used by `endPull`). |
| 2075 | `pullSettleTimer` | Timeout id for the settle phase. |
| 2076 | `imageInput` | Hidden `<input type=file>` for image search (topbar + search page share it). |
| 2077 | `searchRequest` | Last `/search` request body (for cursor paging). |
| 2078 | `moreSheet` | Mobile "更多" sheet element (focus trap). |
| 2078 | `appearancePanel` | Appearance popover wrapper (outside-click detection). |
| 2078 | `touchStart` | Touch Y at sheet swipe start (drag-down-to-close). |
| 2078 | `mobileMoreNavigating` | Suppresses scroll restore when navigating out of the sheet. |
| 2079 | `pendingCollection` | One-shot target for the next `series` navigation (set by `setCollectionTarget`). |
| 2080 | `pageRef` | Latest `page` for use inside stable handlers/history code. |
| 2080 | `videosRef` | Latest `videos` (popstate deep-link resolution). |
| 2080 | `uploadPageNumber` | Current uploads page (survives quiet reloads). |
| 2080 | `uploadRequestSequence` | Monotonic token to drop out-of-order `/uploads` responses. |
| 2080 | `pendingScroll` | Scroll Y to restore after the next page commit (used by layout effect 2186). |
| 2115 | `uploadFiltersRef` | Current `UploadFilters` for `loadUploads` without re-creating the callback. |

### 2.3 Custom hook

| Line | Call | Notes |
|---:|---|---|
| 2082 | `const jobCounts = useJobFailureCounts(authenticated)` | Declared **before** any early return (comment at 2081 explicitly requires that). Fetches `/jobs?page=1&page_size=1&lanes=ai,scan&status=failed` and `…lanes=transfer,download&status=failed` (inside the hook, lines 352-353). |

### 2.4 Effects (`useEffect` / `useLayoutEffect`)

| Line | Deps | What it does | Endpoints touched |
|---:|---|---|---|
| 2083 | `[]` | Unmount cleanup of `pullSettleTimer`. | — |
| 2084 | `[page,pullPhase]` | Resets pull state when leaving `home`. | — |
| 2137 (1st) | `[check]` | `check()` on mount: reads status + auth, sets CSRF/gateway tokens. | `/status`, `/auth/me`, `POST /auth/gateway/media-token`, `POST /auth/gateway`, `/auth/me` |
| 2137 (2nd) | `[authenticated,reloadAll]` | `reloadAll()` once authenticated (all resources). | `/home?item_limit=10&tag_limit=3`, `/sources`, `/videos?limit=200`, `/uploads?…`, `/downloads`, `/people`, `/actors`, `/tag-groups`, `/preferences`, `/activity?limit=40`, `/profile`, `/collections` |
| 2138-2145 | `[authenticated,loadActivity,loadDownloads,loadUploads]` | Opens `EventSource(appUrl("/api/v1/events"))`, sets `liveEvents`; on `topic==="jobs"` debounces 350 ms then refreshes uploads+downloads+activity. | `GET /api/v1/events` (SSE), then `/uploads?…`, `/downloads`, `/activity?limit=40` |
| 2146-2150 | `[preferences.theme]` | Applies theme; subscribes to `prefers-color-scheme` when `theme==="system"`. | — |
| 2151-2157 | `[appearanceOpen]` | Outside-pointer / Escape close for the appearance popover. | — |
| 2158-2162 | `[accessMode]` | Writes `documentElement.dataset.imagefindAccess` and `body.access-gateway-body`. | — |
| 2164 | `[authenticated,hasActiveTransfers,liveEvents,loadUploads,loadDownloads]` | Polling refresh of uploads+downloads; interval 1500 ms when transfers active, else 7000 ms (30000 ms when `liveEvents`); also on focus/visibilitychange. | `/uploads?…`, `/downloads` |
| 2165 | `[authenticated,liveEvents,loadActivity]` | Polling of activity: 15000 ms (60000 ms when `liveEvents`). | `/activity?limit=40` |
| 2166 | `[authenticated,page,…loaders]` | Page-triggered refresh: actors→people+actors, tags→groups, series→collections, profile→profile+preferences. | `/people`, `/actors`, `/tag-groups`, `/collections`, `/profile`, `/preferences` |
| 2167 | `[page]` / `[videos]` | Keeps `pageRef` / `videosRef` in sync. | — |
| 2168-2185 | `[]` | History bootstrap + `popstate` restore (scrollRestoration=manual, seeds initial state, `window.addEventListener("popstate",restore)`). See §6. | — |
| 2186-2193 | `[page]` | `useLayoutEffect`: applies `pendingScroll` before paint (comment 2189-2191 explains why not rAF). | — |
| 2194-2199 | `[activeVideo,page,videos]` | Re-resolves the player's video from `history.state` when `page==="player"` and `activeVideo` is empty (deep link / reload). | — |
| 2200-2205 | `[mobileMore,mobileMoreMounted]` | Mount/unmount the mobile sheet with a 220 ms closing phase. | — |
| 2206-2214 | `[mobileMoreMounted]` | `useLayoutEffect`: focus trap + Tab cycling + Escape→`history.back()` + `body.sheet-open`/`.content.sheet-locked` + scroll restore. | — |
| 2238 | `[search]` | Listens for the window `"imagefind-search"` CustomEvent (dispatched by `PlayerPage` at line 695) and runs a text search. | `POST /search` (via `search`) |
| 2246 | `[homeBrowseKey,homeBrowseSection]` | Seeds/clears `homeBrowseItems`/`homeBrowseDone` when the expanded rail changes. | — |

### 2.5 `useCallback`

| Line | Name | Role |
|---:|---|---|
| 2086 | `check` | Status/auth bootstrap: `/status` → `/auth/me` → gateway media token or `POST /auth/gateway`; sets csrf/gateway session/media tokens; sets `gatewayError`. |
| 2107 | `runResource` | Generic loader wrapper: sets `loadStatus[key]`, applies the value, returns it; never throws. |
| 2112 | `loadSources` | `GET /sources` → `setSources`. |
| 2113 | `loadHome` | `GET /home?item_limit=10&tag_limit=3` → `setHomeFeed`. |
| 2114 | `loadVideos` | `GET /videos?limit=200` → `setVideos`. |
| 2116 | `loadUploads` | Builds `URLSearchParams{page,page_size:10,status[,source_id][,query]}` → `GET /uploads?…`; normalizes to `UploadPage`, guards with `uploadRequestSequence`. |
| 2127 | `loadDownloads` | `GET /downloads` → `setDownloads`. |
| 2128 | `loadPeople` | `GET /people`. |
| 2129 | `loadActors` | `GET /actors`. |
| 2130 | `loadGroups` | `GET /tag-groups`. |
| 2131 | `loadPreferences` | `GET /preferences` → also `setMasked(value.mask_covers)`. |
| 2132 | `loadActivity` | `GET /activity?limit=40` → `{items,unread}`. |
| 2133 | `loadProfile` | `GET /profile`. |
| 2134 | `loadCollections` | `GET /collections`. |
| 2135 | `loadSecondary` | `Promise.all` of people/actors/groups/preferences/activity/profile/collections. |
| 2136 | `reloadAll` | `Promise.all` of home/sources/videos/uploads/downloads + `loadSecondary()`. |
| 2216 | `commitPage` | **The navigation primitive** (see §6). |
| 2228 | `navigate` | `commitPage(target)` with no options. |
| 2229 | `openCollectionRoute` | `commitPage("series",{collection:next,replace})` — collection sub-route. |
| 2236 | `search` | `POST /search` (text and/or image); uploads the image first via `uploadImage`; navigates to `search`. |
| 2237 | `loadMoreSearch` | `POST /search` with `cursor`; de-dupes by `frame_id`. |
| 2240 | `updateVideoState` | Patches `videos` + `activeVideo` with partial state (used by the player). |
| 2241 | `updatePreferences` | `PATCH /preferences` then applies (and mirrors `mask_covers` into `masked`). |

### 2.6 `useMemo`

| Line | Name | Value |
|---:|---|---|
| 2239 | `videoById` | `Map<id, Video>` from `videos`. |
| 2244 | `homeVideoSections` | `[recent, ...categories, unorganized?]` rail list. |
| 2245 | `homeBrowseSection` | The expanded rail (by `homeBrowseKey`). |

### 2.7 Plain functions and derived consts inside `App`

| Line | Name | Role |
|---:|---|---|
| 2230 | `setCollectionTarget(id)` | Sets `pendingCollection` for the next series navigation. |
| 2231 | `logout` | `POST /auth/logout`, clears csrf/session/media tokens, `setAuthenticated(false)`. |
| 2232 | `openMobileMore` | Saves scroll into the current entry, pushes `{kind:"more"}` history entry, opens the sheet. |
| 2233 | `closeMobileMore` | `history.back()` if the current entry is `kind:"more"`, else closes directly. |
| 2234 | `navigateFromMobileMore(target)` | Marks navigation, closes the sheet, `commitPage(target,{replace:true})`. |
| 2235 | `play(video,position)` | Sets previous page, `activeVideo`, `startMs`, then `commitPage("player",{video,position})`. |
| 2242 | `applySearchFilter(value)` | Merges filters and re-runs the search when there is a query. |
| 2243 | `toggleRecognition(value)` | Toggles one recognition channel. |
| 2247 | `openHomeSection(section)` | Pushes a `kind:"page"` `home` entry carrying `homeSection`, then expands the rail. |
| 2253 | `loadMoreHomeSection()` | `GET /videos?...` (limit 24, offset, sort/tag filters per rail) and appends. |
| 2257 | `settlePull()` | Ends pull-to-refresh with a 220 ms settle phase. |
| 2258 | `beginPull(event)` | Starts pull-to-refresh **only when `matchMedia("(max-width: 720px)")` matches** and page is `home`. |
| 2259 | `movePull(event)` | Vertical drag → distance (max 112 px, 0.48 factor), `ready` at 72 px. |
| 2260 | `endPull()` | Below 72 px → settle; else refresh home/videos/collections/profile/uploads and toast. |
| 2262 | early return | `configured===null` → `.splash` screen. |
| 2263 | early return | gateway mode without config/with error → `<GatewayAccessScreen/>`. |
| 2264 | early return | not configured/authenticated → `<AuthScreen/>`. |
| 2267 | `navGroups` | `[["发现",[home,search]],["媒体",[library,series]],["管理",[uploads,tasks,tags,actors,settings]]]`. |
| 2272 | `nav` | `Array<[Page,label,icon]>` — the 9 nav items (see §8). |
| 2273 | `mobileMorePages` | `["library","series","uploads","tasks","tags","actors","settings"]`. |
| 2274 | `mobileSecondaryPages` | `[...mobileMorePages,"player"]`. |
| 2275 | `mobileHeaderlessPages` | `[...mobileSecondaryPages,"profile","search"]`. |
| 2276 | `transfersLoading` | `loadStatus.uploads.phase!=="ready" \|\| loadStatus.downloads.phase!=="ready"`. |
| 2277 | `profileLoading` | `loadStatus.profile.phase!=="ready"`. |
| 2278 | `recognitionOptions` | `[["visual","画面语义"],["ocr","OCR 文字"],["person","人物识别"],["subtitle","字幕"],["metadata","影片资料"]]`. |

---

## 3. API endpoint inventory (all of App.tsx)

All paths are first arguments to `api()` / `api<T>()` and are therefore relative to **`/api/v1`**
(prefix added in `api.ts:93`). `appUrl()` paths are already absolute and are listed separately.
Owner = the declaration whose line range contains the call (ranges from §1).

### 3.1 Owned by `App` (2060-2327)

| Line | Method | Path |
|---:|---|---|
| 2088 | GET | `/status` |
| 2092 | GET | `/auth/me` |
| 2094 | POST | `/auth/gateway/media-token` |
| 2102 | POST | `/auth/gateway` |
| 2102 | GET | `/auth/me` |
| 2112 | GET | `/sources` |
| 2113 | GET | `/home?item_limit=10&tag_limit=3` |
| 2114 | GET | `/videos?limit=200` |
| 2122 | GET | `/uploads?page=&page_size=10&status=[&source_id][&query]` |
| 2127 | GET | `/downloads` |
| 2128 | GET | `/people` |
| 2129 | GET | `/actors` |
| 2130 | GET | `/tag-groups` |
| 2131 | GET | `/preferences` |
| 2132 | GET | `/activity?limit=40` |
| 2133 | GET | `/profile` |
| 2134 | GET | `/collections` |
| 2140 | SSE | `appUrl("/api/v1/events")` (EventSource) |
| 2231 | POST | `/auth/logout` |
| 2236 | POST | `/search` (text and/or image search) |
| 2237 | POST | `/search` (cursor page) |
| 2241 | PATCH | `/preferences` |
| 2255 | GET | `` `/videos?${params}` `` (home rail "load more") |
| 2295 | POST | `/activity/read` |
| 2320 | GET | `/profile` (player delete → refresh profile) |
| 2323 | GET | `/videos?limit=200` (metadata save → refresh open video) |

### 3.2 Owned by `useJobFailureCounts` (344-370)

| Line | Method | Path |
|---:|---|---|
| 352 | GET | `/jobs?page=1&page_size=1&lanes=ai,scan&status=failed` |
| 353 | GET | `/jobs?page=1&page_size=1&lanes=transfer,download&status=failed` |

### 3.3 Owned by `AuthScreen` (381-414)

| Line | Method | Path |
|---:|---|---|
| 392 | POST | `configured ? "/auth/login" : "/setup"` |

### 3.4 Owned by `PlayerPage` (477-706)

| Line | Method | Path |
|---:|---|---|
| 516 | POST | `` `/videos/${video.id}/preview` `` (HLS fallback playlist) |
| 544 | GET | `` `/videos/${video.id}/markers` `` |
| 545 | GET | `` `/collections/${video.collection_id}` `` |
| 602 | PATCH | `` `/videos/${video.id}/state` `` (progress) |
| 605 | POST | `` `/videos/${video.id}/markers` `` |
| 606 | PATCH | `` `/videos/${video.id}/markers/${marker.id}` `` |
| 607 | DELETE | `` `/videos/${video.id}/markers/${marker.id}` `` |
| 627 | DELETE | `` `/videos/${video.id}?delete_source=${withSource}` `` |
| 645 | PATCH | `` `/videos/${video.id}/state` `` (like/favorite/played) |

### 3.5 Owned by dialogs/pages (707-1510)

| Owner (line range) | Line | Method | Path |
|---|---:|---|---|
| `CollectionPickerDialog` (707-722) | 709 | GET | `` `/collections/${collectionId}` `` |
| | 712 | POST | `` `/collections/${collection.id}/videos` `` |
| | 715 | POST | `/collections` |
| | 718 | DELETE | `` `/collections/${video.collection_id}/videos/${video.id}` `` |
| `DirectoryPicker` (723-734) | 725 | GET | `` `/files?source_id=…&path=…` `` |
| | 728 | POST | `/files/directories` |
| `UploadDialog` (735-828) | 753 | GET | `` `/collections/${collectionId}` `` |
| | 755 | POST | `/collections` |
| | 786 | PATCH | `` `/uploads/${prior.id}` `` |
| | 787 | POST | `/uploads` |
| | 801 | PUT | `` `/uploads/${session.id}/chunks/${index}` `` |
| | 804 | POST | `` `/uploads/${session.id}/complete` `` |
| `MetadataDialog` (829-857) | 833 | GET | `` `/videos/${video.id}/tag-suggestions` `` |
| | 838 | PATCH | `` `/videos/${video.id}/metadata` `` |
| | 843 | POST | `/tag-suggestions/decide` |
| | 844 | POST | `/tag-suggestions/analyze` |
| `TagsPage` (858-878) | 860 | GET | `/tag-suggestions?status=pending&limit=200` |
| | 862 | POST | `/tag-groups` |
| | 863 | PATCH | `` `/tag-groups/${group.id}` `` |
| | 864 | PATCH | `` `/tag-groups/${group.id}` `` |
| | 865 | DELETE | `` `/tag-groups/${group.id}` `` |
| | 866 | DELETE | `` `/tags/${tag.id}` `` |
| | 867 | POST | `` `/tags/${target.id}/merge` `` |
| | 868 | POST | `/tag-suggestions/decide` |
| | 869 | POST | `/videos/tags/bulk` |
| | 870 | POST | `/tag-suggestions/analyze` |
| `TagEditor` (879-884) | 881 | POST/PATCH | `` value ? `/tags/${value.id}` : "/tags" `` |
| `TrashDialog` (885-932) | 897 | GET | `` `/trash${sourceId ? …}` `` |
| | 921 | POST | `` `/trash/${item.id}/restore` `` |
| | 927 | DELETE | `` `/trash/${item.id}` `` |
| `LibraryPage` (933-1023) | 947 | GET | `` `/files?source_id=…&path=…` `` |
| | 970 | POST | `/sources/local` |
| | 971 | POST | `/sources/webdav` |
| | 972 | POST | `/sources/alist/restore` |
| | 973 | POST | `/sources/alist` |
| | 978 | PATCH | `` `/sources/${source.id}/writable` `` |
| | 995 | POST | `` `/sources/${nativeSource.id}/openlist${action===…}` `` |
| | 1000 | POST | `/files/move` |
| | 1001 | POST | `/files/trash` |
| | 1002 | POST | `/files/directories` |
| | 1003 | POST | `/files/trash` |
| | 1006 | POST | `` `/sources/${source.id}/scan` `` |
| | 1008 | — | `appUrl(...)` for a source/file link |
| `UploadPurgeDialog` (1037-1097) | 1057 | POST | `/uploads/purge` (preview) |
| | 1071 | POST | `/uploads/purge` (execute) |
| `JobCleanupDialog` (1100-1151) | 1116 | POST | `/jobs/purge` (preview) |
| | 1130 | POST | `/jobs/purge` (execute) |
| `UploadsPage` (1152-1267) | 1157 | GET | `/downloads`, `/downloads/runtime` |
| | 1161 | POST | `/downloads` |
| | 1162 | POST | `/downloads/torrent` |
| | 1163 | POST | `` `/downloads/${task.id}/${name}` `` |
| | 1164 | DELETE | `` `/downloads/${task.id}` `` |
| | 1165 | GET | `` `/uploads?${params}` `` |
| | 1174 | POST/DELETE | `` action==="discard" ? `/uploads/${task.id}/recovery` : action==="retry" ? `/uploads/${task.id}/retry` : `/uploads/${task.id}` `` |
| | 1181 | POST | (row action; same as 1174 family) |
| `ActorEditor` (1276-1283) | 1278 | POST/PATCH | `` value ? `/actors/${value.id}` : "/actors" `` |
| | 1279 | POST | `` `/actors/${mergeTarget}/merge` `` |
| | 1280 | DELETE | `` `/actors/${value.id}` `` |
| `PersonEditor` (1284-1293) | 1287 | GET | `` `/people/${value.id}/faces` `` |
| | 1288 | PATCH | `` `/people/${value.id}` `` |
| | 1289 | POST | `` `/people/${mergeTarget}/merge` `` |
| | 1290 | POST | `` `/people/${value.id}/split` `` |
| `ProfilePage` (1294-1310) | 1298 | GET | `` `/videos${query}` `` (per tab) |
| | 1300 | PATCH | `/profile` |
| | 1301 | PATCH | `/profile/password` |
| | 1302 | PATCH | `/videos/state/bulk`, `/profile` |
| `CollectionsPage` (1323-1457) | 1336 | GET | `` `/collections/${id}` `` |
| | 1341 | GET | `` `/collections/${active}/tags` `` |
| | 1346 | POST | `/collections` |
| | 1351 | PATCH | `` `/collections/${detail.id}` `` |
| | 1356 | PATCH | `` `/collections/${detail.id}` `` |
| | 1361 | DELETE | `` `/collections/${detail.id}` `` |
| | 1366 | POST | `` `/collections/${detail.id}/videos` `` |
| | 1371 | DELETE | `` `/collections/${detail.id}/videos/${video.id}` `` |
| | 1376 | PATCH | `` `/collections/${detail.id}` `` |
| | 1380 | PUT | `` `/collections/${detail.id}/tags` `` |
| | 1383 | POST | `` `/collections/${detail.id}/groups` `` |
| | 1388 | PATCH | `` `/collections/${detail.id}/groups/${item.id}` `` |
| | 1393 | DELETE | `` `/collections/${detail.id}/groups/${item.id}` `` |
| | 1398 | PATCH | `` `/collections/${detail.id}/items/${item.id}/move` `` |
| `BackupPanel` (1458-1510) | 1464 | GET | `/backups/status` |
| | 1465 | GET | `/backups` |
| | 1476 | POST | `/backups` |

### 3.6 Owned by `SettingsPage` (1511-1715)

| Line | Method | Path |
|---:|---|---|
| 1532 | GET | `/tokens` |
| 1533 | GET | `` `/storage/usage${force?"?refresh=true":""}` `` |
| 1534 | GET | `` `/sources/${source.id}/capacity${force?"?refresh=true":""}` `` (one per source) |
| 1536 | PATCH | `` `/sources/${capacityEdit.sourceId}/capacity` `` |
| 1537 | PATCH | `` `/sources/${capacityEdit.sourceId}/capacity` `` |
| 1538 | GET | `/webdav/config` |
| 1552 | GET | `/system/resources` (3 s poll while section === playback) |
| 1556 | GET | `/jobs?page=1&page_size=50&lanes=ai,scan` |
| 1561 | POST | (model install trigger; same family as 1574) |
| 1568 | POST | `/models/upload` (raw body + `X-Model-Filename`) |
| 1571 | PATCH | `/models/config` |
| 1572 | PATCH | `/models/config` |
| 1573 | POST | `/models/proxy/test` |
| 1574 | DELETE | `` `/models/${component}` `` |
| 1575 | POST | `/models/visual/cleanup` |
| 1576 | POST | `/index/reconcile` |
| 1577 | PATCH | `/system/resources` |
| 1578 | PATCH | `/system/resources` |
| 1579 | PATCH | `/system/resources` |
| 1580 | POST | `/system/resources/cache/cleanup` + `/system/resources` |
| 1583 | POST | `/system/resources/rclone/reconcile` |
| 1589 | POST | `/uploads/purge` |
| 1600 | POST | `/uploads/purge` |
| 1616 | POST | `/system/resources/cache/cleanup` |
| 1626 | PATCH | `/webdav/config` |
| 1627 | POST | `/tokens` |
| 1665, 1666 | — | `appUrl("/api/v1/models/offline-helper")` (download links) |
| 1675 | POST/DELETE | `/tokens`, `` `/tokens/${token.id}` `` |

Note: `SettingsPage` also declares its own local `loadModels`/`loadTokens`/`loadStorage`/`loadWebdav`/`load`
(lines 1531-1539) — these names collide with `App`'s loaders only textually, they are separate scopes.

### 3.7 Owned by `TaskCentrePage` (1860-2057)

| Line | Method | Path |
|---:|---|---|
| 1889 | GET | `` `/jobs?${params}&${laneQuery}&${statusQuery}` `` |
| 1896 | GET | `` `/jobs?page=1&page_size=1&${laneQuery}&${segment.query}` `` (counts) |
| 1903 | GET | `/jobs?page=1&page_size=1&lanes=transfer,download&status=failed` |
| 1915 | GET | `/system/resources` |
| 1919 | POST | `` `/jobs/${job.id}/retry` `` |
| 1927 | POST | `` `/jobs/retry-failed?${laneQuery}` `` |
| 1932 | POST | `` `/jobs/${job.id}/cancel` `` |
| 1940 | POST | (bulk action) |
| 1951 | POST | `` `/jobs/${id}/retry` `` |
| 1961 | DELETE | `` `/jobs/${id}` `` |
| 1990 | POST | `/system/resources/resume` |

### 3.8 Distinct path templates (quick index)

`/status`, `/auth/me`, `/auth/login`, `/setup`, `/auth/gateway`, `/auth/gateway/media-token`,
`/auth/logout`, `/home`, `/videos`, `/videos/{id}`, `/videos/{id}/state`, `/videos/{id}/markers`,
`/videos/{id}/markers/{markerId}`, `/videos/{id}/metadata`, `/videos/{id}/preview`,
`/videos/{id}/tag-suggestions`, `/videos/tags/bulk`, `/videos/state/bulk`, `/search`,
`/collections`, `/collections/{id}`, `/collections/{id}/videos`,
`/collections/{id}/videos/{videoId}`, `/collections/{id}/tags`, `/collections/{id}/groups`,
`/collections/{id}/groups/{groupId}`, `/collections/{id}/items/{itemId}/move`,
`/sources`, `/sources/local`, `/sources/webdav`, `/sources/alist`, `/sources/alist/restore`,
`/sources/{id}/writable`, `/sources/{id}/scan`, `/sources/{id}/capacity`,
`/sources/{id}/openlist{action}`, `/files`, `/files/move`, `/files/trash`, `/files/directories`,
`/uploads`, `/uploads/{id}`, `/uploads/{id}/chunks/{index}`, `/uploads/{id}/complete`,
`/uploads/{id}/retry`, `/uploads/{id}/recovery`, `/uploads/purge`, `/downloads`,
`/downloads/runtime`, `/downloads/torrent`, `/downloads/{id}`, `/downloads/{id}/{name}`,
`/people`, `/people/{id}`, `/people/{id}/faces`, `/people/{id}/split`, `/people/{id}/merge`,
`/actors`, `/actors/{id}`, `/actors/{id}/merge`, `/tag-groups`, `/tag-groups/{id}`, `/tags`,
`/tags/{id}`, `/tags/{id}/merge`, `/tag-suggestions`, `/tag-suggestions/decide`,
`/tag-suggestions/analyze`, `/jobs`, `/jobs/{id}`, `/jobs/{id}/retry`, `/jobs/{id}/cancel`,
`/jobs/retry-failed`, `/jobs/purge`, `/trash`, `/trash/{id}`, `/trash/{id}/restore`,
`/models`, `/models/upload`, `/models/config`, `/models/proxy/test`, `/models/{component}`,
`/models/visual/cleanup`, `/index/reconcile`, `/tokens`, `/tokens/{id}`, `/storage/usage`,
`/system/resources`, `/system/resources/resume`, `/system/resources/cache/cleanup`,
`/system/resources/rclone/reconcile`, `/webdav/config`, `/backups`, `/backups/status`,
`/backups/{id}/download` (inside api.ts), `/activity`, `/activity/read`, `/preferences`,
`/profile`, `/profile/password`, plus absolute `appUrl("/api/v1/events")`,
`appUrl("/api/v1/models/offline-helper")`.

---

## 4. Symbols imported from `./api` and where they are used

Import statement is **line 15**; 10 symbols are imported (TypeScript: same file also imports from
`react`, `react-dom`, `lucide-react`, `hls.js` type-only).

| Symbol (from `api.ts`) | Used at (App.tsx lines) | What for |
|---|---|---|
| `api` | 352, 353, 392, 516, 544, 545, 602, 605, 606, 607, 627, 645, 709, 712, 715, 718, 725, 728, 753, 755, 786, 787, 801, 804, 833, 838, 843, 844, 860, 862-870, 881, 897, 921, 927, 947, 970-973, 978, 995, 1000-1003, 1006, 1057, 1071, 1116, 1130, 1157, 1161-1165, 1174, 1278-1280, 1287-1290, 1298, 1300-1302, 1336, 1341, 1346, 1351, 1356, 1361, 1366, 1371, 1376, 1380, 1383, 1388, 1393, 1398, 1464, 1465, 1476, 1532-1538, 1552, 1556, 1568, 1571-1580, 1583, 1589, 1600, 1616, 1626, 1627, 1675, 1889, 1896, 1903, 1915, 1919, 1927, 1932, 1940, 1951, 1961, 1990, 2088, 2092, 2094, 2102, 2112-2114, 2122, 2127-2134, 2231, 2236, 2237, 2241, 2255, 2295, 2320, 2323 | Every HTTP call. |
| `appBase` | 2063 | Initial `accessMode` (`appBase==="/" ? "direct" : "gateway"`). |
| `appMediaUrl` | 425 (`Thumb`), 522, 529, 540 (`PlayerPage`), 599, 658, 669, 682 (`PlayerPage`), 851 (`MetadataDialog`), 874 (`TagsPage`), 1025 (`UploadThumb`), 1271 (`ActorsPage`), 1291 (`PersonEditor`) | Adds the gateway `media_token` to thumbnails/streams/playlists; also resolves relative URLs. |
| `appUrl` | 1008 (`LibraryPage`), 1665, 1666 (`SettingsPage`), 2140 (`App` SSE), 2313 (`App` home page inline JSX) | Absolute app-relative URL (also the only prefix source for `/api/v1/events`). |
| `downloadGeneratedBackup` | 1482 (`BackupPanel`) | Triggers the browser download of a generated export. |
| `restoreBackup` | 1490 (`BackupPanel`) | `POST /backups/restore` multipart restore. |
| `setCsrf` | 395 (`AuthScreen`), 1301 (`ProfilePage`), 2092, 2099, 2102, 2103 (`App.check`), 2231 (`App.logout`) | Persist/clear the CSRF token. |
| `setGatewayMediaToken` | 2095, 2096, 2099, 2102, 2103 (`App.check`), 2231 (`App.logout`) | Persist/clear the gateway media token. |
| `setGatewaySession` | 2101, 2102, 2103 (`App.check`), 2231 (`App.logout`) | Persist/clear the gateway session token. |
| `uploadImage` | 2236 (`App.search`) | Upload a query image → `{id}` used as `image_id` in `POST /search`. |

Not imported: `downloadBackup` (exported by `api.ts:127`, unused by App.tsx — dead export as far as this
file is concerned).

---

## 5. localStorage / sessionStorage keys

| Key | Storage | Defined / written | Read | Purpose |
|---|---|---|---|---|
| `imagefind:theme` | localStorage | `App.tsx:176` (`THEME_STORAGE_KEY`), written in `applyTheme` at 187 | `App.tsx:178` in `storedTheme()`; also read by an inline script in `frontend/index.html:10` before paint to avoid a theme flash | Persist `system\|light\|dark`. |
| `imagefind:csrf` | sessionStorage | `api.ts:43-47` (`setCsrf`), called from `App.tsx` 395/1301/2092/2099/2102/2103/2231 | `api.ts:24` on module load; sent as `X-CSRF-Token` (`api.ts:89-91`) | CSRF token for mutating requests. |
| `imagefind:gateway-session` | sessionStorage | `api.ts:49-53` (`setGatewaySession`), called from `App.tsx` 2101-2103/2231 | `api.ts:25`; sent as `X-ImageFind-Gateway-Session` (`api.ts:92`) | 飞牛 gateway session header. |
| `imagefind:gateway-media-token` | sessionStorage | `api.ts:55-59` (`setGatewayMediaToken`), called from `App.tsx` 2095/2096/2099/2102/2103/2231 | `api.ts:26`; appended as `media_token` query param by `appUrl`/`appMediaUrl` (`api.ts:19-21,30-41`) | Token that lets `<img>`/`<video>` URLs load media behind the gateway. |

Related non-storage persistence: `window.history.state.imagefindNavigation` (see §6) and
`document.documentElement.dataset.themePreference` / `dataset.theme` (written by `applyTheme`, 181-188).

---

## 6. Routing mechanism (no router library, no hash)

**Storage:** the current page is a React state var `page` (`useState<Page>("home")`, line **2064**),
persisted into `window.history.state.imagefindNavigation`. There is **no hash routing and no
`hashchange` listener**; `point`/URL paths never change.

**State shape** (`AppHistoryState`, lines 118-120):

```ts
type AppHistoryState =
  | {kind:"page"; page:Page; scrollY:number; videoId?:string; position?:number;
     homeSection?:string; collectionId?:string; collectionMode?:CollectionViewMode}
  | {kind:"more"; page:Page; scrollY:number};
```

**Bootstrap & popstate** — effect at **2168-2185**:
- 2169: `window.history.scrollRestoration = "manual"` (restored on unmount).
- 2170-2171: if `history.state.imagefindNavigation` is missing (first load), `replaceState` seeds
  `{kind:"page",page:"home",scrollY:scrollPosition()}`.
- 2172-2183: `restore(event)` on `popstate`:
  - no state → `setMobileMore(false)`, `setHomeBrowseKey(null)`, `setCollectionRoute({mode:"index"})`, `setPage("home")`, `scrollInstant()` (2174);
  - `kind==="more"` → `setPage(state.page)` + reopen the mobile sheet (2175-2177);
  - otherwise → `setMobileMore(false)`, `setPage`, `setPreviousPage(state.page==="player"?"home":pageRef.current)`,
    `setHomeBrowseKey(state.page==="home"? state.homeSection ?? null : null)`,
    `setCollectionRoute(state.page==="series" ? {mode: state.collectionMode ?? (state.collectionId?"detail":"index"), id: state.collectionId} : {mode:"index"})`,
    and for `player` resolves `videoId` against `videosRef` to set `activeVideo`/`startMs` (2178-2181);
  - `pendingScroll.current = state.scrollY` (2182).
- 2186-2193: `useLayoutEffect` applies `pendingScroll` **before paint** (`scrollInstant`), then clears it.

**Navigation primitive:** `commitPage(target, options)` at **2216-2227**:
1. 2217-2218 — write the *current* `scrollPosition()` into the current entry (`replaceState`), so going back restores it.
2. 2219 — same-page shortcut: if `target===pageRef.current` and no `video`/`replace`/`collection`,
   collapse an expanded home rail (push a clean `home` entry) and `scrollToPosition(0,"smooth")`, then return.
3. 2220-2221 — resolve `nextCollection` for `series` (explicit option → `pendingCollection.current` → `{mode:"index"}`).
4. 2222 — build the new `AppHistoryState` (adds `videoId`/`position` for the player, `collectionMode`/`collectionId` for series).
5. 2223 — `history[replace ? "replaceState" : "pushState"]({...history.state, imagefindNavigation: state},"")`.
6. 2224-2226 — reset home browse, `setCollectionRoute`, `setPreviousPage` (when not already on the player), close notifications/account popovers, `setPage(target)`, `scrollInstant()`.

**Wrappers / navigation entry points:**

| Line | Function | Behaviour |
|---:|---|---|
| 2228 | `navigate(target)` | `commitPage(target)` (push). |
| 2229 | `openCollectionRoute(next,replace=false)` | `commitPage("series",{collection:next,replace})`. |
| 2230 | `setCollectionTarget(id)` | Arms `pendingCollection` for the next series navigation. |
| 2232 | `openMobileMore()` | Pushes a `{kind:"more"}` entry (after saving scroll) and opens the sheet. |
| 2233 | `closeMobileMore()` | `history.back()` when the current entry is `kind:"more"`, else just closes. |
| 2234 | `navigateFromMobileMore(target)` | `commitPage(target,{replace:true})` — replaces the "more" entry. |
| 2235 | `play(video,position)` | `commitPage("player",{video,position})` + sets `previousPage`/`activeVideo`/`startMs`. |
| 2247-2252 | `openHomeSection(section)` | Pushes a `home` entry with `homeSection` and expands that rail. |
| 2238 | window `imagefind-search` listener | Uses `navigate("search")` inside `search()` (2236). |
| 2210 | Escape key in the sheet | `history.back()` when the entry is `kind:"more"`. |

**Back buttons** use `window.history.back()` directly: player (line 2320 `onBack`), task centre
(2319 `onBack`), home browse back (2313), trash? (no — trash is an overlay).

**Second-level / deep routes:**

- **Player** — a `page` (`"player"`) whose state carries `videoId` + `position`. It is a real history
  entry, so back/forward works; `useEffect` 2194-2199 re-resolves the video from history after a
  reload, and `popstate` resolves it inline (2181). `startMs`/`activeVideo` are *not* in history.
- **Collection detail/manage** — encoded as `collectionMode` + `collectionId` on the `series` page
  entry (2220-2222), surfaced to `CollectionsPage` as the `route:CollectionRoute` prop (2316) and
  changed through `onRoute={openCollectionRoute}`. `CollectionsPage` also self-heals: 1340 redirects
  `detail`→`index` when the id disappears, 1342 redirects when the collection no longer exists.
- **Settings sections** — **not in history at all**: `SettingsPage` keeps `section` state
  (`"ai"|"storage"|"backup"|"account"|"playback"`, line 1512) and toggles `.settings-section.hidden`
  (e.g. 1675). So back always leaves settings.
- **Home "view all" rail** — encoded as `homeSection` on a `home` entry (2250) and read back into
  `homeBrowseKey` (2179). `openHomeSection` pushes; the in-page back button calls `history.back()`.
- **Mobile "更多" sheet** — its own `{kind:"more"}` entry (2232), so back closes the sheet.
- **Overlays that are *not* routed:** `UploadDialog` (`uploadOpen` 2073), `MetadataDialog`
  (`editVideo` 2073), appearance/notifications/account popovers (2073), `TrashDialog`,
  `UploadPurgeDialog`, `JobCleanupDialog`, `TagEditor`, `ActorEditor`, `PersonEditor`,
  `CollectionPickerDialog`, `DirectoryPicker` (all local state inside their owner).

---

## 7. Responsive mechanism

**JS breakpoint: one only — `(max-width: 720px)`, written as a string literal in three places.**
There is no breakpoint constant, no `window.innerWidth` check, and no `isMobile` variable.

| Line | Context | Branch |
|---:|---|---|
| 162 | `mobileScrollContainer()` | `if(!window.matchMedia("(max-width: 720px)").matches) return null;` → **scroll ownership** switches from `window` to the `.content` element (affects 165 `scrollPosition`, 166 `scrollToPosition`, 171 `scrollInstant`, used by `commitPage`/`popstate`/sheet). |
| 2258 | `beginPull()` | Pull-to-refresh only enabled when ≤720 px (and `page==="home"`, `pullPhase==="idle"`, `scrollTop<=1`). |
| 2300 | sidebar upload nav item | `onUpload={()=>window.matchMedia("(max-width: 720px)").matches ? setUploadOpen(true) : navigate("uploads")}` — mobile opens the upload dialog, desktop navigates. |

Other `matchMedia` uses are **not** layout branches: 182 and 2147 (`prefers-color-scheme: dark`),
456 and 1183 (`prefers-reduced-motion: reduce`).

**CSS-side (styles.css):** the literal `720px` appears in **51** places / **49** `@media(max-width:720px)`
rule blocks; other CSS-only breakpoints also exist (`1320, 1300, 1180, 1100, 1024, 1020, 900, 800, 430, 390, 360`).
So JS and CSS share the 720 px value by convention, not by a shared constant.

**Mobile-specific JS state / refs:** `mobileMore`, `mobileMoreMounted`, `mobileMoreClosing` (2073),
`moreSheet` (2078), `touchStart` (2078), `mobileMoreNavigating` (2078), effects 2200-2205 and
2206-2214 (focus trap, `body.sheet-open`, `.content.sheet-locked`, scroll restore).

**Mobile-specific CSS class names used in App.tsx JSX** (every occurrence of `mobile` in the file):

| Class name | Line(s) |
|---|---:|
| `mobile-page-${page}` (shell modifier, e.g. `.mobile-page-player`, `.mobile-page-uploads`, `.mobile-page-home`) | 2279 |
| `mobile-headerless`, `mobile-secondary`, `mobile-primary` (shell modifiers) | 2279 |
| `mobile-more-icon` (also used inside `UploadStatusButton`) | 331, 2304 |
| `mobile-more-button` (bottom-bar "更多" button) | 2303 |
| `mobile-more-backdrop`, `mobile-more-menu`, `mobile-more-list`, `mobile-more-grid`, `mobile-more-item`, `mobile-more-footer` | 2304 |
| `mobile-profile-button`, `mobile-profile-avatar` (bottom-bar "个人中心") | 2303 |
| `mobile-search-header`, `mobile-search-submit` (search page, inline JSX) | 2314 |

Helper/function names with "mobile": `mobileScrollContainer` (161), `openMobileMore` (2232),
`closeMobileMore` (2233), `navigateFromMobileMore` (2234), `mobileMorePages` (2273),
`mobileSecondaryPages` (2274), `mobileHeaderlessPages` (2275).

**Viewport height**: `main.tsx:9-16` writes `--imagefind-visual-height` and `--imagefind-sheet-height`
on resize; mobile sheets/dialogs in CSS consume them.

---

## 8. Navigation shell markup (exact JSX, with line numbers)

### 8.1 Nav data

- **Groups** — `navGroups`, lines **2267-2271**:
  `[["发现",["home","search"]],["媒体",["library","series"]],["管理",["uploads","tasks","tags","actors","settings"]]]`
- **Items** — `nav`, lines **2272** (order fixes `nav-item-N` = index+1):

| N | key | label | icon |
|---:|---|---|---|
| 1 | `home` | `首页` | `<Library/>` |
| 2 | `search` | `搜索` | `<Search/>` |
| 3 | `library` | `资料库` | `<Folder/>` |
| 4 | `series` | `合集` | `<Boxes/>` |
| 5 | `uploads` | `上传中心` | `<Upload/>` |
| 6 | `tasks` | `任务中心` | `<Activity/>` |
| 7 | `tags` | `分类与标签` | `<Tags/>` |
| 8 | `actors` | `演员与人物` | `<Users/>` |
| 9 | `settings` | `设置` | `<Settings/>` |

### 8.2 Shell root — line 2279

```jsx
<div className={`${sidebarMini?"app-shell mini":"app-shell"} mobile-page-${page}
  ${accessMode==="gateway"?"access-gateway":"access-direct"} ${masked?"covers-masked":""}
  ${mobileHeaderlessPages.includes(page)?"mobile-headerless":""}
  ${mobileSecondaryPages.includes(page)?"mobile-secondary":"mobile-primary"}`}>
```

### 8.3 Topbar — lines 2280-2298

- 2280 `<header className="topbar">` → `.top-brand` → `button.icon-button.desktop-sidebar-toggle` (`<Menu/>`, toggles `sidebarMini`, 2280) + `button.brand` (`<Film/>`, `.brand-symbol`, `LOCAL`, `navigate("home")`).
- 2281 `<form className="global-search">` — `<Search/>`, input bound to `query`, `<kbd>⌘ K</kbd>`, submit button, `button.image-search` → `imageInput.click()`, hidden `<input ref={imageInput} type="file" accept="image/*">` (image search).
- 2282-2297 `<div className="top-actions">`:
  - 2283 `<span className="top-upload">` → `<UploadStatusButton … label="上传"/>`.
  - 2284-2294 `<span className="top-menu-wrap appearance-toolbar" ref={appearancePanel}>` → `button.icon-button.appearance-trigger` (Moon/Sun + Eye/EyeOff) + `span.appearance-popover` (role=dialog) containing `<PreferenceSwitch …遮罩媒体封面/>` (2290), `<ThemeSelector/>` (2291), `footer > span.appearance-resolved`.
  - 2295 `<span className="top-menu-wrap">` → `button.icon-button.notification-button` (`<Bell/>`, `unread` badge, `POST /activity/read` on open) + `span.activity-popover` (header + activity articles or `AsyncNotice`/error + `button.wide.secondary` → `navigate("tasks")`).
  - 2296 `<span className="top-menu-wrap">` → `button.avatar` → `<AvatarMark/>` + `span.account-popover` with three buttons: 个人中心 (`navigate("profile")`), 设置 (`navigate("settings")`), 退出登录 (`logout`, direct mode only).

### 8.4 Desktop sidebar **and** mobile bottom bar — same DOM, lines 2299-2303

```jsx
<aside className="sidebar">
  <nav className="primary-nav">
    {navGroups.map(group => (
      <Fragment key={group.label}>
        <p className="nav-section-label">{group.label}</p>
        {group.pages.map(key => {
          const entry = nav.find(([pageKey]) => pageKey === key); if(!entry) return null;
          const [,label,icon] = entry;
          const order = nav.findIndex(([pageKey]) => pageKey === key) + 1;
          if (key === "uploads") return <UploadStatusButton … onUpload={()=>window.matchMedia("(max-width: 720px)").matches?setUploadOpen(true):navigate("uploads")} onCenter={()=>navigate("uploads")} label="上传中心"/>;
          if (key === "tasks")   return <button … className={`${page===key?"active":""} nav-item-${order} has-nav-count`}>{icon}<span>{label}</span><NavCountBadge count={jobCounts.owned} subject="后台任务失败"/></button>;
          return <button … className={`${page===key?"active":""} nav-item-${order}`}>{icon}<span>{label}</span></button>;
        })}
      </Fragment>
    ))}
    <button aria-label="个人中心" className={`mobile-profile-button ${page==="profile"?"active":""}`} onClick={()=>navigate("profile")}>
      <AvatarMark profile={profile} loading={profileLoading} className="mobile-profile-avatar"/><span>个人中心</span></button>
    <button aria-label="更多" aria-expanded={mobileMore} aria-haspopup="dialog" className={`mobile-more-button ${mobileMorePages.includes(page)?"active":""}`}
      onClick={()=>mobileMore?closeMobileMore():openMobileMore()}><MoreVertical/><span>更多</span></button>
  </nav>
  <div className="side-section"><p>媒体来源</p>{…sources.slice(0,4)…}</div>
  <div className="side-footer">
    <button className={`side-footer-settings ${page==="settings"?"active":""}`} onClick={()=>navigate("settings")}><Settings/><span>设置</span></button>
    <span><i/>本地 AI 正常</span>
    {accessMode==="direct" && <button onClick={logout}><LogOut/><span>退出</span></button>}
  </div>
</aside>
```

- Every `button` carries `aria-current={page===key?"page":undefined}` and `aria-label={label}` (2301-2302).
- `nav-item-N` classes (1-9) are the CSS hook the mobile bottom bar uses to hide items:
  `styles.css:33` hides `nav-item-5,6,7`; `styles.css:1032` hides `nav-item-3,4,6,7`;
  `styles.css:1474` hides `nav-item-9` and `.side-footer`/`.side-footer-settings`;
  `styles.css:1033` force-shows `nav-item-1, nav-item-2, .upload-status, .mobile-profile-button, .mobile-more-button`;
  `styles.css:240` sets `grid-template-columns:repeat(4,minmax(0,1fr))!important` on `.sidebar nav`;
  `styles.css:239` gives the bar `height:calc(62px + env(safe-area-inset-bottom))`;
  `styles.css:19` (base 720 px block) moves `.sidebar` to `bottom:0;width:100%`. Several 720 px blocks
  re-declare these, so **cascade order decides the final visible set** — verify visually when moving markup.
- `.mobile-more-menu` sizing/animation lives at `styles.css:33, 57-59, 118, 161, 178-179, 222, 225, 232, 246-250, 266, 469, 528-531, 847`.

### 8.5 Mobile "更多" sheet (portal) — line 2304

`{mobileMoreMounted && createPortal(<>…</>, document.body)}`, containing:
- `button.mobile-more-backdrop` (`.closing` while animating, `aria-label="关闭更多菜单"`, `onClick={closeMobileMore}`)
- `div.mobile-more-menu` (`ref={moreSheet}`, `role="dialog" aria-modal="true" aria-label="更多页面"`,
  `.closing`, `onTouchStart`/`onTouchEnd` swipe-down-to-close at 70 px)
  - `i.sheet-handle`
  - `header` → `<strong>更多</strong>` + `button.icon-button.sheet-close` (focused on open, line 2212)
  - `div.mobile-more-list` → `div.mobile-more-grid` → `nav.filter(([key])=>mobileMorePages.includes(key))`:
    `uploads` renders `<UploadStatusButton … alwaysCenter className={"mobile-more-item active"}/>`,
    every other page renders `button.mobile-more-item` with `span.mobile-more-icon` + label,
    `onClick={()=>navigateFromMobileMore(key)}`.
  - `accessMode==="direct" && footer.mobile-more-footer` → 退出登录 (`logout` + `closeMobileMore`).

### 8.6 Content column and page dispatch — lines 2305-2321

- 2305 `<main className={\`content pull-${pullPhase}\`} style={{"--pull-distance":…,"--pull-rotation":…}} onTouchStart={beginPull} onTouchMove={movePull} onTouchEnd={endPull} onTouchCancel={…}>`.
- 2308-2311 `.failure-summary` (upload failures → `navigate("uploads")`; job failures → `navigate("tasks")`).
- 2312 `.pull-refresh` (home only).
- 2313 **inline home page** (`<div className="page home-page">`): `.home-search` entry, `.home-focused-browser` (expanded rail with `home-layout-toggle`, `video-grid home-video-grid columns-N`, `home-browse-more`) or `.home-feed` (`HomeVideoRail`, `HomeCollectionRail`, `.home-content-rail.home-people-rail` + `.people-row`/`.home-person-card`, `empty home-empty`). Line 2313 is **3,729 chars on one line**.
- 2314 **inline search page** (`<div className="page search-page">`): `form.mobile-search-header` (+`button.mobile-search-submit`), `.search-heading`, `.warning-callout.search-notice`, `.recognition-filter`, `.filter-row`, `.error.banner`, `.loading`, `.result-list` → `article.search-result` (`.result-thumb`, `.duration`, `.match-card`, `.match-excerpt`), `.secondary.search-load-more`, `.empty`. Line 2314 is **4,801 chars on one line**.
- 2315-2320 page dispatch, each wrapped in `AsyncBoundary` (2320's player is not):
  2315 `library` → `LibraryPage`; 2316 `series` → `CollectionsPage`; 2317 `tags` → `TagsPage`;
  2318 `actors` → `ActorsPage`; 2319 `uploads` → `UploadsPage`, `profile` → `ProfilePage`,
  `tasks` → `TaskCentrePage onBack={()=>window.history.back()}` (all on line 2319), `settings` → `SettingsPage`;
  2320 `player` → `<PlayerPage key={activeVideo.id} …/>`.
- 2322 `<UploadDialog …/>`, 2323 conditional `<MetadataDialog …/>`, 2324 `<AppDialogHost/>`, 2325 `<ToastHost/>`.

---

## 9. Dialog / modal / toast mechanism

Two independent systems coexist.

### 9.1 Imperative dialog bus + toast bus (module singletons)

- `DialogRequest` type — **122-126** (`kind:"confirm"|"input"|"choice"`, `title`, `message?`,
  `defaultValue?`, `danger?`, `confirmLabel?`, `cancelLabel?`, `resolve:(boolean|string|null)=>void`).
- Module-scope slots: `showAppDialog` (**132**), `showToast` (**133**) — mutable `let`s assigned by the hosts.
- Public helpers: `appConfirm` (**134**, resolves `boolean`), `appPrompt` (**135**, resolves `string|null`),
  `appChoice` (**136**, resolves `boolean|null`), `toast(message,type="success")` (**137**).
- **Host: `AppDialogHost` (190-198)**, mounted once at **2324**.
  - 191 local `request` / `value` state + `input` ref.
  - 192 `close(result)` resolves then clears.
  - 193 registers `showAppDialog` in an effect and clears it on unmount.
  - 194 focuses the input and closes with `null` on Escape (only when `kind==="input"` does the input exist, but focus is attempted regardless).
  - 195-197 render `div.modal-backdrop.app-dialog-backdrop` → `form.dialog.app-dialog[role=alertdialog][aria-modal]`:
    header (`.eyebrow` + `<h2>{title}</h2>` + `.icon-button` close), optional `message`, optional labelled input,
    footer with `button.secondary` (cancel: `false` for `choice`, else `dismiss`) and
    `button.primary` / `button.primary.destructive` (confirm: `value` for input, else `true`).
    Clicking the backdrop resolves `dismiss` (**false** for `confirm`, **null** otherwise; 196).
- **Host: `ToastHost` (200-204)**, mounted once at **2325**. `items` state (201); the effect at 202
  registers `showToast`, pushing `{id,message,type}` and auto-removing after **2600 ms**;
  renders `div.toast-host[aria-live=polite]` with `div.success|error` + `<CheckCircle2/>|<AlertCircle/>`.

**Call sites** (all in-file): `appConfirm` 607, 618, 632, 843, 865, 866, 868, 925, 1001, 1003, 1068, 1127,
1164, 1171, 1172, 1179, 1180, 1280, 1302, 1360, 1392, 1574, 1575, 1580, 1597, 1924, 1937, 1958;
`appPrompt` 606, 728, 755, 862, 863, 867, 1000, 1002, 1345, 1350, 1355, 1382, 1387;
`appChoice` 610; `toast` 605, 637, 712, 715, 718, 812, 921, 927, 1181, 1246, 1300, 1302, 1346, 1351, 1356,
1361, 1366, 1371, 1376, 1380, 1383, 1388, 1393, 1476, 1536, 1537, 1578, 1579, 1580, 1583, 1626, 1627, 1685,
1929, 1943, 1953, 1963, 1973, 1974, 1992, 2017, 2255, 2260, 2290, 2291, 2313.
That is 78 call sites spread over the whole file — **this is the single biggest reason the file cannot
be split by naive copy-paste**: `appConfirm`/`toast` are free functions importable from anywhere, and
they reach the hosts only through the two module-level slots.

### 9.2 Declarative dialogs (component-local, NOT using the bus)

| Component | Line | Opened by | Rendered as |
|---|---:|---|---|
| `CollectionPickerDialog` | 707 | `PlayerPage` (`collectionOpen` 492) | `.collection-picker-*` overlay |
| `DirectoryPicker` | 723 | `PlayerPage` (`directoryOpen` 494) | inline panel (player directory drawer) |
| `UploadDialog` | 735 | `App` (`uploadOpen` 2073) | overlay rendered at App level (2322), `open` prop |
| `MetadataDialog` | 829 | `App` (`editVideo` 2073) | overlay at App level (2323) |
| `TagEditor` | 879 | `TagsPage` (`editing` 859) | modal |
| `TrashDialog` | 885 | `LibraryPage` (`showTrash` 939) | **`createPortal` at 930** |
| `UploadPurgeDialog` | 1037 | `UploadsPage` (`purgeOpen` 1155) | modal with preview |
| `JobCleanupDialog` | 1100 | `TaskCentrePage` (`cleanupOpen` 1878) | modal with preview |
| `ActorEditor` / `PersonEditor` | 1276 / 1284 | `ActorsPage` (1269) | modals |
| Mobile "更多" sheet | 2304 | `App` (`mobileMore`) | `createPortal(…, document.body)` + `role="dialog"` |
| Appearance popover | 2288 | `App` (`appearanceOpen`) | `role="dialog"` popover |
| Activity / account popovers | 2295 / 2296 | `App` | popovers |

`createPortal` (imported at **13**) is used only at **930** (`TrashDialog`) and **2304** (mobile sheet).

---

## 10. Suggested module split

Rule used: every declaration from §1 lands in **exactly one** new file. "Shared" marks files that
several modules import. Nothing below changes behaviour; only file boundaries and imports move.

### 10.1 Proposed files

| New file | Declarations (lines) |
|---|---|
| `src/types/models.ts` | All 57 type aliases from §1: `Page`(17) `Source`(18) `Video`(22) `Result`(34) `RecognitionType`(41) `UploadTask`(42) `UploadPurgeable`(57) `UploadPage`(58) `UploadFilters`(59) `DownloadTask`(65) `Person`(70) `Actor`(71) `JobLane`(72) `InferenceDiagnostics`(73) `Job`(74) `JobPage`(75) `PurgeResult`(77) `JobSort`(78) `FileItem`(80) `TrashItem`(81) `TagItem`(82) `Tag`(83) `TagGroup`(84) `Suggestion`(85) `ThemePreference`(86) `CollectionViewMode`(87) `CollectionRoute`(88) `Preferences`(89) `ActivityItem`(90) `BackupStatus`(91) `BackupResult`(92) `BackupExport`(93) `Profile`(94) `CollectionItem`(95) `HomeVideoSection`(96) `HomeFeed`(97) `CollectionTreeItem`(98) `CollectionDetail`(99) `VideoMarker`(100) `StorageEntry`(101) `StorageUsage`(102) `SourceCapacity`(103) `ResourceLaneStatus`(104) `DatabaseResourceStatus`(105) `ResourceProfile`(106) `ResourceIoStatus`(107) `AiGpuMode`(108) `ResourceStatus`(109) `WebDavServerConfig`(110) `PullRefreshPhase`(111) `PlayerPointerState`(112) `AccessMode`(113) `ModelComponent`(114) `ModelInstallation`(115) `LoadStatus`(116) `AppResource`(117) `AppHistoryState`(118). **Shared: imported by nearly everything.** |
| `src/types/dialog.ts` | `DialogRequest`(122). Shared by the dialog bus and `AppDialogHost`. |
| `src/lib/format.ts` | `formatTime`(206) `formatSize`(212) `cleanMediaTitle`(220) `mediaExtensionPattern`(219) `mediaTitle`(236) `relativeTime`(1733) `resourceIoSummary`(241). Shared. |
| `src/lib/load-status.ts` | `idleLoad`(139) `mergeLoadStatus`(140). Shared. |
| `src/lib/scroll.ts` | `mobileScrollContainer`(161) `scrollPosition`(165) `scrollToPosition`(166) `scrollInstant`(171). Shared by app shell + navigation hook. |
| `src/lib/theme.ts` | `THEME_STORAGE_KEY`(176) `storedTheme`(177) `applyTheme`(181). Shared by `App` + settings/appearance UI. |
| `src/lib/upload-meta.ts` | `UPLOAD_STATUS_TEXT`(62) `uploadStatusText`(63) `normalizeUploadPage`(304) `UploadPurgeScope`(1035) `UPLOAD_PURGE_SCOPES`(1036). |
| `src/lib/storage-meta.ts` | `storageLabels`(252) `storageLabel`(253) `storageEntryNote`(254) `storageCategorySum`(260). |
| `src/lib/jobs.ts` | `jobLabel`(282) `jobLaneLabels`(286) `jobLaneForKind`(287) `JOB_SORTS`(79) `OWNED_JOB_LANES`(1716) `EXTERNAL_JOB_LANES`(1717) `JOB_GROUP_PRIORITY`(1718) `JOB_STATUS_TEXT`(1719) `JOB_STATUS_SEGMENTS`(1720) `jobSegment`(1727) `jobGroupOf`(1729) `jobResourceWait`(1730) `jobStatusText`(1731) `jobChipTone`(1732) `jobTerminal`(1745) `jobLaneGlyph`(1746) `JOB_SHORT_ID_LENGTH`(1749) `jobShortId`(1752) `jobPrimary`(1759) `jobSecondary`(1760) `jobSummaryLine`(1765) `groupFailedJobs`(1770) `moveSegment`(1791). |
| `src/lib/sources.ts` | `sourceLabel`(294). |
| `src/lib/collections.ts` | `normalizeCollectionDetail`(127) `collectionGroups`(1311) `collectionItemById`(1316) `collectionSiblings`(1319). |
| `src/ui/dialog-bus.ts` | `showAppDialog`(132) `showToast`(133) `appConfirm`(134) `appPrompt`(135) `appChoice`(136) `toast`(137). **Shared: imported by ~30 modules.** Keep framework-free (no JSX) so it cannot create an import cycle with the hosts. |
| `src/hooks/useJobFailureCounts.ts` | `JOB_BADGE_INTERVAL_MS`(343) `useJobFailureCounts`(344). |
| `src/hooks/useRailState.ts` | `useRailState`(452). |
| `src/hooks/useAppResources.ts` | `runResource`(2107) + `loadSources`(2112) `loadHome`(2113) `loadVideos`(2114) `loadUploads`(2116) `loadDownloads`(2127) `loadPeople`(2128) `loadActors`(2129) `loadGroups`(2130) `loadPreferences`(2131) `loadActivity`(2132) `loadProfile`(2133) `loadCollections`(2134) `loadSecondary`(2135) `reloadAll`(2136) + the `loadStatus` state (2068) + `uploadFiltersRef`(2115) + `uploadPageNumber`(2080) + `uploadRequestSequence`(2080). Returns state + loaders; `App` keeps only composition. |
| `src/hooks/useAppNavigation.ts` | `page`(2064) `previousPage`(2072) `homeBrowseKey`(2069) `collectionRoute`(2069) `mobileMore`/`Mounted`/`Closing`(2073) + `pendingCollection`(2079) `pageRef`(2080) `pendingScroll`(2080) `moreSheet`(2078) `touchStart`(2078) `mobileMoreNavigating`(2078) + `commitPage`(2216) `navigate`(2228) `openCollectionRoute`(2229) `setCollectionTarget`(2230) `openMobileMore`(2232) `closeMobileMore`(2233) `navigateFromMobileMore`(2234) `openHomeSection`(2247) + effects 2168-2185, 2186-2193, 2194-2199, 2200-2205, 2206-2214. Hardest extraction — see §10.3. |
| `src/hooks/useAppSession.ts` | `configured`(2061) `authenticated`(2061) `liveEvents`(2062) `accessMode`/`gatewayError`(2063) + `check`(2086) `logout`(2231) + effect 2137(1st) + SSE effect 2138-2145. |
| `src/hooks/useAppPolling.ts` | `hasActiveTransfers`(2163) + effects 2164, 2165, 2166. |
| `src/components/ui/SkeletonRows.tsx` | `SkeletonRows`(148). |
| `src/components/ui/AsyncNotice.tsx` | `AsyncNotice`(152). |
| `src/components/ui/AsyncBoundary.tsx` | `AsyncBoundary`(156) (imports `AsyncNotice`). |
| `src/components/ui/Thumb.tsx` | `Thumb`(424). |
| `src/components/ui/AvatarMark.tsx` | `AvatarMark`(276). |
| `src/components/ui/PreferenceSwitch.tsx` | `PreferenceSwitch`(336). |
| `src/components/ui/ThemeSelector.tsx` | `ThemeSelector`(376). |
| `src/components/ui/NavCountBadge.tsx` | `NavCountBadge`(371). |
| `src/components/ui/StorageBreakdown.tsx` | `StorageBreakdown`(264). |
| `src/components/ui/UploadStatusButton.tsx` | `UploadStatusButton`(315). |
| `src/components/ui/VideoCard.tsx` | `VideoCard`(434). |
| `src/components/ui/ContinueCard.tsx` | `ContinueCard`(471). |
| `src/components/ui/HomeVideoRail.tsx` | `HomeVideoRail`(460) (uses `VideoCard`). |
| `src/components/ui/HomeCollectionRail.tsx` | `HomeCollectionRail`(466). |
| `src/components/ui/UploadThumb.tsx` | `UploadThumb`(1024). |
| `src/components/hosts/AppDialogHost.tsx` | `AppDialogHost`(190). Imports `DialogRequest` + `showAppDialog` slot. |
| `src/components/hosts/ToastHost.tsx` | `ToastHost`(200). Imports `showToast` slot. |
| `src/screens/AuthScreen.tsx` | `AuthScreen`(381). |
| `src/screens/GatewayAccessScreen.tsx` | `GatewayAccessScreen`(415). |
| `src/pages/PlayerPage.tsx` | `PlayerPage`(477) (owns the `hls.js` dynamic import at 525). |
| `src/pages/LibraryPage.tsx` | `LibraryPage`(933). |
| `src/pages/TagsPage.tsx` | `TagsPage`(858). |
| `src/pages/UploadsPage.tsx` | `UploadsPage`(1152). |
| `src/pages/ActorsPage.tsx` | `ActorsPage`(1268). |
| `src/pages/ProfilePage.tsx` | `ProfilePage`(1294). |
| `src/pages/CollectionsPage.tsx` | `CollectionsPage`(1323). |
| `src/pages/SettingsPage.tsx` | `SettingsPage`(1511) + `BackupPanel`(1458). |
| `src/pages/TaskCentrePage.tsx` | `TaskCentrePage`(1860) `TaskRow`(1802) `TaskGroupRow`(1836). |
| `src/pages/HomePage.tsx` | **extracted from the inline JSX at line 2313** + `homeFeed`(2069) `homeBrowseKey`(2069) `homeBrowseItems`(2069) `homeBrowseBusy`(2069) `homeBrowseDone`(2069) `homeBrowseSection`(2245) `homeVideoSections`(2244) `recognitionOptions`? no — that is search-only — `loadMoreHomeSection`(2253) `openHomeSection`(2247) `settlePull`(2257) `beginPull`(2258) `movePull`(2259) `endPull`(2260) `pullDistance`/`pullPhase`(2075) + refs 2075 + effects 2083, 2084, 2246. |
| `src/pages/SearchPage.tsx` | **extracted from the inline JSX at line 2314** + `query`(2071) `results`(2071) `searchBusy`/`searchMoreBusy`(2071) `searchCursor`/`searchTotal`(2071) `searchNotice`(2071) `error`(2071) `searchFilters`(2074) `searchRequest`(2077) `imageInput`(2076) + `search`(2236) `loadMoreSearch`(2237) `applySearchFilter`(2242) `toggleRecognition`(2243) + the `imagefind-search` listener (2238). |
| `src/dialogs/CollectionPickerDialog.tsx` | `CollectionPickerDialog`(707). |
| `src/dialogs/DirectoryPicker.tsx` | `DirectoryPicker`(723). |
| `src/dialogs/UploadDialog.tsx` | `UploadDialog`(735). |
| `src/dialogs/MetadataDialog.tsx` | `MetadataDialog`(829). |
| `src/dialogs/TagEditor.tsx` | `TagEditor`(879). |
| `src/dialogs/TrashDialog.tsx` | `TrashDialog`(885). |
| `src/dialogs/UploadPurgeDialog.tsx` | `UploadPurgeDialog`(1037). |
| `src/dialogs/JobCleanupDialog.tsx` | `JobCleanupDialog`(1100). |
| `src/dialogs/ActorEditor.tsx` | `ActorEditor`(1276). |
| `src/dialogs/PersonEditor.tsx` | `PersonEditor`(1284). |
| `src/App.tsx` (remains) | `App`(2060) shell only: `sidebarMini`(2064) `masked`(2073) `appearanceOpen`(2073) `resolvedDark`(2073) `notificationsOpen`(2073) `accountOpen`(2073) `uploadOpen`(2073) `editVideo`(2073) `activeVideo`/`startMs`(2072) `activity`/`unread`(2070) `profile`(2067) `collections`(2067) `groups`(2066) `actors`/`people`(2066) `sources`(2065) `videos`(2065) `uploads`/`uploadPage`(2065) `downloads`(2065) `preferences`(2070) `videoById`(2239) `updateVideoState`(2240) `updatePreferences`(2241) `play`(2235) `navGroups`(2267) `nav`(2272) `mobileMorePages`(2274) `mobileSecondaryPages`(2274) `mobileHeaderlessPages`(2275) `transfersLoading`(2276) `profileLoading`(2277) `recognitionOptions`(2278) + theme/access effects 2146-2150, 2158-2162 + early returns 2262-2264 + JSX 2279-2326. |

### 10.2 Shared-file summary (import graph the split must create)

`types/models.ts`, `types/dialog.ts`, `lib/format.ts`, `lib/load-status.ts`, `lib/scroll.ts`,
`lib/theme.ts`, `lib/jobs.ts`, `ui/dialog-bus.ts` are imported by many modules and must therefore stay
**leaf modules** (no imports from `pages/` or `components/`).
Everything else imports downward only: `App` → pages/hosts → dialogs → ui/lib.

### 10.3 Tight coupling / hazards to flag

1. **`showAppDialog` / `showToast` module singletons (132/133).** They are `let` bindings captured by
   `appConfirm`/`appPrompt`/`appChoice`/`toast`. Moving the helpers to `ui/dialog-bus.ts` is fine, but the
   *assignment* must stay in `AppDialogHost`/`ToastHost` (193 / 202) and those hosts must be mounted
   exactly once (2324/2325). A second mount silently steals the slot.
2. **The `imagefind-search` custom event** is the only channel from `PlayerPage` (dispatch at **695**) to
   `App` (listener at **2238**, calls `search()`). If both move, keep the literal string unchanged
   (also note `api.ts` dispatches `imagefind-gateway-renewed` at 79, which **nothing listens to** — dead
   channel).
3. **Navigation state is spread across three places**: the `page` state, `history.state.imagefindNavigation`
   and the auxiliary states `homeBrowseKey` / `collectionRoute` / `previousPage` / `mobileMore`.
   `commitPage`(2216), the popstate handler (2172-2183), `openHomeSection`(2247) and `openMobileMore`(2232)
   all write history directly; any extraction must keep them in one module or the invariant
   "history entry ⇔ page state" breaks. `pendingScroll`(2080) + layout effect 2186-2193 are the
   scroll-restore half of the same invariant.
4. **Scroll helpers depend on a DOM contract**: `mobileScrollContainer`(161) hard-codes
   `document.querySelector(".content")` and the 720 px media query. `.content` is the `<main>` at 2305.
   Renaming that class silently breaks scroll restore.
5. **`AsyncBoundary` + `mergeLoadStatus` + `loadStatus` are one system** (156, 140, 2068) — every page
   render at 2313-2319 passes `mergeLoadStatus(...)` of `App`'s `loadStatus` slice. `runResource` (2107)
   is the only writer. Split them together or not at all.
6. **Settings sections are not routed** (1512) while collection detail *is* (2220-2222) — a future router
   must not unify these two blindly.
7. **Lines 2313 and 2314 are single-line 3.7 KB / 4.8 KB JSX blobs** (home page and search page). Mechanical
   extraction requires re-formatting; diff-by-diff review is impossible until they are pretty-printed.
   Do this extraction first and verify with the Playwright suite (`frontend/tests/ui.spec.ts`,
   `fnos.spec.ts`) before touching anything else.
8. **Name collisions when splitting**: `loadStatus`/`setLoadStatus` exist in `App` (2068),
   `SettingsPage` (1522 `modelsLoad`/…, plus 1545/1553 local `loadStatus`-like states) and
   `TaskCentrePage` (1865); `loadModels`/`loadTokens`/`loadStorage` exist in `SettingsPage` (1531-1533);
   `load`/`loadStatus`/`loadExports` exist in `BackupPanel` (1464-1465, 1539). These are separate scopes
   today — keep them separate (rename on extraction only if it cannot change behaviour).
9. **`hls.js` is a dynamic import inside `PlayerPage`** (525) and the module-level `import type HlsInstance`
   (14) is type-only; keep the `await import("hls.js")` inside the extracted player so the bundle split
   does not change.
10. **`React.StrictMode` (main.tsx:19)** double-invokes effects in dev. `App`'s effects are all
    idempotent today; when moving 2137/2138/2164/2165/2168 into hooks, keep the abort/cancel guards
    (`cancelled`, `active`, `uploadRequestSequence`, `source.close()`), otherwise dev-only double
    fetches will appear and Playwright's network assertions may flake.
11. **`nav-item-N` coupling between JSX and CSS**: the classes are generated from the order of the `nav`
    array (2272) and are targeted by `styles.css:33/225/240/241/1032/1033/1471-1474`. Reordering `nav`
    silently changes which items the mobile bottom bar hides. Keep `nav` order frozen (or add a comment).
12. **`App` early returns (2262-2264)** sit *after* `useJobFailureCounts(2082)` and the hooks; the comment
    at 2081 documents that the hook must not move below them. Any hook extraction must preserve
    "all hooks before the first early return".
