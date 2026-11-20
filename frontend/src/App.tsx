import {ImageViewer} from "./components/ImageViewer";
import {isImageMedia,isSupportedMediaFile,MEDIA_UPLOAD_ACCEPT} from "./media";
import { playbackState, savePlayback } from "./playbackResume";
import {ServerUploadBatches} from './components/ServerUploadBatches';
import {ServerDirectoryUpload} from './components/ServerDirectoryUpload';
import {openDirect,type DirectSession} from './directMedia';
import {VideoDownload} from './components/VideoDownload';
import {MediaReadiness} from './components/MediaReadiness';
import {createCollection} from './organizeApi';
import {DownloadProxyFields,GlobalDownloadProxy,defaultDownloadProxy,type DownloadProxyValue} from './components/DownloadProxyEditor';
import {playbackBufferPercent} from './playbackBuffer';
import {CategoryMenu} from './components/CategoryMenu';
import {PagedIdentitySelect} from './components/PagedIdentitySelect';
import {useDirectoryPage} from './hooks/useDirectoryPage';
import {WindowedPeople} from './components/WindowedPeople';
import { PersonManagement } from './components/PersonManagement';
import { PlaybackInformation, bitrateLabel } from './components/PlaybackInformation';
import { TagExamplesEditor, type ReferenceFrame } from './components/TagExamplesEditor';
import {waitUntilPlayable,prepareQuality,preparePreview,releaseQualitySession,type PlaybackQuality,type QualityOption,type QualitySession} from './playbackQuality';
import {useLongPress} from './hooks/useLongPress';
import {VideoOrganizeDialog} from './components/ui/VideoOrganizeDialog';
import { usePollingLoader } from "./hooks/usePollingLoader";
import {AutoLoadMore} from './components/ui/AutoLoadMore';
import {AccountSettings} from "./components/AccountSettings";
import { transferBytes, transferSpeed, transferRemaining } from "./transferMetrics";
import { StorageLocationsPanel } from "./components/StorageLocationsPanel";
import {MediaCover as Thumb} from "./components/ui/MediaCover";
import {CoverDialog} from "./components/ui/CoverDialog";
import { ModalBackdrop } from "./components/ui/ModalBackdrop";
import {
  Activity, AlertCircle, ArrowDown, ArrowLeft, ArrowUp, Bell, Bookmark, Boxes, CalendarDays, CheckCircle2, ChevronLeft, ChevronRight,
  Clock3, Cloud, Copy, Download, ExternalLink, Eye, EyeOff, Film, Folder, FolderPlus, HardDrive, House, ListChecks, GalleryVerticalEnd,
  Grid2X2, GripVertical, Image as ImageIcon, KeyRound, Library, List, ListPlus, LockKeyhole, LogOut, MoreHorizontal, MoreVertical,
  Maximize, Moon, Pause, Pencil, PictureInPicture, Play, Plus, RefreshCw, Search,
  Settings, Share2, ShieldCheck,  SkipForward, SlidersHorizontal, Sparkles, Sun, Tags, ThumbsUp, Trash2,
  Upload, UserCircle2, Users, Volume2, VolumeX, Wifi, X
} from "./components/ui/Icons";

import {
  type CSSProperties, type DragEvent as ReactDragEvent, Fragment, FormEvent, type PointerEvent as ReactPointerEvent, type ReactNode, type TouchEvent as ReactTouchEvent, useCallback, useEffect, useId, useLayoutEffect,
  useMemo, useRef, useState
} from "react";
import { createPortal } from "react-dom";
import type HlsInstance from "hls.js";
import { api, appBase, appMediaUrl, appUrl, downloadGeneratedBackup, restoreBackup, setCsrf, setGatewayMediaToken, setGatewaySession, uploadImage } from "./api";
import { startUploadQueue, uploadQueue, LOCAL_QUEUE_STATUSES, type EnqueueOptions, type QueueEntry } from "./uploadQueue";
import { MobileShell, MOBILE_PANEL_EVENT, type MobileChannel } from "./components/MobileShell";
import { AsyncBoundary, AsyncNotice, NavCountBadge, PreferenceSwitch, SkeletonRows, ThemeSelector } from "./components/ui/primitives";
import { useMediaQuery, MOBILE_QUERY, useIsMobile } from "./hooks/useMediaQuery";
import { Select } from "./components/ui/Select";
import { MediaBrowser } from "./components/MediaBrowser";
import { Sheet } from "./components/ui/Sheet";
import { ImageSearchDialog } from "./components/ui/ImageSearchDialog";
import { BrandMark } from "./components/ui/BrandMark";
import { DialogAccessibility } from "./components/ui/DialogAccessibility";
import { useMobilePanel } from "./hooks/useMobilePanel";
import {
  AUTH, EMPTY, NAV_GROUPS, PAGE_ACTIONS, PAGE_HEAD, PEOPLE_NOTE,
  PROFILE_TABS, SECTIONS, SETTINGS_ROWS, SETTINGS_SECTIONS as SETTINGS_SECTION_COPY,
  SIDEBAR, TASK_TABLE, TOOLBAR, TOPBAR,
} from "./copy";

type Page = "home" | "search" | "library" | "series" | "tags" | "actors" | "uploads" | "tasks" | "profile" | "settings" | "player";
type Source = {
  id: string; kind: "local" | "webdav"; name: string; status: string; enabled: boolean;
  last_scan_at?: string; last_error?: string; has_password?:boolean; config: Record<string, string | boolean | number>;
};
type Video = {
 media_type?: "image"|"video"; mime_type?:string; image_format?:string; preview_url?:string;
  id: string; source_id: string; display_name: string; title: string; source_key: string;
  source_name: string; source_kind: string; source_driver: string; source_mode?: string;
  size_bytes: number; modified_at?: string; duration_ms?: number; width?: number; height?: number; codec?:string; video_bitrate_bps?:number; container_bitrate_bps?:number;
  status: string; available: boolean; error?: string; catalog_code?: string; studio?: string;
  series?: string; release_date?: string; description?: string;
  // 后端返回对象数组（带 id/name），不是字符串数组 —— 详见 types/models.ts 的说明。
  // 消费方一律走 actorNames() / videoTagNames() 归一化。
  actors: Array<string | { id: string; name: string }>;
  tags: Array<string | { id: string; name: string }>;
  collection_id?:string;collection_name?:string;collection_position?:number;
  collection_item_id?:string;collection_parent_id?:string|null;collection_path?:string[];
  tag_items: TagItem[]; liked: boolean; favorited: boolean; favorited_at?: string|null; progress_ms: number; completed: boolean;
  last_played_at?: string|null; created_at?: string; updated_at?: string;
  thumbnail_url?: string; cover_version?:string; playback_url: string; download_url: string;
};
type Result = {
 media_type?: "image"|"video"; preview_url?:string;
  frame_id: string; video_id: string; display_name: string; source_name: string; source_kind: string;
  timestamp_ms: number; segment_start_ms: number; segment_end_ms: number; thumbnail_url: string;
  playback_url: string; score: number; near_duplicate?: boolean; match_sources: string[];
  match_details?: Array<{type:string;text:string;start_ms:number;end_ms:number}>;
  catalog_code?: string;
};
type RecognitionType = "visual"|"ocr"|"person"|"subtitle"|"metadata";
type UploadTask = {
  id: string; filename: string; title?: string; source_id: string; status: string; progress: number;
  bytes_received: number; size_bytes: number; message?: string; error?: string; created_at?: string; updated_at?: string; video_id?: string | null; thumbnail_url?: string | null;
  relative_path: string; chunk_size: number; total_chunks: number; received_chunks: number[];
  stage?:string;stage_label?:string;stages?:Array<{key:string;state:"pending"|"active"|"completed"|"failed"|"cancelled";progress:number;label:string}>;failure_stage?:"transfer"|"commit"|"catalog";
  can_cancel?:boolean;can_retry?:boolean;can_discard?:boolean;requires_reupload?:boolean;
  recovery_state?:"receiving"|"available"|"catalog"|"missing"|"released";recovery_mode?:"original"|"encrypted"|"catalog";
  content_sha256?:string;deduplicated?:boolean;retry_count?:number;next_retry_at?:string;
  transfer_phase?:string;transfer_done_bytes?:number|null;transfer_total_bytes?:number|null;transfer_speed?:number|null;transfer_sample_at?:number;
  transferred_bytes?:number;resume_mode?:"restart"|"offset"|"deduplicated";
  phase?:"receiving"|"queued"|"encrypting"|"transferring"|"external_copying"|"external_verifying"|"indexing"|"completed"|"failed"|"cancelled";
  storage_backend?:"legacy_webdav"|"openlist_native";receive_progress?:number;
  external_progress?:number;external_status?:string;external_task_ref?:string;
  collection_id?:string;collection_parent_id?:string;tag_ids?:string[];origin?:"browser"|"webdav"|"server";
  cleanup_state?:"idle"|"pending"|"done"|"failed"|"not_applicable";cleanup_error?:string|null;can_cleanup_staging?:boolean;
};
// purgeable 由 /v1/uploads 分页载荷给出（不依赖当前页），用来给「清理」按钮标数。
type UploadPurgeable = {failed:number;cancelled:number;completed:number;will_free_bytes:number};
type UploadPage = {items:UploadTask[];status_items:UploadTask[];active_count:number;failed_count:number;page:number;page_size:number;total:number;pages:number;terminal_count?:number;purgeable?:UploadPurgeable};
type UploadFilters = {status:"all"|"active"|"failed"|"completed"|"cancelled";source_id:string;query:string};
// 上传状态的唯一文案表：状态胶囊与状态筛选的下拉共用同一组短词，两处不可能再漂移。
// stage_label（阶段名）只在详情里出现，它描述的是"阶段"，不是"状态"。
const UPLOAD_STATUS_TEXT:Record<string,string>={queued:"待上传",paused:"待上传",receiving:"上传中",transferring:"上传中",indexing:"上传中",failed:"上传失败",completed:"上传完成",cancelled:"已取消"};
function uploadStatusText(status:string){return UPLOAD_STATUS_TEXT[status]||"上传中"}

type DownloadTask = {
  id:string;kind:"url"|"magnet"|"torrent";display_name:string;source_id:string;relative_path:string;
  status:string;progress:number;total_bytes:number;completed_bytes:number;download_speed:number;transfer_phase?:string;transfer_done_bytes?:number|null;transfer_total_bytes?:number|null;transfer_speed?:number|null;transfer_sample_at?:number;
  error?:string;files:string[];created_at:string;proxy?:DownloadProxyValue;
};
type Person = { id: string; name: string; face_count: number; thumbnail_url?: string; is_named: boolean; hidden?: boolean; actor_id?: string };
type Actor = { id: string; name: string; video_count: number; thumbnail_url?: string; person_id?: string; aliases?: string[] };
type JobLane = "ai"|"transfer"|"download"|"scan";
type InferenceDiagnostics = {requested_device?:string;actual_device?:string;primary_backend?:string;language_candidates?:string[];selected_language?:string;fallback_scope?:"job"|"component"|null;fallback_reason?:string|null;gpu_quality_score?:number|null;cpu_verification_quality?:number|null};
type Job = { id:string;kind:string;lane?:JobLane;status:string;progress:number;message?:string;error?:string;attempts:number;created_at:string;started_at?:string;finished_at?:string;heartbeat_at?:string;pause_reason?:string;cancel_requested?:number;inference_diagnostics?:InferenceDiagnostics;video_id?:string|null;video_title?:string|null };
type JobPage = {items:Job[];page:number;page_size:number;total:number;pages:number;retryable_failed_count:number;terminal_count?:number};
// 后端契约：POST /v1/jobs/purge 与 POST /v1/uploads/purge 的回执形状。
type PurgeResult = {errors?:{id:string;error:string}[];matched:number;removed:number;skipped_active:number;freed_bytes:number;will_free_bytes?:number;eligible_terminal_count?:number;skipped_recent?:number;job_ids?:string[];upload_ids?:string[]};
type JobSort = "recent"|"oldest"|"failed_first";
const JOB_SORTS:Array<[JobSort,string]>=([["recent","最近创建"],["oldest","最早创建"],["failed_first","失败优先"]] as Array<[JobSort,string]>);
type FileItem = { key: string; name: string; is_dir: boolean; size_bytes: number; modified_at?: string };
type TrashItem = { id: string; source_id: string; display_name: string; original_key: string; size_bytes: number; deleted_at: string; expires_at: string };
type TagItem = { id: string; name: string; group_id: string; group_name: string; selection_mode: "single"|"multi" };
type Tag = TagItem & { ai_enabled: boolean; ai_method: "visual"|"text"|"examples"; example_threshold?:number; ai_description: string; ai_threshold: number; match_terms: string[]; video_count: number };
type TagGroup = { id: string; name: string; selection_mode: "single"|"multi"; sort_order: number; tag_count: number; video_count: number; tags: Tag[] };
type Suggestion = { id: string; video_id: string; video_title?: string; tag_id: string; tag_name: string; group_id: string; group_name: string; selection_mode: "single"|"multi"; confidence: number; status: string; evidence: Array<{kind:string;text?:string;frame_id?:string;thumbnail_url?:string;timestamp_ms?:number;start_ms?:number;score?:number}> };
type ThemePreference = "system"|"light"|"dark";
type CollectionViewMode = "index"|"detail"|"manage";
type CollectionRoute = {mode:CollectionViewMode;id?:string};
type Preferences = { autoplay: boolean; mask_covers: boolean; theme:ThemePreference; home_video_columns:1|2; upload_paths: Record<string,string>; notifications_seen_at?: string };
type ActivityItem = { id: string; type: string; kind: string; status: string; message?: string; error?: string; timestamp: string; progress?: number };
type BackupStatus = { empty:boolean;can_restore:boolean;blockers:Record<string,number>;business_counts:Record<string,number>;supported_format_versions:number[];max_upload_bytes:number;max_extract_bytes:number };
type BackupResult = { scope:"keys"|"full";created_at:string;source_app_version:string;counts:Record<string,number>;scan_jobs:Array<{source_id:string;job_id:string}>;warnings:string[] };
type BackupExport = {id:string;job_id?:string;scope:"keys"|"full";status:"queued"|"running"|"completed"|"failed";filename?:string;size_bytes?:number;error?:string;created_at?:string;finished_at?:string;expires_at?:string};
type Profile = {nickname:string;avatar:{text:string;color:string;accent?:string};role:string;created_at?:string;counts:{favorites:number;likes:number;history:number;continue_watching:number}};
type CollectionItem = {id:string;name:string;description:string;cover_video_id?:string;video_count:number;duration_ms:number;thumbnail_url?:string;created_at?:string;updated_at?:string};
type HomeVideoSection = {id:string;title:string;total:number;items:Video[];tag_id?:string;group_name?:string};
type HomeFeed = {video_count:number;updated_at?:string;recent:HomeVideoSection;collections:{total:number;items:CollectionItem[]};categories:HomeVideoSection[];people:Actor[];unorganized:HomeVideoSection|null};
type CollectionTreeItem = {id:string;collection_id:string;parent_id?:string|null;kind:"group"|"video";name?:string;video_id?:string;position:number;path:string[];duration_ms:number;video_count?:number;children?:CollectionTreeItem[];video?:Video};
type CollectionDetail = CollectionItem & {videos:Video[];items:CollectionTreeItem[]};
type VideoMarker = {id:string;video_id:string;position_ms:number;title?:string;created_at:string;updated_at:string};
type StorageEntry = {bytes:number|null;available:boolean;mode?:string;reason?:string;active_bytes?:number;reclaimable_bytes?:number;entries?:number;children?:Record<string,StorageEntry>;locations?:Array<{source_id:string;name:string;path:string;bytes:number;available:boolean;reason?:string}>;instances?:Array<{source_id:string;instance_id:string;state:string;active_refs:number;cache_bytes:number;runtime_bytes:number;last_access_at?:string|null}>};
type StorageUsage = {schema_version?:number;collected_at?:string;disk:{total_bytes:number;used_bytes:number;available_bytes:number};app_bytes:number;categories:Record<string,StorageEntry>;cached_seconds?:number};
type SourceCapacity = {source_id:string;scope:"local"|"remote";status:"available"|"unsupported"|"unreachable";total_bytes:number;used_bytes:number;available_bytes:number;provider:"local"|"rclone"|"webdav"|"manual";collected_at:string;cached_seconds:number;reason?:string};
type ResourceLaneStatus = {limit:number;running:number;queued:number;paused:number;pressure_reason?:string};
type DatabaseResourceStatus = {engine:"postgresql";journal_mode:"server";writer_queue_depth:number;writer_active:boolean;last_wait_ms:number;max_wait_ms:number;lock_retry_count:number;slow_transaction_count:number;pool_size?:number;pool_in_use?:number;pool_idle?:number;pool_waiters?:number};
type ResourceProfile = "quiet"|"balanced"|"turbo";
type ResourceIoStatus = {supported:boolean;state:"normal"|"paused"|"emergency";scope?:"data_volume"|"system";some_avg10:number;some_avg60:number;full_avg10:number;full_avg60:number;effective_limit_bytes:number;volume_supported?:boolean;volume_sampled?:boolean;volume_device?:string;volume_mount_point?:string;volume_in_flight?:number;volume_utilization_percent?:number};
type AiGpuMode = "low"|"balanced"|"throughput";
type ResourceStatus = {compile_cache?:{usage?:Record<string,{used_bytes:number;limit_bytes:number}>;freed_bytes?:number;checked_at?:number};ai_gpu_device?:string;accelerator?:{devices:string[];device_names:Record<string,string>;effective_device:string;unavailable_reason?:string|null};profile:ResourceProfile;ai_gpu_mode?:AiGpuMode;ai_gpu_profile?:{mode:AiGpuMode;selected_mode?:AiGpuMode;degraded?:boolean;hint:string;streams:number;batch_size:number};gpu?:{supported:boolean;utilization_percent?:number|null;engines:Record<string,number|null>;memory_supported:boolean;memory_total_bytes?:number|null;memory_used_bytes?:number|null;collector?:string|null;reason?:string|null;collected_at:string};manual_pause:boolean;manual_transfer_pause?:boolean;pressure_reason?:string;running_jobs:number;paused_jobs:number;cpu_percent:number;memory_total_bytes:number;memory_available_bytes:number;disk_available_bytes:number;database?:DatabaseResourceStatus;lanes?:Record<JobLane,ResourceLaneStatus>;policy:{cpu_pause_percent:number;cpu_resume_percent:number;memory_reserve_mb:number;memory_reserve_percent:number;disk_reserve_gb:number};io?:ResourceIoStatus;remote_cache?:{limit_bytes:number;used_bytes:number;active_bytes:number;evictable_bytes:number;entries:number;downloading:number};rclone?:{managed:number;orphaned:number;draining:number;verifying:number;unresolved:number;reclaimed:number;last_checked_at?:string;next_check_seconds:number;reasons:Record<string,number>;cache_bytes:number;vfs_cache_bytes?:number;active_cache_bytes?:number;reclaimable_cache_bytes?:number;runtime_bytes?:number;encryption_staging_bytes?:number;instances?:StorageEntry["instances"]}};
type WebDavServerConfig = {enabled:boolean;source_id:string|null;relative_path:string;url:string;username:string;direct_access:boolean;direct_port:number;gateway_supported:false};
type PullRefreshPhase = "idle"|"pulling"|"ready"|"refreshing"|"settling";
type PlayerPointerState = {id:number;x:number;y:number;position:number;preview:number;axis:"pending"|"horizontal"|"vertical";held:boolean;priorRate:number;pointerType:string;controlsVisibleAtStart:boolean};
type AccessMode = "direct" | "gateway";
type ModelComponent = "visual"|"ocr"|"faces";
type ModelInstallation = {job_id:string;status:"queued"|"running"|"failed"|"completed";progress:number;message?:string;error?:string};
type LoadStatus = {phase:"idle"|"loading"|"ready"|"error";refreshing:boolean;error?:string};
type AppResource = "home"|"sources"|"videos"|"uploads"|"downloads"|"people"|"actors"|"groups"|"preferences"|"activity"|"profile"|"collections";
// 历史状态只有「页面」一种。曾经还有 kind:"more"（移动端「更多」面板），
// 但那个面板的触发按钮在 `{!isMobile && <aside>}` 里 —— 手机端不渲染、桌面端被 CSS 隐藏，
// 整块不可达，已删除。移动端面板由 components/MobileShell.tsx 用 imagefindMobileSheet 承担。
type AppHistoryState = {kind:"page";page:Page;scrollY:number;videoId?:string;position?:number;homeSection?:string;collectionId?:string;collectionMode?:CollectionViewMode;playbackCollectionId?:string};

type DialogRequest = {
  kind:"confirm"|"input"|"choice";title:string;message?:string;defaultValue?:string;danger?:boolean;
  confirmLabel?:string;cancelLabel?:string;
  resolve:(value:boolean|string|null)=>void;
};
function normalizeCollectionDetail(value:CollectionDetail):CollectionDetail{
  const videos=Array.isArray(value.videos)?value.videos:[];
  if(Array.isArray(value.items))return {...value,videos};
  return {...value,videos,items:videos.map((video,position)=>({id:video.collection_item_id||`legacy-${video.id}`,collection_id:value.id,parent_id:null,kind:"video" as const,video_id:video.id,position,path:[],duration_ms:video.duration_ms||0,video}))};
}
let showAppDialog:((request:DialogRequest)=>void)|null=null;
let showToast:((message:string,type?:"success"|"error")=>void)|null=null;
function appConfirm(title:string,message="",danger=false){return new Promise<boolean>(resolve=>showAppDialog?.({kind:"confirm",title,message,danger,resolve:value=>resolve(value===true)}))}
function appPrompt(title:string,defaultValue="",message=""){return new Promise<string|null>(resolve=>showAppDialog?.({kind:"input",title,message,defaultValue,resolve:value=>resolve(typeof value==="string"?value:null)}))}
function appChoice(title:string,message:string,confirmLabel:string,cancelLabel:string,danger=false){return new Promise<boolean|null>(resolve=>showAppDialog?.({kind:"choice",title,message,confirmLabel,cancelLabel,danger,resolve:value=>resolve(typeof value==="boolean"?value:null)}))}
function toast(message:string,type:"success"|"error"="success"){showToast?.(message,type)}

const idleLoad=():LoadStatus=>({phase:"idle",refreshing:false});
function mergeLoadStatus(...values:LoadStatus[]):LoadStatus{
  const initial=values.find(value=>value.phase==="idle"||value.phase==="loading");
  if(initial)return {phase:initial.phase,refreshing:false,error:initial.error};
  const failed=values.find(value=>value.phase==="error");
  if(failed)return failed;
  return {phase:"ready",refreshing:values.some(value=>value.refreshing),error:values.find(value=>value.error)?.error};
}

function mobileScrollContainer(){
  if(!window.matchMedia("(max-width: 720px)").matches)return null;
  return document.querySelector<HTMLElement>(".content");
}
function scrollPosition(){return mobileScrollContainer()?.scrollTop??window.scrollY}
function scrollToPosition(top=0,behavior:ScrollBehavior="auto"){
  const container=mobileScrollContainer();
  if(container){container.scrollTo({top,behavior});return}
  window.scrollTo({top,behavior});
}
function scrollInstant(top=0){
  const target=mobileScrollContainer();const root=target||document.documentElement;const prior=root.style.scrollBehavior;
  root.style.scrollBehavior="auto";scrollToPosition(top,"auto");root.style.scrollBehavior=prior;
}

const THEME_STORAGE_KEY="imagefind:theme";
function storedTheme():ThemePreference{
  const value=document.documentElement.dataset.themePreference||localStorage.getItem(THEME_STORAGE_KEY);
  return value==="light"||value==="dark"?value:"system";
}
function applyTheme(theme:ThemePreference){
  const dark=theme==="dark"||(theme==="system"&&window.matchMedia("(prefers-color-scheme: dark)").matches);
  document.documentElement.dataset.theme=dark?"dark":"light";
  document.documentElement.dataset.themePreference=theme;
  document.documentElement.style.colorScheme=dark?"dark":"light";
  document.querySelector<HTMLMetaElement>('meta[name="theme-color"]')?.setAttribute("content",dark?"#0f1115":"#f7f8fa");
  localStorage.setItem(THEME_STORAGE_KEY,theme);
}

function AppDialogHost(){
  const [request,setRequest]=useState<DialogRequest|null>(null);const [value,setValue]=useState("");const input=useRef<HTMLInputElement>(null);
  const close=useCallback((result:boolean|string|null)=>setRequest(current=>{current?.resolve(result);return null}),[]);
  useEffect(()=>{showAppDialog=next=>{setRequest(next);setValue(next.defaultValue||"")};return()=>{showAppDialog=null}},[]);
  useEffect(()=>{if(request)input.current?.focus()},[request]);
  if(!request)return null;
  const dismiss=request.kind==="confirm"?false:null;
  return <ModalBackdrop className="modal-backdrop app-dialog-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget)close(dismiss)}}><form className="dialog app-dialog" role="alertdialog" aria-modal="true" onSubmit={event=>{event.preventDefault();close(request.kind==="input"?value:true)}}><header><div><p className="eyebrow">ImageFind</p><h2>{request.title}</h2></div><button type="button" className="icon-button" aria-label="关闭" onClick={()=>close(dismiss)}><X/></button></header>{request.message&&<p>{request.message}</p>}{request.kind==="input"&&<label>请输入<input ref={input} value={value} onChange={event=>setValue(event.target.value)}/></label>}<footer><button type="button" className="secondary" onClick={()=>close(request.kind==="choice"?false:dismiss)}>{request.cancelLabel||"取消"}</button><button className={request.danger?"primary destructive":"primary"}>{request.confirmLabel||(request.kind==="input"?"确定":"继续")}</button></footer></form></ModalBackdrop>
}

function ToastHost(){
  const [items,setItems]=useState<Array<{id:number;message:string;type:string}>>([]);
  useEffect(()=>{showToast=(message,type="success")=>{const id=Date.now()+Math.random();setItems(current=>[...current,{id,message,type}]);window.setTimeout(()=>setItems(current=>current.filter(item=>item.id!==id)),2600)};return()=>{showToast=null}},[]);
  return <div className="toast-host" aria-live="polite">{items.map(item=><div className={item.type} key={item.id}>{item.type==="success"?<CheckCircle2/>:<AlertCircle/>}{item.message}</div>)}</div>
}

function formatTime(ms = 0) {
  const total = Math.max(0, Math.floor(ms / 1000));
  const h = Math.floor(total / 3600), m = Math.floor((total % 3600) / 60), s = total % 60;
  return h ? `${h}:${String(m).padStart(2, "0")}:${String(s).padStart(2, "0")}` : `${m}:${String(s).padStart(2, "0")}`;
}

function formatSize(value = 0) {
  if (!value) return "0 B";
  const units = ["B", "KB", "MB", "GB", "TB"];
  const index = Math.min(Math.floor(Math.log(value) / Math.log(1024)), units.length - 1);
  return `${(value / 1024 ** index).toFixed(index > 2 ? 2 : index ? 1 : 0)} ${units[index]}`;
}

const mediaExtensionPattern="(?:mp4|m4v|mov|mkv|webm|avi|wmv|flv|ts|m2ts|mts|mpg|mpeg|3gp)";
function cleanMediaTitle(value:string){
  const raw=(value||"").trim();
  const leaf=raw.split(/[\\/]/).pop()?.trim()||raw;
  const hashOnly=leaf.match(/^([a-f\d]{32,64})(?:\.[a-z\d]{2,5})*$/i);
  if(hashOnly)return `未命名影片 · ${hashOnly[1].slice(0,8)}`;
  let title=leaf
    .replace(new RegExp(`\\.[a-f\\d]{32,64}(?:\\.${mediaExtensionPattern})*$`,"i"),"")
    .replace(new RegExp(`^(?:[a-f\\d]{32,64})[\\s._-]+`,"i"),"")
    .replace(new RegExp(`(?:\\.${mediaExtensionPattern})+$`,"i"),"")
    .replace(/_+/g," ")
    .replace(/^[\s.\-_·—–]+|[\s.\-_·—–]+$/g,"")
    .trim();
  if(!title)title=leaf.replace(/\.[^.]+$/,"").trim();
  if(/^[a-f\d]{32,64}$/i.test(title))return `未命名影片 · ${title.slice(0,8)}`;
  return title||"未命名影片";
}
function mediaTitle(video:Pick<Video,"title"|"display_name">){
  const title=(video.title||"").trim();const fallback=(video.display_name||"").trim();
  return title&&title!==fallback?title:cleanMediaTitle(fallback||title);
}

/**
 * 演员名列表。
 *
 * 后端 `/videos` 返回的 `actors` 是对象数组（`{id, name, ...}`），不是字符串数组。
 * 早先直接 `video.actors.map(name => <span>{name}</span>)` 会把对象当 React 子节点渲染，
 * 触发 "Objects are not valid as a React child" 并让**整个播放器页白屏**；
 * `join()` 的地方则会输出 `[object Object]`。这里统一归一化，两种形状都吃。
 */
type NamedEntry = string | { id?: string; name?: string };

function toNames(values:NamedEntry[]|undefined):string[]{
  const out:string[]=[];
  for(const value of values||[]){
    if(typeof value==="string"){const text=value.trim();if(text)out.push(text);continue}
    const text=(value?.name||"").trim();
    if(text)out.push(text);
  }
  return out;
}

/** 演员名列表。 */
function actorNames(actors:Video["actors"]|undefined):string[]{return toNames(actors as NamedEntry[]|undefined)}

/** 标签名列表。同 actorNames：`tags` 也可能是对象数组。 */
function videoTagNames(tags:Video["tags"]|undefined):string[]{return toNames(tags as NamedEntry[]|undefined)}

function resourceIoSummary(io?:ResourceIoStatus){
  if(!io?.supported)return "当前系统不提供 I/O 指标，继续使用 CPU、内存和剩余空间保护";
  const limit=`后台上限 ${formatSize(io.effective_limit_bytes||0)}/s`;
  if(io.scope==="data_volume"){
    if(!io.volume_sampled)return `正在采样应用数据卷${io.volume_mount_point?` ${io.volume_mount_point}`:""} · ${limit}`;
    return `应用数据卷利用率 ${Number(io.volume_utilization_percent||0).toFixed(1)}% · 全局等待 ${Number(io.full_avg10||0).toFixed(1)}%（仅供参考） · ${limit}`;
  }
  return `整机部分等待 ${Number(io.some_avg10||0).toFixed(1)}% · 全部等待 ${Number(io.full_avg10||0).toFixed(1)}% · ${limit}`;
}

// 分类名是唯一的：设置页的两块存储面板与共用分解组件都读这张表，杜绝同键两名。
const storageLabels:Record<string,string>={database:"数据库",ai_index:"AI 索引",models:"模型",thumbnails:"缩略图",preview_cache:"预览与缓存",remote_cache:"远程媒体缓存",upload_staging:"上传临时文件",upload_recovery:"上传恢复副本",other:"其他数据",remote_media_cache:"AI 远程媒体",rclone_vfs_cache:"rclone VFS 缓存",rclone_runtime:"rclone 运行文件",upload_receive:"上传接收暂存",download_staging:"后台下载暂存",encryption_work:"加密工作目录",openlist_local_staging:"OpenList 本地中转",query_images:"搜索图片",hls_preview:"HLS 预览"};
function storageLabel(key:string){return storageLabels[key]||key}
function storageEntryNote(value:StorageEntry){
  if(value.available===false)return value.reason||"当前无法统计";
  const active=value.active_bytes||0, reclaimable=value.reclaimable_bytes||0;
  if(active||reclaimable)return `活动 ${formatSize(active)} · 可清理 ${formatSize(reclaimable)}`;
  return "";
}
function storageCategorySum(categories:Record<string,StorageEntry>){
  return Object.values(categories).reduce((total,value)=>total+(value.available===false?0:value.bytes||0),0);
}
// 存储分解要能自证：分类合计必须等于 app_bytes，否则把差额和原因一起说出来。
function StorageBreakdown({children,appBytes}:{children?:Record<string,StorageEntry>|null;appBytes?:number}){
  // 参数由接口提供，形状不可信：缺 categories 的响应不该让整页崩掉。
  const safe:Record<string,StorageEntry>=children&&typeof children==="object"?children:{};
  const entries=Object.entries(safe);
  const sum=storageCategorySum(safe);
  const declared=typeof appBytes==="number"&&Number.isFinite(appBytes)?appBytes:null;
  const diff=declared===null?0:declared-sum;
  const unreconciled=declared!==null&&Math.abs(diff)>1024*1024;
  return <div className="storage-breakdown">
    {entries.map(([key,value])=><div className={`storage-breakdown-row${key==="upload_recovery"?" upload-recovery":""}`} key={key}><div><span>{storageLabel(key)}</span>{storageEntryNote(value)&&<small>{storageEntryNote(value)}</small>}{key==="upload_recovery"&&<small>保留用于断点续传；删除后只能重新上传</small>}{value.locations?.length?<small>{value.locations.length} 个 OpenList 中转路径</small>:null}</div><b>{value.available===false?"无法统计":formatSize(value.bytes||0)}</b></div>)}
    {declared!==null&&<div className={`storage-breakdown-total${unreconciled?" unreconciled":""}`} role="status"><div><span>分类合计</span><small>{unreconciled?`与 ImageFind 总量相差 ${formatSize(Math.abs(diff))}${diff>0?"（未归入任何分类）":"（分类重复计算）"}`:"与 ImageFind 总量一致"}</small></div><b>{formatSize(sum)} / {formatSize(declared)}</b></div>}
  </div>;
}

function AvatarMark({profile,className="",loading=false}:{profile:Profile|null;className?:string;loading?:boolean}){
  if(loading)return <span className={`generated-avatar avatar-loading ${className}`.trim()} role="status" aria-label="正在加载个人资料"><RefreshCw className="spin"/></span>;
  const primary=profile?.avatar.color||"#3974dc";const accent=profile?.avatar.accent||"#6f9df1";
  const hex=/^#([0-9a-f]{6})$/i.exec(primary)?.[1];
  const light=hex&&(parseInt(hex.slice(0,2),16)*.299+parseInt(hex.slice(2,4),16)*.587+parseInt(hex.slice(4,6),16)*.114)>180;
  return <span className={`generated-avatar ${className}`.trim()} style={{backgroundImage:`linear-gradient(145deg,${primary},${accent})`,color:light?"#3465af":"#fff"}}>{profile?.avatar.text||"IF"}</span>;
}

function jobLabel(kind:string){
  return ({suggest_duplicates:"重复内容检查",set_video_cover:"设置视频封面",index_video:"解析视频资料",scan_source:"扫描媒体库",refresh_path:"刷新上传文件",install_models:"安装 AI 模型",prepare_ai_runtime:"修复 AI 运行环境",suggest_tags:"生成标签建议",transfer_upload:"传输上传文件",server_directory_upload:"服务端目录上传",aria2_download:"后台下载"} as Record<string,string>)[kind]||kind.replaceAll("_"," ");
}

const jobLaneLabels:Record<JobLane,string>={ai:"AI 识别",transfer:"上传转存",download:"后台下载",scan:"来源扫描"};
function jobLaneForKind(kind:string):JobLane{
  if(["transfer_upload","refresh_path","server_directory_upload"].includes(kind))return "transfer";
  if(kind==="aria2_download")return "download";
  if(["scan_source","set_video_cover"].includes(kind))return "scan";
  return "ai";
}

function sourceLabel(source?: Source | Video) {
  if (!source) return "私有媒体库";
  const mode = "config" in source ? source.config.mode : source.source_mode;
  const driver = "config" in source ? source.config.driver : source.source_driver;
  const backend = "config" in source ? source.config.storage_backend : undefined;
  if (backend === "openlist_native") return mode === "encrypted" ? "OpenList 后台加密库" : "OpenList 后台复制";
  if (driver === "alist") return mode === "encrypted" ? "AList 加密库" : "AList 直连";
  return ("config" in source ? source.kind : source.source_kind) === "local" ? "本地媒体库" : "WebDAV";
}

function normalizeUploadPage(value:UploadPage|UploadTask[],requestedPage:number,pageSize=10):UploadPage{
  if(!Array.isArray(value))return value;
  const active=value.filter(item=>["receiving","queued","transferring","indexing"].includes(item.status));
  const failed=value.filter(item=>item.status==="failed");const pages=Math.max(1,Math.ceil(value.length/pageSize));const page=Math.min(Math.max(1,requestedPage),pages);
  return {items:value.slice((page-1)*pageSize,page*pageSize),status_items:[...active,...failed],active_count:active.length,failed_count:failed.length,page,page_size:pageSize,total:value.length,pages};
}

// 上传状态按钮：数字只出现在角标里，可见文案只说一次"什么坏了 / 有多少条"。
// 角标 5 + 文案"上传失败" ⇒ 页面上 "5" 恰好出现一次；旧版的 `，共 5 个任务` 会把同一个
// 数字第三次印在同一个按钮里，并且把上传失败和后台任务失败混成同一个词。
// label 只作为无状态时的短名（"上传"），一旦有失败/进行中，可见文案就换成明确主语。
function UploadStatusButton({uploads,uploadCounts,downloads=[],queue=[],onUpload,onCenter,label="上传",alwaysCenter=false,className="",loading=false,onOpenUploadsPage}:{uploads:UploadTask[];uploadCounts?:Pick<UploadPage,"active_count"|"failed_count">;downloads?:DownloadTask[];queue?:QueueEntry[];onUpload:()=>void;onCenter:()=>void;label?:string;alwaysCenter?:boolean;className?:string;loading?:boolean;onOpenUploadsPage?:boolean}){
  const activeUploads=uploads.filter(item=>["receiving","queued","transferring","indexing"].includes(item.status));
  const activeDownloads=downloads.filter(item=>["queued","downloading","transferring"].includes(item.status));
  const failedUploads=uploads.filter(item=>item.status==="failed");const failedDownloads=downloads.filter(item=>item.status==="failed");
  // 本地队列里还没创建服务端会话的条目（等待、暂停、需要重新选择文件）不在服务端计数里，
  // 必须自己算上；已经有服务端会话的条目由服务端计数负责，避免重复。
  const localPending=queue.filter(item=>!item.serverId&&["waiting","uploading","paused","offline","needs-file"].includes(item.status));
  const localFailed=queue.filter(item=>!item.serverId&&item.status==="failed");
  const activeCount=(uploadCounts?.active_count??activeUploads.length)+activeDownloads.length+localPending.length;
  const failedCount=(uploadCounts?.failed_count??failedUploads.length)+failedDownloads.length+localFailed.length;
  const previous=useRef(activeCount);const [success,setSuccess]=useState(false);
  useEffect(()=>{if(previous.current>0&&!activeCount&&!failedCount){setSuccess(true);const timer=window.setTimeout(()=>setSuccess(false),1800);previous.current=activeCount;return()=>window.clearTimeout(timer)}previous.current=activeCount},[activeCount,failedCount]);
  const count=failedCount||activeCount;const mode=loading?"loading":failedCount?"failed":activeCount?"active":success?"success":"idle";
  const firstDownload=activeDownloads[0];
  // subject 是"谁"，detail 是"发生了什么"；两者拼起来只出现一次数量。
  const subject=mode==="loading"?"正在读取":failedCount?"上传失败":activeCount?"上传中":success?"上传完成":(label||"上传中心");
  const detail=mode==="loading"?"正在读取传输任务状态":mode==="idle"?"选择影片上传或新建后台下载":mode==="success"?"传输任务已完成":failedCount?`${failedCount} 条等待处理`:activeUploads[0]?.message||(firstDownload?`${firstDownload.display_name} · 后台下载 ${Math.round(firstDownload.progress*100)}%`:"传输任务进行中");
  const description=count>0?`${subject} ${count} 条`:`${subject}：${detail}`;
  const hint=count>0?`${description} · ${detail}`:description;
  const icon=mode==="loading"?<RefreshCw className="spin"/>:mode==="failed"?<AlertCircle/>:mode==="success"?<CheckCircle2/>:activeDownloads.length&&!activeUploads.length?<Download/>:<Upload/>;
  // 角标永远只有数字；主语在旁边的 span 里，两者各说各的，可见文本里数字恰好出现一次。
  // 可访问名就是入口名（如「上传中心」），状态放 aria-describedby —— 先前把整句
  // 状态文本塞进 aria-label，会让名称随失败数变化（例如"上传失败 5 条 · …点击打开上传中心"），
  // 按名称定位会失效，屏幕阅读器读到的也不是一个入口名。
  const statusId=useId();
  return <button className={`upload-status ${mode} ${className}`.trim()} aria-busy={loading} data-failed={failedCount||undefined} data-subject={subject} aria-label={label||"上传中心"} aria-describedby={statusId} title={hint} onClick={()=>{
    if(loading)return;
    // 已经在上传中心时，这个入口应当打开上传对话框 —— 否则在有进行中任务的情况下
    // 它只会回到本页，手机端就再也进不了上传对话框。
    if(onOpenUploadsPage){if(!alwaysCenter)onUpload();return}
    if(alwaysCenter||count)onCenter();else onUpload();
  }}>{alwaysCenter?<span className="mobile-more-icon">{icon}</span>:icon}{subject!==label&&<span className="upload-status-subject">{subject}</span>}<span>{label||"上传"}</span>{count>0&&<b aria-hidden="true">{count>99?"99+":count}</b>}<small className="sr-only" id={statusId} aria-live="polite">{hint}</small></button>
}



// 后台任务失败计数：与上传角标完全同源的做法 —— 服务端 total，前端不数数。
// 只覆盖任务中心拥有的 ai/scan 两条通道，所以"后台任务失败 68 条"和"上传失败 5 条"
// 永远不会再被同一个词指代。轮询故意很轻（page_size=1，15s），列表页自己会实时取数。
const JOB_BADGE_INTERVAL_MS=15000;
function useJobFailureCounts(enabled:boolean){
  const [counts,setCounts]=useState<{owned:number;external:number}>({owned:0,external:0});
  useEffect(()=>{
    if(!enabled){setCounts({owned:0,external:0});return}
    let cancelled=false;
    const read=async()=>{
      if(document.hidden)return;
      const [owned,external]=await Promise.all([
        api<JobPage>("/jobs?page=1&page_size=1&lanes=ai,scan&status=failed&view=worklist").then(value=>value.total).catch(()=>null),
        api<JobPage>("/jobs?page=1&page_size=1&lanes=transfer,download&status=failed").then(value=>value.total).catch(()=>null),
      ]);
      if(cancelled)return;
      // 只有数字真的变了才 setState：否则每 15 秒一次轮询都会重建侧栏按钮，
      // 用户（和 Playwright）点下去的一瞬间节点就换了。
      setCounts(current=>{
        const next={owned:owned??current.owned,external:external??current.external};
        return next.owned===current.owned&&next.external===current.external?current:next;
      });
    };
    void read();
    const timer=window.setInterval(()=>void read(),JOB_BADGE_INTERVAL_MS);
    document.addEventListener("visibilitychange",read);
    return()=>{cancelled=true;window.clearInterval(timer);document.removeEventListener("visibilitychange",read)};
  },[enabled]);
  return counts;
}

/**
 * 侧栏存储条的数据（原型 app.js L89 的 `.storage` 区块）。
 *
 * 原型写的是演示值「演示存储 · 1.68 TB / 4 TB」；正式版改为真实磁盘用量，
 * 取不到时整条不渲染（不留空壳、不填假数字）。
 * 与任务角标同样只做轻量轮询，并且仅在国内宽度下启用（手机外壳没有侧栏）。
 */
const SIDEBAR_STORAGE_INTERVAL_MS=60000;
function useSidebarStorage(enabled:boolean){
  const [usage,setUsage]=useState<StorageUsage|null>(null);
  useEffect(()=>{
    if(!enabled){setUsage(null);return}
    let cancelled=false;
    const read=async()=>{
      if(document.hidden)return;
      try{
        const value=await api<StorageUsage>("/storage/usage");
        // 只有形状正确才收下：缺 disk 的响应会让渲染期读属性抛错，直接白屏整个应用。
        if(!cancelled)setUsage(value&&value.disk?value:null);
      }catch{/* 取不到就保持 null，侧栏不渲染存储条 */}
    };
    void read();
    const timer=window.setInterval(()=>void read(),SIDEBAR_STORAGE_INTERVAL_MS);
    document.addEventListener("visibilitychange",read);
    return()=>{cancelled=true;window.clearInterval(timer);document.removeEventListener("visibilitychange",read)};
  },[enabled]);
  return usage;
}function AuthScreen({ configured, onReady }: { configured: boolean; onReady: () => void }) {
  const [password, setPassword] = useState("");
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [rememberDevice, setRememberDevice] = useState(true);
  const [oidcName, setOidcName] = useState("");
  useEffect(() => {
    if (!configured) return;
    let live = true;
    api<{oidc?:{enabled:boolean;name:string}}>("/auth/methods").then(value => {
      if (live && value.oidc?.enabled) setOidcName(value.oidc.name);
    }).catch(() => {});
    return () => { live = false; };
  }, [configured]);
  async function loginOidc() {
    setBusy(true); setError("");
    try {
      const value = await api<{authorization_url:string}>("/auth/oidc/start", {method:"POST",body:JSON.stringify({client:"web"})});
      window.location.assign(value.authorization_url);
    } catch (reason) { setError((reason as Error).message); setBusy(false); }
  }
  // 密码显隐：只切换输入框的 type，不影响校验与提交内容。
  const [revealPassword, setRevealPassword] = useState(false);
  async function submit(event: FormEvent) {
    event.preventDefault(); setError("");
    if (!configured && password !== confirm) return setError("两次输入的密码不一致");
    setBusy(true);
    try {
      const value = await api<{ csrf_token: string }>(configured ? "/auth/login" : "/setup", {
        method: "POST", body: JSON.stringify({ password, remember_device: rememberDevice })
      });
      setCsrf(value.csrf_token); onReady();
    } catch (reason) { setError((reason as Error).message); } finally { setBusy(false); }
  }
  return <main className="auth-shell login-layout">
    <section className="login-art" aria-hidden="true">
      <div>
        <h1>{AUTH.loginHeroTitle}</h1>
        <p>{AUTH.loginHeroCaption}</p>
      </div>
    </section>
    <form className="login-form" onSubmit={submit}>
      <div className="auth-brand"><BrandMark/><strong>ImageFind</strong></div>
      <h1>{configured ? PAGE_HEAD.login.title : "创建管理员"}</h1>
      <p>{configured ? PAGE_HEAD.login.subtitle : "设置独立密码，保护本机私有媒体库。"}</p>
      <label className="field">管理员密码<span className="password-field"><input autoFocus type={revealPassword?"text":"password"} value={password} minLength={configured ? 1 : 10} onChange={e => setPassword(e.target.value)} placeholder={AUTH.passwordPlaceholder}/><button type="button" className="password-toggle" aria-label={AUTH.passwordToggle} aria-pressed={revealPassword} onClick={()=>setRevealPassword(value=>!value)}>{revealPassword?<EyeOff/>:<Eye/>}</button></span></label>
      {!configured && <label className="field">确认密码<input type="password" value={confirm} minLength={10} onChange={e => setConfirm(e.target.value)} placeholder={AUTH.passwordPlaceholder}/></label>}
      <label className="remember-device"><input type="checkbox" aria-label="信任此设备" checked={rememberDevice} onChange={event=>setRememberDevice(event.target.checked)}/><span><strong>信任此设备</strong><small>{rememberDevice?"保持登录 90 天":"关闭浏览器后需要重新登录"}</small></span></label>
      {error && <div className="error"><AlertCircle />{error}</div>}
      <button className="primary wide" disabled={busy}>{busy ? "请稍候…" : configured ? AUTH.submit : "创建并进入"}</button>
      {oidcName && <button type="button" className="secondary wide" disabled={busy} onClick={()=>void loginOidc()}>{oidcName}</button>}
      <p className="note"><ShieldCheck /> 单管理员 · 本地 AI · 不上传分析数据</p>
    </form>
  </main>;
}

function GatewayAccessScreen({message}:{message:string}){
  return <main className="auth-shell"><section className="auth-card gateway-access-card">
    <div className="auth-brand"><span className="brand-symbol"/><strong>Image<span>Find</span></strong></div>
    <div className="auth-lock"><ShieldCheck/></div><p className="eyebrow">飞牛网关验证</p>
    <h1>需要飞牛管理员身份</h1><p className="muted">{message}</p>
    <button className="primary wide" onClick={()=>window.location.reload()}><RefreshCw/>重新验证</button>
  </section></main>;
}


function VideoCard({ video, onPlay, hidden, selecting=false, selected=false, onSelect, showActions=true }: { video:Video;showActions?:boolean;onPlay:(video:Video)=>void;hidden:boolean;selecting?:boolean;selected?:boolean;onSelect?:(video:Video)=>void }) {
  const [menu,setMenu]=useState(false),[organize,setOrganize]=useState<'tags'|'collection'|null>(null);
  const longPress=useLongPress<Video>(()=>setMenu(true),selecting);
  const displayTitle=mediaTitle(video);
  const summary=[video.catalog_code,actorNames(video.actors).slice(0,2).join(" / ")].filter(Boolean).join(" · ");
  const categoryTags=[...new Map(video.tag_items.map(tag=>[tag.id,tag])).values()];
  const visibleTags=categoryTags.slice(0,2);const hiddenTagCount=Math.max(0,categoryTags.length-visibleTags.length);
  const categoryDescription=categoryTags.length?`，分类 ${categoryTags.map(tag=>tag.name).join("、")}`:"";
  const activate=()=>{if(selecting)onSelect?.(video);else onPlay(video)};
  return <><article className={`video-card ${hidden?"masked":""} ${selecting?"selecting":""} ${selected?"selected":""}`.trim()} role="button" tabIndex={0} aria-pressed={selecting?selected:undefined} aria-label={`${selecting?`${selected?"取消选择":"选择"} ${displayTitle}`:`${isImageMedia(video)?"查看图片":"播放"} ${displayTitle}`}${categoryDescription}`} {...longPress(video)} onClick={activate} onKeyDown={event=>{if(event.target!==event.currentTarget)return;if(event.key==="Enter"||event.key===" "){event.preventDefault();activate()}}}>
    <div className="video-thumb"><Thumb src={video.thumbnail_url||video.preview_url} title={displayTitle} />
      {!!visibleTags.length&&<span className="video-cover-tags" aria-hidden="true">{visibleTags.map(tag=><span title={`${tag.group_name}：${tag.name}`} key={tag.id}>{tag.name}</span>)}{hiddenTagCount>0&&<b title={`另有 ${hiddenTagCount} 个分类`}>+{hiddenTagCount}</b>}</span>}
      {!isImageMedia(video)&&<span className="duration">{formatTime(video.duration_ms)}</span>}
      <span className="hover-play">{isImageMedia(video)?<ImageIcon/>:<Play fill="currentColor" />}</span>
      {selecting&&<span className="video-select-check" aria-hidden="true">{selected?<CheckCircle2/>:<span/>}</span>}
    </div>
    <div className="video-info"><h3>{displayTitle}</h3>{summary&&<p>{summary}</p>}</div>
  {showActions&&!selecting&&<button className="icon-button video-more" aria-label={`${displayTitle}的更多操作`} onClick={event=>{event.stopPropagation();setMenu(true)}}><MoreVertical/></button>}
  </article>{menu&&<Sheet title={displayTitle} onClose={()=>{setMenu(false)}}><div className="browser-filters"><button className="secondary" onClick={()=>{setMenu(false);setOrganize('tags')}}><Tags/>加入分类</button><button className="secondary" onClick={()=>{setMenu(false);setOrganize('collection')}}><Boxes/>加入合集</button></div></Sheet>}{organize&&<VideoOrganizeDialog video={video} kind={organize} onClose={()=>setOrganize(null)} onSaved={()=>toast('整理已完成')}/>}</>;
}

function useRailState(itemCount:number,density:number){
  const ref=useRef<HTMLDivElement>(null);const [edge,setEdge]=useState({start:true,end:false});
  const update=useCallback(()=>{const node=ref.current;if(!node)return;setEdge({start:node.scrollLeft<=2,end:node.scrollLeft+node.clientWidth>=node.scrollWidth-2})},[]);
  useLayoutEffect(()=>{const node=ref.current;if(!node)return;update();const resize=new ResizeObserver(update);resize.observe(node);node.addEventListener("scroll",update,{passive:true});return()=>{resize.disconnect();node.removeEventListener("scroll",update)}},[itemCount,density,update]);
  const move=(direction:-1|1)=>{const node=ref.current;if(!node)return;node.scrollBy({left:direction*node.clientWidth*.86,behavior:window.matchMedia("(prefers-reduced-motion: reduce)").matches?"auto":"smooth"})};
  return {ref,edge,move};
}

type ListPlay=(video:Video,position?:number,queue?:Video[])=>void;

function HomeVideoRail({section,columns,hidden,onPlay,onViewAll,showLayout,onColumns}:{section:HomeVideoSection;columns:1|2;hidden:boolean;onPlay:ListPlay;onViewAll:()=>void;showLayout?:boolean;onColumns?:(value:1|2)=>void}){
  const {ref:trackRef,edge,move}=useRailState(section.items.length,columns);
  void showLayout;void onColumns;
  // 首页「最近新增」按原型（app.js L104）叫「最近添加 / 为记忆留一个位置」；
  // 其余货架（分类、标签聚合）用服务端给的标题。
  const isRecent=section.id==="recent";
  const title=isRecent?SECTIONS.recent.title:section.title;
  return <section className="home-content-rail" aria-labelledby={`home-section-${section.id}`}><header><div className="rail-heading"><h2 id={`home-section-${section.id}`}>{title}</h2><p>{isRecent?`${section.total} 部影片`:`${section.group_name?`${section.group_name} · `:""}${section.total} 部影片`}</p></div><div className="home-rail-actions"><span className="home-rail-paging"><button aria-label={`向前浏览${title}`} disabled={edge.start} onClick={()=>move(-1)}><ChevronLeft/></button><button aria-label={`向后浏览${title}`} disabled={edge.end} onClick={()=>move(1)}><ChevronRight/></button></span><button className="text-button" onClick={onViewAll}>查看全部 <ChevronRight/></button></div></header><div ref={trackRef} className={`home-rail-track columns-${columns}`}>{section.items.map(video=><VideoCard showActions={false} key={video.id} video={video} onPlay={video=>onPlay(video,undefined,section.items)} hidden={hidden}/>)}</div></section>;
}

/**
 * 手机首页：直接呈现最近添加的双列视频流。
 *
 * 与桌面首页的差异只在呈现：同一份 `/home` 载荷、同一个 VideoCard 与同一批跳转回调，
 * 因此收藏／进度／遮罩等状态与桌面完全一致。
 *
 * 手机端不渲染分区标题行：计划要求「手机直接呈现最近添加的双列视频流」，
 * 且原型约定移动端不呈现概览性区块；封面流紧贴 96px 导航之下从 96px 开始，
 * 这样 390×844 首屏可以完整展示八张卡片，也满足「封面从约 108px 开始」的验收意图。
 */
/**
 * 手机搜索结果行。
 *
 * 计划要求「每项先呈现主要命中，其余片段展开查看」，并且所有定位都必须使用接口返回的
 * 毫秒时间。因此这里的结构是：
 *   - 首个命中来源 + 命中时间直接可见；
 *   - 其余匹配来源与命中片段文字放在 details 里按需展开；
 *   - 时间全部来自 `segment_start_ms` / `segment_end_ms` / `timestamp_ms`，不生成虚构片段。
 */
const MATCH_SOURCE_LABELS:Record<string,string>={semantic:"画面语义",image:"相似画面",ocr:"OCR 文字",subtitle:"字幕",person:"人物识别",metadata:"影片资料",filename:"文件名",path:"路径"};
function matchSourceLabel(source:string){return MATCH_SOURCE_LABELS[source]||source}

function MobileResultRow({result,title,onPlay}:{result:Result;title:string;onPlay:()=>void}){
  const sources=result.match_sources||[];
  const primary=sources[0];
  const rest=sources.slice(1);
  const detail=result.match_details?.[0];
  return <article className="mobile-result-row">
    <button type="button" className="mobile-result-main" onClick={onPlay} aria-label={isImageMedia(result)?`查看图片 ${title}`:`播放 ${title}，从 ${formatTime(result.segment_start_ms)} 开始`}>
      <span className="mobile-result-thumb"><Thumb src={result.thumbnail_url||result.preview_url} title={title}/><i>{isImageMedia(result)?<ImageIcon/>:<Play fill="currentColor"/>}</i></span>
      <span className="mobile-result-body">
        <strong>{title}</strong>
        <small>{result.catalog_code||result.source_name}</small>
        <span className="mobile-result-hit">
          {primary&&<b>{matchSourceLabel(primary)}匹配</b>}
          {!isImageMedia(result)&&<em>{formatTime(result.segment_start_ms)}–{formatTime(result.segment_end_ms)}</em>}
        </span>
      </span>
    </button>
    {(rest.length>0||detail?.text)&&<details className="mobile-result-more">
      <summary>{isImageMedia(result)?"匹配详情":"其余片段"}</summary>
      <div>
        {rest.length>0&&<p className="mobile-result-sources">{rest.map(source=><b key={source}>{matchSourceLabel(source)}</b>)}</p>}
        {detail?.text&&<blockquote>{detail.text}</blockquote>}
        {!isImageMedia(result)&&<p className="muted">命中时间 {formatTime(detail?.start_ms??result.segment_start_ms)}–{formatTime(detail?.end_ms??result.segment_end_ms)}</p>}
      </div>
    </details>}
  </article>;
}

function RetainedPage({active,children}:{active:boolean;children:ReactNode}) {
  const [visited,setVisited]=useState(active); if(active&&!visited)setVisited(true);
  return visited||active?<div className="retained-page" hidden={!active}>{children}</div>:null;
}

function MobileHomePage({section,hidden,onPlay,active}:{section:HomeVideoSection;hidden:boolean;active:boolean;onPlay:ListPlay}){
  const [panel,setPanel]=useState(false);
  useEffect(()=>{if(!active){setPanel(false);return}const open=()=>setPanel(true);window.addEventListener(MOBILE_PANEL_EVENT,open);return()=>window.removeEventListener(MOBILE_PANEL_EVENT,open)},[active]);
  const [columns,setColumns]=useState(()=>localStorage.getItem('imagefind:home-mobile-columns')==='1'?1:2);
  const [extra,setExtra]=useState<Video[]>([]),[busy,setBusy]=useState(false),[error,setError]=useState(""),[done,setDone]=useState(false);
  const generation=useRef(0),pending=useRef(false),offset=useRef(section.items.length);
  useEffect(()=>{const requests=generation;requests.current++;pending.current=false;offset.current=section.items.length;setExtra([]);setBusy(false);setError("");setDone(false);return()=>{requests.current++}},[section]);
  const rows=[...section.items,...extra.filter(v=>!section.items.some(i=>i.id===v.id))];
  async function more(){
    if(pending.current||done)return;
    pending.current=true;setBusy(true);setError("");const ticket=generation.current;
    try{const next=await api<Video[]>(`/videos?sort=added&limit=24&offset=${offset.current}`);if(ticket!==generation.current)return;offset.current+=next.length;setExtra(old=>[...old,...next.filter(v=>!section.items.some(i=>i.id===v.id)&&!old.some(i=>i.id===v.id))]);setDone(next.length<24)}catch(e){if(ticket===generation.current)setError((e as Error).message)}finally{if(ticket===generation.current){pending.current=false;setBusy(false)}}
  }
  return <div className="mobile-home-page" aria-label={`${section.title}，共 ${section.total} 部影片`}>{panel&&<Sheet title="筛选与管理" className="task-management-sheet" onClose={()=>setPanel(false)}><div className="panel-controls"><div className="browser-view" role="group" aria-label="首页视频布局">{[2,1].map(value=><button key={value} aria-pressed={columns===value} onClick={()=>{setColumns(value);localStorage.setItem('imagefind:home-mobile-columns',String(value))}}>{value===1?'单列':'双列'}</button>)}</div></div></Sheet>}<div className={`mobile-home-grid ${columns===1?'mobile-home-single':''}`}>{rows.map(video=><VideoCard showActions={false} key={video.id} video={video} onPlay={video=>onPlay(video,undefined,rows)} hidden={hidden}/>)}</div>{error&&<p className="error" role="alert">{error}</p>}<AutoLoadMore hasMore={!done&&rows.length<section.total} busy={busy} error={error} onLoad={more}/></div>;
}


/**
 * 桌面页头，对应原型 `pageHead`（app.js L84）：
 * `<header class="page-head"><div><h1>…</h1><p>…</p></div><div class="page-actions">…</div></header>`
 *
 * 标题与副标题一律来自 `copy.ts`（逐字取自原型），页面不自造文案。
 * `actions` 是本页真实可用的操作按钮，按原型顺序排列。
 */
function PageHead({title,subtitle,eyebrow,actions,back=false,className=""}:{title:string;subtitle?:string;eyebrow?:string;actions?:ReactNode;back?:boolean;className?:string}){
  return <header className={`page-heading page-head ${className}`.trim()}>
    {back&&<button className="icon-button page-back" aria-label="返回" onClick={()=>window.history.back()}><ArrowLeft/></button>}
    <div>{eyebrow&&<p className="eyebrow">{eyebrow}</p>}<h1>{title}</h1>{subtitle&&<p>{subtitle}</p>}</div>
    {actions&&<div className="page-heading-actions">{actions}</div>}
  </header>;
}

/** 首页页头的日期胶囊（原型用日历图标 + 「10 月 4 日 · 星期日」），这里用真实当天。 */
function todayChip(){
  const now=new Date();
  const weekday=["星期日","星期一","星期二","星期三","星期四","星期五","星期六"][now.getDay()];
  return `${now.getMonth()+1} 月 ${now.getDate()} 日 · ${weekday}`;
}

function DesktopContinue({refreshKey,hidden,onPlay,onHistory}:{refreshKey?:string;hidden:boolean;onPlay:ListPlay;onHistory:()=>void}){
  const [items,setItems]=useState<Video[]>([]),[error,setError]=useState("");
  const [saved,setSaved]=useState<Set<string>>(new Set());
  const load=useCallback(()=>{api<Video[]>("/videos?continue_only=true&sort=last_played&limit=3").then(rows=>{const visible=rows.filter(v=>v.progress_ms>0&&!v.completed).slice(0,3);setItems(visible);setSaved(new Set(visible.filter(v=>v.favorited).map(v=>v.id)));setError("")}).catch(e=>setError((e as Error).message))},[]);
  useEffect(()=>{load()},[load,refreshKey]);
  async function toggleSaved(video:Video){
    const next=!saved.has(video.id);
    setSaved(current=>{const value=new Set(current);if(next)value.add(video.id);else value.delete(video.id);return value});
    try{await api(`/videos/${video.id}/state`,{method:"PATCH",body:JSON.stringify({favorited:next})})}catch(reason){setError((reason as Error).message);void load()}
  }
  if(!items.length&&!error)return null;
  // 原型 home()（app.js:104）的「继续观看」是**一大两小**：
  // 左边 `.feature`（顶部「继续上次观看」胶囊 + 右上收藏 + 标题/元信息/继续播放按钮/观看进度条），
  // 右边 `.continue-side` 两张 `.continue-item`（缩略图 + 时长 + 标题 + 「已观看 …」+ 播放按钮 + 底部细进度）。
  const [feature,...side]=items;
  const progress=(video:Video)=>Math.min(100,video.duration_ms?video.progress_ms/video.duration_ms*100:0);
  const category=(video:Video)=>videoTagNames(video.tags)[0]||video.catalog_code||video.source_name||"本地媒体库";
  return <section className="desktop-continue">
    <div className="section-head continue-head">
      <h2>{SECTIONS.continueWatching.title}</h2>
      <button type="button" className="text-link" onClick={onHistory}>{SECTIONS.continueWatching.link}<ChevronRight/></button>
    </div>
    {error?<div className="error">{error}<button className="secondary" onClick={load}>重试</button></div>:<div className="continue-layout">
      <article className={`feature ${hidden?"masked":""}`}>
        <Thumb src={feature.thumbnail_url} title={mediaTitle(feature)} loading="eager"/>
        <span className="feature-top"><Play/>继续上次观看</span>
        <button type="button" className="icon-button bookmark" aria-label={`${saved.has(feature.id)?"取消收藏":"收藏"}${mediaTitle(feature)}`} aria-pressed={saved.has(feature.id)} onClick={()=>void toggleSaved(feature)}><Bookmark/></button>
        <div className="feature-content">
          <h2>{mediaTitle(feature)}</h2>
          <p>{[category(feature),formatTime(feature.duration_ms)].filter(Boolean).join("  /  ")}</p>
          <button type="button" className="btn white" onClick={()=>onPlay(feature,feature.progress_ms,items)}><Play/>继续播放</button>
          <div className="watch-progress"><div className="track"><span style={{width:`${progress(feature)}%`}}/></div><small>已观看 {formatTime(feature.progress_ms)}<span style={{float:"right"}}>共 {formatTime(feature.duration_ms)}</span></small></div>
        </div>
      </article>
      <div className="continue-side">{side.map(video=><article className={`continue-item ${hidden?"masked":""}`} key={video.id}>
        <button type="button" className="thumb" onClick={()=>onPlay(video,video.progress_ms,items)} aria-label={`继续播放 ${mediaTitle(video)}`}><Thumb src={video.thumbnail_url||video.preview_url} title={mediaTitle(video)}/>{!isImageMedia(video)&&<span className="duration">{formatTime(video.duration_ms)}</span>}</button>
        <div className="info"><button type="button" className="grow" onClick={()=>onPlay(video,video.progress_ms,items)}><h3>{mediaTitle(video)}</h3><p>已观看 {formatTime(video.progress_ms)} · {category(video)}</p></button><button type="button" className="icon-button" onClick={()=>onPlay(video,video.progress_ms,items)} aria-label={`继续播放 ${mediaTitle(video)}`}><Play/></button></div>
        <span className="mini-progress" style={{width:`${progress(video)}%`}}/>
      </article>)}</div>
    </div>}
  </section>
}

function HomeCollectionRail({collections,total,onOpen,onViewAll}:{collections:CollectionItem[];total:number;onOpen:(id:string)=>void;onViewAll:()=>void}){
  const {ref:trackRef,edge,move}=useRailState(collections.length,2);
  return <section className="home-content-rail home-collection-rail" aria-labelledby="home-section-collections"><header><div className="rail-heading"><h2 id="home-section-collections">{SECTIONS.myCollections.title}</h2><p>{total} 个合集</p></div><div className="home-rail-actions"><span className="home-rail-paging"><button aria-label="向前浏览合集" disabled={edge.start} onClick={()=>move(-1)}><ChevronLeft/></button><button aria-label="向后浏览合集" disabled={edge.end} onClick={()=>move(1)}><ChevronRight/></button></span><button className="text-button" onClick={onViewAll}>查看全部 <ChevronRight/></button></div></header><div ref={trackRef} className="home-rail-track home-collection-track">{collections.map(collection=><button className="home-collection-card" key={collection.id} onClick={()=>onOpen(collection.id)}><span><Thumb src={collection.thumbnail_url} title={collection.name}/><i>{collection.video_count} 部</i></span><strong>{collection.name}</strong><small>{collection.description||(collection.duration_ms?`总时长 ${formatTime(collection.duration_ms)}`:"时长待识别")}</small></button>)}</div></section>;
}


/**
 * 视频简介内容：桌面与手机共用同一份呈现，手机额外套一层 details 折叠。
 * 抽出它是为了避免折叠时复制一份正文导致两处文案漂移。
 */
function PlayerIntro({video}:{video:Video}){
  return <>
    <div className="metadata-pills"><b>{video.width ? `${video.width >= 3800 ? "4K" : "1080P"}` : "视频"}</b><b>{formatSize(video.size_bytes)}</b>{video.studio && <b>{video.studio}</b>}{video.series && <b>{video.series}</b>}</div>
    <p>{video.description || "这个视频尚未添加简介。可以编辑演员、番号、片商、合集和标签，AI 画面索引不受文件资料影响。"}</p>
    {!!actorNames(video.actors).length && <div className="inline-tags"><Users />{actorNames(video.actors).map(name => <span key={name}>{name}</span>)}</div>}
    {!!videoTagNames(video.tags).length && <div className="inline-tags"><Tags />{videoTagNames(video.tags).map(name => <span key={name}>{name}</span>)}</div>}
  </>;
}

function PlayerPage({ video, startMs, videos, collections, onBack, onPlay, onEdit, onDeleted, preferences, onPreferences, onState, onCollectionsChanged, playbackCollectionId, playbackQueue }: {
  playbackQueue:Video[]; playbackCollectionId?:string; video: Video; startMs: number; videos: Video[]; onBack: () => void; onPlay: (video: Video, inCollection?:boolean) => void; onEdit: () => void;
  onDeleted:()=>void|Promise<void>;collections:CollectionItem[];preferences: Preferences; onPreferences:(value:Partial<Preferences>)=>void; onState:(video:Video,state:Partial<Video>)=>void;onCollectionsChanged:()=>Promise<void>;
}) {
  // 与外壳共用同一个断点判定，避免播放器自己再写一遍 matchMedia。
  const isMobile = useIsMobile();
  const element = useRef<HTMLVideoElement>(null);
  const stage = useRef<HTMLDivElement>(null);
  const hls = useRef<HlsInstance | null>(null);
  const [fallback, setFallback] = useState(false);
  const fallbackAttempted=useRef(false);
  const [playerStatus,setPlayerStatus]=useState<"connecting"|"loading"|"ready"|"buffering"|"seeking"|"fallback"|"error">("connecting");
  const [message, setMessage] = useState("");
  const [liked, setLiked] = useState(video.liked);
  const [saved, setSaved] = useState(video.favorited);
  const [masked, setMasked] = useState(false);
  const [locked,setLocked]=useState(false),[unlockVisible,setUnlockVisible]=useState(true);
  useEffect(()=>{setLocked(false);setUnlockVisible(true)},[video.id]);
  useEffect(()=>{if(!locked||!unlockVisible)return;const timer=window.setTimeout(()=>setUnlockVisible(false),4000);return()=>window.clearTimeout(timer)},[locked,unlockVisible]);
  const [collectionOpen,setCollectionOpen]=useState(false);const [coverOpen,setCoverOpen]=useState(false);
  const [deleting,setDeleting]=useState(false);const [deleteError,setDeleteError]=useState("");
  const [markers,setMarkers]=useState<VideoMarker[]>([]);const [markersLoading,setMarkersLoading]=useState(true);const [markerError,setMarkerError]=useState("");const [markersOpen,setMarkersOpen]=useState(false);const [directoryOpen,setDirectoryOpen]=useState(false);const [collectionDetail,setCollectionDetail]=useState<CollectionDetail|null>(null);const [collectionError,setCollectionError]=useState('');const [collectionRevision,setCollectionRevision]=useState(0);
  const [playing,setPlaying]=useState(false);const [currentTime,setCurrentTime]=useState(0);const [duration,setDuration]=useState(Math.max(0,(video.duration_ms||0)/1000));const [controlsVisible,setControlsVisible]=useState(true);const [muted,setMuted]=useState(false);const [volume,setVolume]=useState(1);const [rate,setRate]=useState(1);const [rateMenu,setRateMenu]=useState(false);const [gesture,setGesture]=useState("");
  const [route,setRoute]=useState<'direct'|'proxy'>(()=>!['direct','encrypted'].includes(video.source_mode||'')||localStorage.getItem('imagefind:playback-route')==='proxy'?'proxy':'direct');
  const [actualRoute,setActualRoute]=useState<'direct'|'proxy'>('proxy');
  const [informationOpen,setInformationOpen]=useState(false);
  const networkSource=useRef('');
  const [options,setOptions]=useState<'route'|'picture'|'quality'|'more'|null>(null);
  const [picture,setPicture]=useState<'contain'|'fill'|'cover'|'custom'>('contain');
  const [zoom,setZoom]=useState(1),[pan,setPan]=useState({x:0,y:0});
  const [rotation,setRotation]=useState(0);
  const [displaySize,setDisplaySize]=useState({width:video.width||16,height:video.height||9});
  const [stageSize,setStageSize]=useState({width:0,height:0});
  const rotated=rotation%180!==0;
  const displayAspect=rotated?displaySize.height/displaySize.width:displaySize.width/displaySize.height;
  useEffect(()=>{const node=stage.current;if(!node)return;const observer=new ResizeObserver(([entry])=>setStageSize({width:entry.contentRect.width,height:entry.contentRect.height}));observer.observe(node);return()=>observer.disconnect()},[]);
  useEffect(()=>{setRotation(0);setPicture('contain');setZoom(1);setPan({x:0,y:0})},[video.id]);
  useEffect(()=>setDisplaySize({width:video.width||16,height:video.height||9}),[video.id,video.width,video.height]);
  useEffect(()=>{if(options||rateMenu||markersOpen||directoryOpen)setInformationOpen(false)},[options,rateMenu,markersOpen,directoryOpen]);
  useEffect(()=>{
    const orientation=screen.orientation as ScreenOrientation & {lock?:(value:string)=>Promise<void>};
    let owned=false;
    const sync=()=>{if(document.fullscreenElement===stage.current){owned=true;void orientation?.lock?.(displayAspect>=1?'landscape':'portrait').catch(()=>{})}else if(owned){orientation?.unlock?.();owned=false}};
    document.addEventListener('fullscreenchange',sync);sync();
    return()=>{document.removeEventListener('fullscreenchange',sync);if(owned)orientation?.unlock?.()};
  },[displayAspect]);
  const pictureDrag=useRef<{x:number;y:number;pan:{x:number;y:number}}|null>(null);
  const sourceGeneration=useRef(0);
  const [routeRevision,setRouteRevision]=useState(0);
  const [scrubTime,setScrubTime]=useState<number|null>(null);
  const scrubbing=useRef(false);
  const pendingSeek=useRef<{position:number;play:boolean;cached:boolean}|null>(null);
  const mediaReady=useRef(false);
  const bufferEnd=useRef(0);
  const openedAt=useRef(0);
  const bufferTimer=useRef<number|undefined>(undefined);
  const stallTimer=useRef<number|undefined>(undefined);
  const progressBaseline=useRef(video.last_played_at??null);
  const lastPosition=useRef<number|null>(null);
  const playbackDone=useRef(false);
  const stopTimers=()=>{
    window.clearTimeout(bufferTimer.current);window.clearTimeout(stallTimer.current);
    bufferTimer.current=undefined;stallTimer.current=undefined;
  };
  const armStall=()=>{
    if(stallTimer.current!==undefined)return;
    stallTimer.current=window.setTimeout(()=>{
      stallTimer.current=undefined;
      setMessage("媒体长时间未响应，请重试或切换中转");
      setPlayerStatus("error");
    },15000);
  };
  const completeSeek=(target:HTMLVideoElement)=>{
    const pending=pendingSeek.current;
    if(!pending||target.seeking||Math.abs(target.currentTime-pending.position)>.25)return;
    pendingSeek.current=null;mediaReady.current=true;
    lastPosition.current=Math.round((target.currentTime+qualityOffset.current)*1000);
    if(pending.play&&target.paused)void target.play().catch(()=>{});
    if(target.readyState>=3||target.paused){stopTimers();setPlayerStatus("ready")}
    saveProgress();
  };
  const resume=useRef({position:startMs/1000,playing:true,rate:1});
  const directFailed=useRef(false);
  const directPlayback=useRef<DirectSession|null>(null);
  const [pipReady,setPipReady]=useState(false);
  const [bufferedRanges,setBufferedRanges]=useState<Array<{start:number;end:number}>>([]);
  const displayTitle=mediaTitle(video);
  const lastSaved=useRef(0);
  const controlsTimer=useRef<number|undefined>(undefined);const controlsVisibleRef=useRef(true);const gestureTimer=useRef<number|undefined>(undefined);const pointer=useRef<PlayerPointerState>({id:-1,x:0,y:0,position:0,preview:0,axis:"pending",held:false,priorRate:1,pointerType:"touch",controlsVisibleAtStart:true});const longPressTimer=useRef<number|undefined>(undefined);const tapTimer=useRef<number|undefined>(undefined);const lastTap=useRef(0);

  const [quality,setQuality]=useState<PlaybackQuality>('original');
  const [qualities,setQualities]=useState<QualityOption[]>([{id:'original',label:'原画',width:0,height:0}]);
  const [qualityBusy,setQualityBusy]=useState(false),[qualityError,setQualityError]=useState('');
  const [qualityRetry,setQualityRetry]=useState<PlaybackQuality>('original');
  const preparedOriginal=useRef<{url:string;route:'direct'|'proxy';session?:DirectSession}|null>(null);
  const qualityOffset=useRef(0),qualityReturning=useRef(false),qualityApplying=useRef(false);
  const qualitySession=useRef<QualitySession|null>(null),qualityPending=useRef<QualitySession|null>(null);
  const qualityAbort=useRef<AbortController|null>(null);
  const previewAbort=useRef<AbortController|null>(null),previewSession=useRef<string|null>(null);
  const releasePreview=useCallback(()=>{previewAbort.current?.abort();previewAbort.current=null;void releaseQualitySession(previewSession.current||undefined);previewSession.current=null},[]);
  useEffect(()=>{
    const leave=()=>{qualityAbort.current?.abort();void releaseQualitySession(qualitySession.current?.session_id);void releaseQualitySession(qualityPending.current?.session_id);releasePreview()};
    window.addEventListener('pagehide',leave);
    return()=>{window.removeEventListener('pagehide',leave);leave()};
  },[releasePreview]);
  useEffect(()=>{
    let active=true;
    networkSource.current='';setInformationOpen(false);
    setQuality('original');qualityOffset.current=0;qualityApplying.current=false;preparedOriginal.current=null;qualityReturning.current=true;resume.current={position:startMs/1000,playing:true,rate:1};setQualities([{id:'original',label:'原画',width:0,height:0}]);
    void api<{items:QualityOption[]}>(`/videos/${video.id}/qualities`).then(value=>{if(active&&Array.isArray(value.items))setQualities(value.items)}).catch(()=>{});
    return()=>{active=false;qualityAbort.current?.abort();void releaseQualitySession(qualitySession.current?.session_id);void releaseQualitySession(qualityPending.current?.session_id);qualitySession.current=null;qualityPending.current=null};
  },[video.id,startMs]);
  useEffect(()=>{
    let busy=false;
    const tick=async()=>{const session=qualitySession.current;if(busy)return;if(previewSession.current)void api(`/playback-sessions/${previewSession.current}`).catch(()=>{});if(!session)return;busy=true;try{const updated=await api<QualitySession>(`/playback-sessions/${session.session_id}`);if(qualitySession.current?.session_id===session.session_id)qualitySession.current=updated}catch{/* Recovery creates a fresh session when needed. */}finally{busy=false}};
    const timer=window.setInterval(()=>void tick(),15000);return()=>window.clearInterval(timer);
  },[]);
  const switchQuality=useCallback(async(value:PlaybackQuality,position?:number,resumePlayback?:boolean)=>{
    qualityAbort.current?.abort();void releaseQualitySession(qualityPending.current?.session_id);qualityPending.current=null;
    const controller=new AbortController();qualityAbort.current=controller;
    const target=element.current;if(!target)return;
    setQualityError('');setQualityRetry(value);
    if(value==='original'){
      if(!qualitySession.current){setQualityBusy(false);return}
      setQualityBusy(true);
      const probe=document.createElement('video');probe.muted=true;probe.preload='auto';
      try{
        const proxy=new URL(appMediaUrl(video.playback_url),window.location.href);proxy.searchParams.set('mode','proxy');
        let source:{url:string;route:'direct'|'proxy';session?:DirectSession}={url:proxy.toString(),route:'proxy'};
        if(route==='direct'){
          const session=await openDirect(video.id,'playback',message=>{setMessage(message);setPlayerStatus('error')},controller.signal);
          source={url:session.url,route:'direct',session};
        }
        probe.src=source.url;await waitUntilPlayable(probe,controller.signal);
        if(controller.signal.aborted)return;
        resume.current={position:position??target.currentTime+qualityOffset.current,playing:resumePlayback??!target.paused,rate:target.playbackRate};
        source.session?.adopt?.();preparedOriginal.current=source;qualityReturning.current=true;qualityApplying.current=true;qualityOffset.current=0;setQuality('original');
        void releaseQualitySession(qualitySession.current?.session_id);qualitySession.current=null;setRouteRevision(n=>n+1);
      }catch(reason){if(!controller.signal.aborted)setQualityError((reason as Error).message)}
      finally{probe.removeAttribute('src');probe.load();if(!controller.signal.aborted)setQualityBusy(false)}
      return;
    }
    if(route==='direct'&&!qualitySession.current&&!await appConfirm('切换服务端中转', '此画质需要服务器转码并消耗服务器带宽。是否继续？'))return;
    setQualityBusy(true);
    let staged:HlsInstance|null=null;
    const probe=document.createElement('video');probe.muted=true;probe.preload='auto';
    try{
      let session:QualitySession;
      let requested=position??target.currentTime+qualityOffset.current;
      let attempts=0;
      for(;;){
        if(++attempts>3)throw new Error('转码速度暂时跟不上播放，请暂停后重试');
        session=await prepareQuality(video.id,value,requested*1000,controller.signal,next=>{if(controller.signal.aborted)void releaseQualitySession(next.session_id);else qualityPending.current=next});
        const latest=position??target.currentTime+qualityOffset.current;
        if((latest*1000<session.source_end_ms||latest*1000===session.source_end_ms&&session.source_end_ms>=session.duration_ms)&&latest*1000>=session.source_start_ms){requested=latest;break}
        await releaseQualitySession(session.session_id);requested=latest;
      }
      if(!session.playlist_url)throw new Error('播放地址不可用');
      const source=appMediaUrl(session.playlist_url);
      const {default:Hls}=await import('hls.js');
      if(Hls.isSupported()){
        staged=new Hls({maxBufferLength:60});staged.loadSource(source);staged.attachMedia(probe);
      }else if(probe.canPlayType('application/vnd.apple.mpegurl'))probe.src=source;
      else throw new Error('当前浏览器不支持此画质');
      await waitUntilPlayable(probe,controller.signal,!staged);
      if(controller.signal.aborted)return;
      const old=qualitySession.current;
      resume.current={position:position??target.currentTime+qualityOffset.current,playing:resumePlayback??!target.paused,rate:target.playbackRate};
      qualityApplying.current=true;qualityOffset.current=session.source_start_ms/1000;qualitySession.current=session;qualityPending.current=null;
      releasePreview();hls.current?.destroy();hls.current=staged;setFallback(false);setQuality(value);setActualRoute('proxy');
      networkSource.current=new URL(source,window.location.href).href;
      if(staged){staged.detachMedia();staged.attachMedia(target);staged=null}else{target.src=source;target.load()}
      void releaseQualitySession(old?.session_id);
    }catch(reason){if(!controller.signal.aborted){setQualityError((reason as Error).message);await releaseQualitySession((qualityPending.current as QualitySession|null)?.session_id);qualityPending.current=null}}
    finally{staged?.destroy();probe.removeAttribute('src');probe.load();if(!controller.signal.aborted)setQualityBusy(false)}
  },[video.id,video.playback_url,route,releasePreview]);

  function chooseRoute(value:'direct'|'proxy'){
    qualityAbort.current?.abort();void releaseQualitySession(qualityPending.current?.session_id);qualityPending.current=null;preparedOriginal.current?.session?.close();preparedOriginal.current=null;
    const target=element.current;
    if(qualitySession.current&&target){resume.current={position:target.currentTime+qualityOffset.current,playing:!target.paused,rate:target.playbackRate};qualityReturning.current=true;qualityApplying.current=true;qualityOffset.current=0;void releaseQualitySession(qualitySession.current.session_id);qualitySession.current=null;setQuality('original')}
    setQualityBusy(false);setQualityError('');localStorage.setItem('imagefind:playback-route',value);
    if(value===route)setRouteRevision(n=>n+1);else setRoute(value);setOptions(null);
  }

  const hideControls=useCallback(()=>{window.clearTimeout(controlsTimer.current);controlsTimer.current=undefined;controlsVisibleRef.current=false;setControlsVisible(false)},[]);
  const showControls=useCallback((persistent=false)=>{window.clearTimeout(controlsTimer.current);controlsTimer.current=undefined;controlsVisibleRef.current=true;setControlsVisible(true);if(playing&&!persistent&&!markersOpen&&!directoryOpen&&!rateMenu&&!options)controlsTimer.current=window.setTimeout(hideControls,4000)},[directoryOpen,hideControls,markersOpen,playing,rateMenu,options]);
  const showGesture=useCallback((text:string)=>{window.clearTimeout(gestureTimer.current);setGesture(text);gestureTimer.current=window.setTimeout(()=>setGesture(""),900)},[]);

  const togglePlayback=useCallback(()=>{const target=element.current;if(!target)return;resume.current.playing=target.paused;if(target.paused){if(Number.isFinite(target.duration)&&target.currentTime>=target.duration-.1){playbackDone.current=false;lastPosition.current=0;target.currentTime=0}void target.play().catch(reason=>{if(element.current!==target||(reason as Error).name==="AbortError")return;setPlayerStatus("error");setMessage(`无法开始播放：${(reason as Error).message||"浏览器拒绝了播放请求"}`)})}else target.pause();showControls()},[showControls]);
  const toggleFullscreen=useCallback(async()=>{if(!stage.current)return;try{if(document.fullscreenElement)await document.exitFullscreen();else await stage.current.requestFullscreen()}catch(reason){setPlayerStatus("error");setMessage(`无法进入全屏：${(reason as Error).message}`)}},[]);
  const togglePictureInPicture=useCallback(async()=>{
    const target=element.current;if(!target||!document.pictureInPictureEnabled)return;
    if(!document.pictureInPictureElement&&(target.readyState<1||!target.videoWidth)){showGesture('视频加载后可用');return}
    try{if(document.pictureInPictureElement)await document.exitPictureInPicture();else await target.requestPictureInPicture()}
    catch{showGesture('暂时无法打开画中画，请稍后重试')}
  },[showGesture]);

  const startPreview = useCallback(async (position: number) => {
    if (fallbackAttempted.current) {
      setPlayerStatus("error");setMessage("原始文件和兼容预览均无法播放，请重试或下载原文件");return;
    }
    const generation=sourceGeneration.current;
    releasePreview();const controller=new AbortController();previewAbort.current=controller;
    fallbackAttempted.current=true;
    setFallback(true);setPlayerStatus("fallback");setMessage("");
    try {
      const value = await preparePreview(video.id,Math.max(0,position),controller.signal,next=>{
        if(controller.signal.aborted||generation!==sourceGeneration.current)void releaseQualitySession(next.session_id);
        else previewSession.current=next.session_id;
      });
      const target = element.current;
      if (!target || controller.signal.aborted || generation!==sourceGeneration.current || !value.playlist_url) {void releaseQualitySession(value.session_id);return}
      qualityOffset.current=value.source_start_ms/1000;
      resume.current.position=position/1000;
      if (target.canPlayType("application/vnd.apple.mpegurl")) {
        networkSource.current=new URL(appMediaUrl(value.playlist_url),window.location.href).href;
        target.src = appMediaUrl(value.playlist_url);
        target.load();void target.play().catch(()=>{setPlayerStatus("ready")});
      } else {
        const { default: Hls } = await import("hls.js");
        if(generation!==sourceGeneration.current)return;
        if (!Hls.isSupported()) throw new Error("当前浏览器不支持 HLS");
        hls.current?.destroy();
        const player = new Hls({ maxBufferLength: 60, liveDurationInfinity: true });
        networkSource.current=new URL(appMediaUrl(value.playlist_url),window.location.href).href;
        hls.current = player; player.loadSource(appMediaUrl(value.playlist_url)); player.attachMedia(target);
        player.on(Hls.Events.MANIFEST_PARSED, () => {setMessage("");setPlayerStatus("ready");void target.play().catch(()=>{})});
        player.on(Hls.Events.ERROR, (_, data) => { if (data.fatal){setPlayerStatus("error");setMessage("播放中断，请重试");player.destroy();hls.current=null;releasePreview();} });
      }
    } catch (reason) { if(!controller.signal.aborted&&generation===sourceGeneration.current){releasePreview();setPlayerStatus("error");setMessage((reason as Error).message);} }
  }, [video.id,releasePreview]);
  const seekTo=useCallback((value:number)=>{const target=element.current;if(!target)return;const next=Math.max(0,Math.min(duration,value));if(previewSession.current&&next<qualityOffset.current){fallbackAttempted.current=false;void startPreview(next*1000);return}if(qualitySession.current){const session=qualitySession.current;if(next*1000<session.source_start_ms||next*1000>=session.source_end_ms){void switchQuality(session.quality,next);return}}const local=next-qualityOffset.current;
    if(Math.abs(target.currentTime-local)<.05&&!target.seeking)return;
    stopTimers();
    let cached=false;
    for(let i=0;i<target.buffered.length;i++)if(target.buffered.start(i)<=local&&target.buffered.end(i)>local){cached=true;break}
    pendingSeek.current={position:local,play:!target.paused,cached};
    mediaReady.current=false;playbackDone.current=false;
    if(!cached)setPlayerStatus("seeking");
    armStall();
    target.currentTime=local;setCurrentTime(next);
    if(!target.seeking)completeSeek(target)},[duration,switchQuality,startPreview]);


  useEffect(() => {
    const requests=sourceGeneration;
    const generation=++requests.current;
    const target=element.current;
    if(!target)return;
    qualityReturning.current=false;directFailed.current=false;qualityOffset.current=0;
    setFallback(false);setMessage('');setPlayerStatus(route==='proxy'?'loading':'connecting');setBufferedRanges([]);
    mediaReady.current=false;pendingSeek.current=null;bufferEnd.current=0;openedAt.current=performance.now();stopTimers();armStall();
    fallbackAttempted.current=false;hls.current?.destroy();hls.current=null;
    const proxy=()=>{setActualRoute('proxy');const url=new URL(appMediaUrl(video.playback_url),window.location.href);url.searchParams.set('mode','proxy');networkSource.current=url.toString();target.src=url.toString();target.load()};
    const controller=new AbortController();let direct:DirectSession|undefined;
    const fail=(message:string)=>{if(generation===requests.current&&!controller.signal.aborted){target.pause();setActualRoute('direct');setMessage(message);setPlayerStatus('error')}};
    const open=async()=>{
      if(preparedOriginal.current){const source=preparedOriginal.current;preparedOriginal.current=null;direct=source.session;directPlayback.current=direct||null;setActualRoute(source.route);networkSource.current=new URL(source.url,window.location.href).href;target.src=source.url;target.load();return}
      if(route==='proxy'){proxy();return}
      try{
        direct=await openDirect(video.id,'playback',fail,controller.signal);
        if(generation!==requests.current){direct.close();return}
        directPlayback.current=direct;setActualRoute('direct');networkSource.current=new URL(direct.url,location.href).href;target.src=direct.url;target.load();
      }catch(reason){if(!controller.signal.aborted)fail(reason instanceof Error?reason.message:'直连失败，请重试或手动切换中转')}
    };
    void open();
    return()=>{stopTimers();mediaReady.current=false;pendingSeek.current=null;controller.abort();direct?.close();if(directPlayback.current===direct)directPlayback.current=null;if(!qualityReturning.current)resume.current={position:target.currentTime+qualityOffset.current,playing:!target.paused,rate:target.playbackRate};requests.current++;releasePreview();hls.current?.destroy();hls.current=null;target.pause();target.removeAttribute("src");target.load()};
  }, [video.id, video.playback_url, video.source_mode, route, routeRevision,releasePreview]);
  function playbackError(){
    const target=element.current;if(!target)return;
    if(qualitySession.current){setQualityError('画质播放中断，请重试');setQualityRetry(qualitySession.current.quality);return}
    if(route==='direct'&&!qualitySession.current){
      target.pause();
      const direct=directPlayback.current;
      if(!directFailed.current&&direct?.renew){
        directFailed.current=true;const generation=sourceGeneration.current;resume.current.position=target.currentTime||resume.current.position;
        void direct.renew().then(url=>{if(generation!==sourceGeneration.current)return;networkSource.current=new URL(url,location.href).href;target.src=url;target.load()}).catch(reason=>{if(generation===sourceGeneration.current){setMessage(reason instanceof Error?reason.message:'直连刷新失败');setPlayerStatus('error')}});return;
      }
      directFailed.current=true;setMessage('直连播放失败：请检查存储跨域设置、文件编码或网络，重试或手动切换中转');setPlayerStatus('error');return;
    }
    void startPreview((target.currentTime||resume.current.position)*1000);
  }

  useEffect(()=>{let active=true;setMarkersLoading(true);setMarkerError("");api<VideoMarker[]>(`/videos/${video.id}/markers`).then(value=>{if(active)setMarkers(value)}).catch(reason=>{if(active)setMarkerError((reason as Error).message)}).finally(()=>{if(active)setMarkersLoading(false)});return()=>{active=false}},[video.id]);
  useEffect(()=>{
    setCollectionError('');
    if(!playbackCollectionId){setCollectionDetail(null);return}
    let active=true;
    const load=async()=>{
      let value=normalizeCollectionDetail(await api<CollectionDetail>(`/collections/${playbackCollectionId}?media_type=all`));
      while(value.videos.length<value.video_count&&value.videos.length%500===0&&value.videos.length>0){
        const next=await api<Video[]>(`/videos?collection_id=${encodeURIComponent(playbackCollectionId)}&sort=collection&limit=500&offset=${value.videos.length}`);
        if(!active)return;
        const known=new Set(value.videos.map(v=>v.id));const added=next.filter(v=>!known.has(v.id));
        if(!added.length)break;
        value={...value,videos:[...value.videos,...added]};
      }
      const byId=new Map(value.videos.map(v=>[v.id,v]));
      const attach=(items:CollectionTreeItem[]):CollectionTreeItem[]=>items.map(item=>({...item,video:item.video_id?byId.get(item.video_id):item.video,children:item.children?attach(item.children):undefined}));
      if(active)setCollectionDetail({...value,items:attach(value.items)});
    };
    void load().catch(reason=>{if(active){setCollectionDetail(null);setCollectionError((reason as Error).message)}});
    return()=>{active=false};
  },[playbackCollectionId,video.id,collectionRevision]);

  useEffect(()=>{
    if(!rateMenu&&!options)return;
    const trigger=document.activeElement as HTMLElement|null;
    const currentStage=stage.current;
    const panel=currentStage?.querySelector<HTMLElement>('.player-options');
    (panel?.querySelector<HTMLElement>('[aria-checked=true]')||panel?.querySelector<HTMLElement>('[role=menuitemradio]')||panel?.querySelector<HTMLElement>('button'))?.focus({preventScroll:true});
    return()=>{if(trigger?.isConnected)trigger.focus({preventScroll:true});else currentStage?.querySelector<HTMLElement>('.player-more-toggle')?.focus({preventScroll:true})};
  },[rateMenu,options]);
  useEffect(()=>{showControls(informationOpen||!playing||markersOpen||directoryOpen||rateMenu||!!options);return()=>window.clearTimeout(controlsTimer.current)},[informationOpen,directoryOpen,markersOpen,playing,rateMenu,options,showControls]);
  useEffect(()=>()=>{window.clearTimeout(gestureTimer.current);window.clearTimeout(longPressTimer.current);window.clearTimeout(tapTimer.current)},[]);
  useEffect(()=>{const key=(event:KeyboardEvent)=>{if(locked)return;if((event.target as HTMLElement)?.closest("dialog,.playback-information"))return;if(event.key==='Escape'&&(rateMenu||options)){setRateMenu(false);setOptions(null);return;}if(event.key==="Escape"&&(markersOpen||directoryOpen)){event.preventDefault();setMarkersOpen(false);setDirectoryOpen(false);showControls();return}if((event.target as HTMLElement)?.matches("input,textarea,select")||(event.target as HTMLElement)?.closest(".dialog,dialog"))return;const actions:Record<string,()=>void>={" ":togglePlayback,k:togglePlayback,K:togglePlayback,ArrowLeft:()=>{seekTo(currentTime-5);showGesture("快退 5 秒")},ArrowRight:()=>{seekTo(currentTime+5);showGesture("快进 5 秒")},m:()=>{if(element.current){element.current.muted=!element.current.muted;setMuted(element.current.muted)}},M:()=>{if(element.current){element.current.muted=!element.current.muted;setMuted(element.current.muted)}},f:()=>void toggleFullscreen(),F:()=>void toggleFullscreen()};const action=actions[event.key];if(action){event.preventDefault();action();showControls()}};window.addEventListener("keydown",key);return()=>window.removeEventListener("keydown",key)},[locked,currentTime,directoryOpen,markersOpen,seekTo,showControls,showGesture,toggleFullscreen,togglePlayback,rateMenu,options]);

  function syncBuffered(target:HTMLVideoElement){
    const ranges:Array<{start:number;end:number}>=[];
    for(let index=0;index<target.buffered.length;index+=1)ranges.push({start:target.buffered.start(index)+qualityOffset.current,end:target.buffered.end(index)+qualityOffset.current});
    setBufferedRanges(old=>JSON.stringify(old)===JSON.stringify(ranges)?old:ranges);

  }

  function beginPointer(event:ReactPointerEvent<HTMLDivElement>){
    if(event.pointerType==="mouse"&&event.button!==0)return;
    try{event.currentTarget.setPointerCapture(event.pointerId)}catch{/* Synthetic and older WebView pointer streams may not support capture. */}
    const position=(element.current?.currentTime||0)+qualityOffset.current;
    // A mouse move reveals hidden controls before the following pointerdown.
    // Treating that freshly revealed state as an explicit "visible" tap made
    // the 280 ms single-tap timer hide the controls again immediately.  This
    // is especially common in NAS mobile WebViews that synthesize mouse
    // pointer streams from touch. Mouse clicks therefore keep controls open;
    // genuine touch taps retain the usual show/hide toggle.
    pointer.current={id:event.pointerId,x:event.clientX,y:event.clientY,position,preview:position,axis:"pending",held:false,priorRate:element.current?.playbackRate||1,pointerType:event.pointerType,controlsVisibleAtStart:event.pointerType==="mouse"?false:controlsVisibleRef.current||!playing};
    window.clearTimeout(longPressTimer.current);
    if(event.pointerType!=="mouse")longPressTimer.current=window.setTimeout(()=>{if(pointer.current.axis!=="pending"||!element.current)return;pointer.current.held=true;element.current.playbackRate=2;showGesture("2× 快速播放")},500);
  }
  function movePointer(event:ReactPointerEvent<HTMLDivElement>){
    if(event.pointerId!==pointer.current.id)return;
    const target=element.current;if(!target)return;
    const delta=event.clientX-pointer.current.x;const vertical=event.clientY-pointer.current.y;
    if(pointer.current.axis==="pending"){
      if(Math.max(Math.abs(delta),Math.abs(vertical))<10)return;
      pointer.current.axis=Math.abs(vertical)>Math.abs(delta)?"vertical":"horizontal";window.clearTimeout(longPressTimer.current);
    }
    if(pointer.current.axis==="vertical")return;
    event.preventDefault();
    const width=stage.current?.clientWidth||1;const span=Math.max(60,duration*.2);const preview=Math.max(0,Math.min(duration,pointer.current.position+delta/width*span));pointer.current.preview=preview;setCurrentTime(preview);showGesture(`${delta<0?"快退":"快进"}至 ${formatTime(preview*1000)}`);
  }
  function endPointer(event:ReactPointerEvent<HTMLDivElement>){
    if(event.pointerId!==pointer.current.id)return;
    window.clearTimeout(longPressTimer.current);const target=element.current;if(!target)return;
    if(pointer.current.held){target.playbackRate=pointer.current.priorRate;setRate(pointer.current.priorRate);pointer.current.held=false;showControls();pointer.current.id=-1;return}
    if(pointer.current.axis==="vertical"){pointer.current.id=-1;return}
    if(pointer.current.axis==="horizontal"){event.preventDefault();seekTo(pointer.current.preview);showControls();pointer.current.id=-1;return}
    const now=Date.now();const x=event.clientX-(stage.current?.getBoundingClientRect().left||0);const width=stage.current?.clientWidth||1;
    if(now-lastTap.current<280){window.clearTimeout(tapTimer.current);const amount=x<width/2?-10:10;seekTo(target.currentTime+amount);showGesture(amount<0?"快退 10 秒":"快进 10 秒");showControls();lastTap.current=0}else{const visibleAtStart=pointer.current.controlsVisibleAtStart;lastTap.current=now;tapTimer.current=window.setTimeout(()=>{if(markersOpen||directoryOpen||rateMenu||options)showControls(true);else if(visibleAtStart)hideControls();else showControls();lastTap.current=0},280)}
    pointer.current.id=-1;
  }
  function cancelPointer(){window.clearTimeout(longPressTimer.current);const target=element.current;if(target&&pointer.current.held)target.playbackRate=pointer.current.priorRate;pointer.current.id=-1;pointer.current.held=false;pointer.current.axis="pending"}
  function retryPlayback(){setRouteRevision(value=>value+1)}

  async function toggleState(field:"liked"|"favorited",value:boolean){
    await api(`/videos/${video.id}/state`,{method:"PATCH",body:JSON.stringify({[field]:value})});
    if(field==="liked")setLiked(value);else setSaved(value);onState(video,{[field]:value});
  }
  async function addMarker(){const position=Math.max(0,Math.round((element.current?.currentTime||currentTime)*1000));setMarkerError("");try{const marker=await api<VideoMarker>(`/videos/${video.id}/markers`,{method:"POST",body:JSON.stringify({position_ms:position})});setMarkers(current=>[...current,marker].sort((a,b)=>a.position_ms-b.position_ms));toast(`已添加时间点 ${formatTime(position)}`)}catch(reason){setMarkerError((reason as Error).message)}}
  async function renameMarker(marker:VideoMarker){const title=await appPrompt("编辑时间点名称",marker.title||"",`位置 ${formatTime(marker.position_ms)}`);if(title===null)return;try{const updated=await api<VideoMarker>(`/videos/${video.id}/markers/${marker.id}`,{method:"PATCH",body:JSON.stringify({title:title.trim()||null})});setMarkers(current=>current.map(item=>item.id===updated.id?updated:item))}catch(reason){setMarkerError((reason as Error).message)}}
  async function deleteMarker(marker:VideoMarker){if(!await appConfirm("删除时间点",`${marker.title||formatTime(marker.position_ms)} 将从当前视频中移除。`,true))return;try{await api(`/videos/${video.id}/markers/${marker.id}`,{method:"DELETE"});setMarkers(current=>current.filter(item=>item.id!==marker.id))}catch(reason){setMarkerError((reason as Error).message)}}
  function jumpMarker(marker:VideoMarker){seekTo(marker.position_ms/1000);void element.current?.play().catch(()=>{});showControls()}
  async function deleteVideo(){
    const deleteSource=await appChoice(
      `删除“${displayTitle}”`,
      "你可以同时把源文件移入 ImageFind 回收站，也可以只从媒体库移除。仅移除时会清理任务、封面和 AI 索引，并阻止扫描再次自动加入。",
      "移入回收站",
      "仅移出媒体库",
      true,
    );
    if(deleteSource===null)return;
    const confirmed=await appConfirm(
      deleteSource?"确认移入回收站":"确认仅移出媒体库",
      deleteSource
        ?"源文件会移入 ImageFind 回收站，同时清理封面、预览和 AI 索引；到期前可恢复。"
        :"源文件保持不变，但该路径会被标记为已移除，后续扫描不会让它重新出现。",
      true,
    );
    if(!confirmed)return;
    setDeleting(true);setDeleteError("");
    const remove=async(withSource:boolean)=>api<{cancelled_jobs:number;source_deleted:boolean}>(`/videos/${video.id}?delete_source=${withSource}`,{method:"DELETE"});
    try{
      let result;
      try{result=await remove(deleteSource)}catch(reason){
        if(!deleteSource)throw reason;
        const fallback=await appConfirm("源文件处理失败",`${(reason as Error).message}。是否改为仅从媒体库移除？源文件不会被改动。`,true);
        if(!fallback)throw reason;
        result=await remove(false);
      }
      element.current?.pause();
      toast(`${result.source_deleted?"视频已移入回收站":"视频已从媒体库移除"}，索引与缓存已清理${result.cancelled_jobs?`，取消 ${result.cancelled_jobs} 个任务`:""}`);
      await onDeleted();
    }catch(reason){setDeleteError((reason as Error).message)}finally{setDeleting(false)}
  }
  function saveProgress(completed=false,keepalive=false){
    if(completed)playbackDone.current=true;
    if((qualityApplying.current||pendingSeek.current||!mediaReady.current)&&!keepalive&&!completed)return;
    const progress=lastPosition.current;
    if(progress===null&&!completed)return;
    lastSaved.current=Date.now();
    void savePlayback(video.id,{progress_ms:progress??0,completed:playbackDone.current},progressBaseline.current,keepalive)
      .then(saved=>{if(saved){progressBaseline.current=saved.last_played_at??null;onState(video,saved)}});
  }
  const persistProgress=useRef(saveProgress);
  persistProgress.current=saveProgress;
  useEffect(()=>{
    const leave=()=>persistProgress.current(false,true);
    window.addEventListener("pagehide",leave);
    return()=>{window.removeEventListener("pagehide",leave);leave()};
  },[]);
  const related = videos.filter(item => item.id !== video.id).sort((left,right)=>{
    const rank=(item:Video)=>(video.collection_id&&item.collection_id===video.collection_id?8:video.series&&item.series===video.series?6:0)+videoTagNames(item.tags).filter(tag=>videoTagNames(video.tags).includes(tag)).length*3+actorNames(item.actors).filter(actor=>actorNames(video.actors).includes(actor)).length*4+(item.source_id===video.source_id?1:0);
    return rank(right)-rank(left);
  }).slice(0, 7);
  const playbackItems=playbackCollectionId?(collectionDetail?.videos||[]):playbackQueue;
  const collectionIndex=playbackItems.findIndex(item=>item.id===video.id);
  const collectionNext=collectionIndex>=0?playbackItems[collectionIndex+1]:undefined;
  function directoryNodes(nodes:CollectionTreeItem[]):ReactNode{return nodes.map(item=>item.kind==="group"?<div className="player-directory-group" key={item.id}><strong><Folder/>{item.name}</strong><div>{directoryNodes(item.children||[])}</div></div>:item.video?<button className={item.video_id===video.id?"active":""} key={item.id} onClick={()=>{onPlay(item.video!,true);setDirectoryOpen(false)}}><Play/><span><strong>{mediaTitle(item.video)}</strong><small>{item.path.length?item.path.join(" / "):"未分组"} · {formatTime(item.video.duration_ms)}</small></span></button>:null)}
  return <div className="player-page">
    {/* 原型 player() 在版面最上方有一条 `.back`：「← 返回资料库」。 */}
    <button type="button" className="player-back-link" onClick={onBack}><ArrowLeft/>返回资料库</button>
    <div className="player-layout"><div className="player-main">
      <div ref={stage} style={{aspectRatio:'16 / 9'} as CSSProperties} className={`player-stage custom-player ${locked?"player-locked":""} ${masked?"masked-player":""} ${controlsVisible||!playing||qualityBusy||playerStatus!=="ready"?"controls-visible":"controls-hidden"}`} data-playback-source={fallback?"compatible":"original"} onPointerMove={event=>{if(event.pointerType==="mouse")showControls()}} onMouseLeave={()=>playing&&!markersOpen&&!directoryOpen&&!rateMenu&&!options&&hideControls()}>

        {informationOpen&&<PlaybackInformation onClose={()=>setInformationOpen(false)} read={()=>{
          const media=element.current;
          const sourceBitrate=video.video_bitrate_bps||video.container_bitrate_bps;
          const estimated=video.duration_ms?Math.round(video.size_bytes*8000/video.duration_ms):0;
          const address=networkSource.current;
          return {
            '标题':displayTitle,
            '原视频分辨率':video.width&&video.height?`${video.width} × ${video.height}`:'未知',
            '当前播放分辨率':media?.videoWidth&&media?.videoHeight?`${media.videoWidth} × ${media.videoHeight}`:'待播放器读取',
            '时长':formatTime(video.duration_ms||0),
            '编码':video.codec||'未知',
            '原视频码率':sourceBitrate?`${bitrateLabel(sourceBitrate)}${video.video_bitrate_bps?'':'（文件总码率）'}`:estimated?`${bitrateLabel(estimated)}（文件平均码率估算）`:'未知',
            '画质':quality==='original'?'原画':quality,
            '播放方式':fallback||quality!=='original'?'转码（中转）':actualRoute==='direct'?'直链':'中转',
            ...(quality!=='original'?{'目标码率':bitrateLabel({'1080p':5000000,'720p':2500000,'480p':1000000}[quality])}:{}),
            '直链地址':actualRoute==='direct'&&!fallback&&quality==='original'?address:'当前未使用直链',
            '当前播放地址':address||'尚未就绪',
          };
        }}/>}
        <div className="player-picture-plane" style={{position:'absolute',left:'50%',top:'50%',width:stageSize.width?(rotated?stageSize.height:stageSize.width):'100%',height:stageSize.height?(rotated?stageSize.width:stageSize.height):'100%',transform:`translate(-50%,-50%) translate(${picture==='custom'?pan.x*stageSize.width/100:0}px,${picture==='custom'?pan.y*stageSize.height/100:0}px) rotate(${rotation}deg) scale(${picture==='custom'?zoom:1})`}}>
        <video ref={element} playsInline onLoadedData={()=>{
          if(openedAt.current){console.debug("playback_first_frame",{ms:Math.round(performance.now()-openedAt.current)});openedAt.current=0}
        }} style={{width:"100%",height:"100%",objectFit:picture==='custom'?'contain':picture}} poster={appMediaUrl(video.thumbnail_url)}
          onResize={event=>{const v=event.currentTarget;if(v.videoWidth&&v.videoHeight)setDisplaySize({width:v.videoWidth,height:v.videoHeight})}} onLoadedMetadata={event => {const target=event.currentTarget;setPipReady(target.readyState>=1&&target.videoWidth>0);if(target.videoWidth&&target.videoHeight)setDisplaySize({width:target.videoWidth,height:target.videoHeight});setDuration(qualitySession.current||previewSession.current?(video.duration_ms||qualitySession.current?.duration_ms||0)/1000:target.duration||duration);{const requested=resume.current.position-qualityOffset.current;
            const local=Math.max(0,!qualitySession.current&&Number.isFinite(target.duration)&&requested>=target.duration-.1?0:requested);
            target.playbackRate=resume.current.rate;setRate(resume.current.rate);
            if(Math.abs(target.currentTime-local)>.05){
              pendingSeek.current={position:local,play:resume.current.playing,cached:false};
              target.currentTime=local;
              if(!target.seeking)completeSeek(target);
            }else{mediaReady.current=true;if(resume.current.playing)void target.play().catch(()=>{});else target.pause()}
          }setCurrentTime(target.currentTime+qualityOffset.current);qualityApplying.current=false;syncBuffered(target)}}
          onSeeked={event=>completeSeek(event.currentTarget)} onSeeking={event=>{setCurrentTime(event.currentTarget.currentTime+qualityOffset.current);syncBuffered(event.currentTarget)}} onDurationChange={event=>{setDuration(qualitySession.current||previewSession.current?(video.duration_ms||qualitySession.current?.duration_ms||0)/1000:event.currentTarget.duration||duration);syncBuffered(event.currentTarget)}} onProgress={event=>{
            const target=event.currentTarget;syncBuffered(target);
            const end=target.buffered.length?target.buffered.end(target.buffered.length-1):0;
            if(end!==bufferEnd.current){bufferEnd.current=end;window.clearTimeout(stallTimer.current);stallTimer.current=undefined;if(target.readyState<3)armStall()}
          }}
          onEmptied={()=>{setPipReady(false);setBufferedRanges([])}} onLoadStart={()=>{setPipReady(false);setBufferedRanges([]);setPlayerStatus(fallback?"fallback":"loading")}} onCanPlay={event=>{syncBuffered(event.currentTarget);if(!event.currentTarget.seeking){stopTimers();setPlayerStatus("ready")}}} onPlay={()=>setPlaying(true)} onPlaying={()=>{stopTimers();setPlaying(true);setPlayerStatus("ready");setMessage("")}}
          onStalled={()=>{if(playerStatus!=="error"&&!element.current?.paused)armStall()}}
          onWaiting={event=>{syncBuffered(event.currentTarget);if(playerStatus==="error")return;
            armStall();
            if(bufferTimer.current===undefined)bufferTimer.current=window.setTimeout(()=>{
              bufferTimer.current=undefined;
              const target=element.current;
              if(target&&(target.seeking||(!target.paused&&target.readyState<3)))
                setPlayerStatus(pendingSeek.current?"seeking":target.buffered.length?"buffering":"loading");
            },pendingSeek.current?.cached?300:150);
          }}
          onTimeUpdate={event=>{setCurrentTime(event.currentTarget.currentTime+qualityOffset.current);if(!pendingSeek.current&&mediaReady.current&&!event.currentTarget.seeking&&event.currentTarget.currentTime>0){
            lastPosition.current=Math.round((event.currentTarget.currentTime+qualityOffset.current)*1000);
            if(Date.now()-lastSaved.current>10000)saveProgress(false)
          }}} onPause={()=>{setPlaying(false);saveProgress(false)}} onVolumeChange={event=>{setMuted(event.currentTarget.muted);setVolume(event.currentTarget.volume)}}
          onEnded={()=>{const session=qualitySession.current;const end=Math.max(session?.source_end_ms||0,((element.current?.currentTime||0)+qualityOffset.current)*1000);if(session&&session.duration_ms>0&&end<session.duration_ms-500){void switchQuality(session.quality,end/1000,true);return}setPlaying(false);saveProgress(true);const next=playbackCollectionId||playbackItems.length>1?collectionNext:related[0];if(preferences.autoplay&&next)onPlay(next,!!playbackCollectionId)}}
          onError={playbackError} />
        </div>
        <div className="player-gesture-surface" aria-hidden="true" onPointerDown={event=>{if(picture==='custom'){pictureDrag.current={x:event.clientX,y:event.clientY,pan};event.currentTarget.setPointerCapture(event.pointerId)}else beginPointer(event)}} onPointerMove={event=>{const drag=pictureDrag.current;if(drag){const rect=event.currentTarget.getBoundingClientRect();setPan({x:Math.max(-100,Math.min(100,drag.pan.x+(event.clientX-drag.x)/rect.width*100)),y:Math.max(-100,Math.min(100,drag.pan.y+(event.clientY-drag.y)/rect.height*100))})}else movePointer(event)}} onPointerUp={event=>{if(pictureDrag.current)pictureDrag.current=null;else endPointer(event)}} onPointerCancel={()=>{pictureDrag.current=null;cancelPointer()}}/>
        {locked&&<div className="player-lock-shield" onClick={()=>setUnlockVisible(true)}><button style={{opacity:unlockVisible?1:0,pointerEvents:unlockVisible?'auto':'none'}} onFocus={()=>setUnlockVisible(true)} className="player-unlock" aria-label="解锁播放器" onClick={event=>{event.stopPropagation();setLocked(false);showControls()}}><LockKeyhole/>解锁</button></div>}
        {qualityError&&<div className="player-quality-feedback" role="alert"><span>画质切换失败</span><button onClick={()=>void switchQuality(qualityRetry)}>重试</button></div>}
        {gesture&&<span className="player-gesture" role="status">{gesture}</span>}
        <div className="player-controls" inert={locked}>
          <button className="player-lock-toggle" aria-label="锁定播放器" onClick={()=>{cancelPointer();window.clearTimeout(tapTimer.current);setRateMenu(false);setOptions(null);setMarkersOpen(false);setDirectoryOpen(false);setInformationOpen(false);setUnlockVisible(true);setLocked(true)}}><LockKeyhole/></button><header><button className="player-back" aria-label="返回" onClick={onBack}><ArrowLeft/></button><strong title={displayTitle}>{displayTitle}</strong>{collectionDetail&&<button className={`player-directory-toggle ${directoryOpen?"active":""}`} aria-label="合集目录" aria-expanded={directoryOpen} onClick={()=>{setDirectoryOpen(value=>!value);setMarkersOpen(false);setRateMenu(false);setOptions(null);showControls(true)}}><ListPlus/></button>}<button type="button" className="player-information-trigger icon-button" aria-label="更多：视频与播放信息" onClick={()=>{showControls();setOptions(null);setRateMenu(false);setDirectoryOpen(false);setMarkersOpen(false);setInformationOpen(true)}}><MoreHorizontal/></button></header>
          <div className="player-center-controls">{playerStatus==="error"?<button className="player-center-status error" onClick={retryPlayback}><AlertCircle/><span>{route==='direct'?"直连播放失败":message||"视频播放失败"}</span><small>点击重试</small></button>:qualityBusy||playerStatus!=="ready"?<div className="player-center-status" role="status" aria-label="加载中"><RefreshCw className="spin"/><span>{qualityBusy?"正在准备画质":playerStatus==="buffering"?"正在缓冲":playerStatus==="seeking"?"正在跳转":playerStatus==="connecting"?"正在连接直链":"等待媒体响应"}</span><small>{qualityBusy?"等待画质准备完成":`缓冲 ${playbackBufferPercent(currentTime,duration,bufferedRanges)}%`}</small></div>:null}</div>
          <footer><div className="player-progress-wrap"><span className="player-progress-buffer" aria-hidden="true">{bufferedRanges.map((range,index)=><i key={`${range.start}-${range.end}-${index}`} style={{left:`${duration?range.start/duration*100:0}%`,width:`${duration?(range.end-range.start)/duration*100:0}%`}}/>)}</span><input className="player-progress" aria-label="播放进度" type="range" min={0} max={Math.max(duration,1)} step="0.1" value={Math.min(scrubTime??currentTime,Math.max(duration,1))}
          onPointerDown={event=>{scrubbing.current=true;event.currentTarget.setPointerCapture(event.pointerId)}}
          onPointerUp={event=>{if(scrubbing.current){scrubbing.current=false;setScrubTime(null);seekTo(Number(event.currentTarget.value))}}}
          onPointerCancel={()=>{scrubbing.current=false;setScrubTime(null)}}
          onChange={event=>{const next=Number(event.target.value);if(scrubbing.current)setScrubTime(next);else seekTo(next)}} style={{"--player-progress":`${duration?currentTime/duration*100:0}%`} as CSSProperties}/>{markers.map(marker=><button type="button" className="player-marker-dot" aria-label={`跳转到 ${marker.title||formatTime(marker.position_ms)}`} title={marker.title||formatTime(marker.position_ms)} style={{left:`${duration?Math.min(100,marker.position_ms/(duration*1000)*100):0}%`}} key={marker.id} onClick={()=>jumpMarker(marker)}/>)}</div><div className="player-control-row"><button aria-label={playing?"暂停":"播放"} onClick={togglePlayback}>{playing?<Pause fill="currentColor"/>:<Play fill="currentColor"/>}</button>{(playbackCollectionId||playbackItems.length>1)&&<button aria-label="下一集" disabled={!collectionNext} onClick={()=>{if(collectionNext)onPlay(collectionNext,!!playbackCollectionId)}}><SkipForward/></button>}<span className="player-time">{formatTime(currentTime*1000)} / {formatTime(duration*1000)}</span><label className="player-volume"><button aria-label={muted?"取消静音":"静音"} onClick={()=>{if(element.current){element.current.muted=!muted;setMuted(!muted)}}}>{muted||volume===0?<VolumeX/>:<Volume2/>}</button><input aria-label="音量" type="range" min={0} max={1} step={.05} value={muted?0:volume} onChange={event=>{const value=Number(event.target.value);if(element.current){element.current.volume=value;element.current.muted=value===0}setVolume(value);setMuted(value===0)}}/></label><span className="player-spacer"/><button className={`player-desktop-control ${markersOpen?"active":""}`} aria-label="视频时间点" aria-expanded={markersOpen} onClick={()=>{setMarkersOpen(value=>!value);setDirectoryOpen(false);setRateMenu(false);setOptions(null);showControls(true)}}><Clock3/></button><div className="player-rate"><button aria-label="播放速度" aria-haspopup="menu" aria-expanded={rateMenu} onClick={()=>{setOptions(null);setRateMenu(!rateMenu)}}>{rate}×</button></div><button className="player-desktop-control" aria-label="画质" aria-expanded={options==='quality'} onClick={()=>{setOptions(options==='quality'?null:'quality');setRateMenu(false);showControls(true)}}>{quality==='original'?'原画':quality.toUpperCase()}</button><button className="player-desktop-control" aria-label="画面设置" aria-expanded={options==='picture'} onClick={()=>{setRateMenu(false);setOptions(options==='picture'?null:'picture')}}><SlidersHorizontal/></button>{document.pictureInPictureEnabled&&<button className="player-pip player-desktop-control" aria-label="画中画" disabled={!pipReady} title={pipReady?"画中画":"视频加载后可用"} onClick={()=>void togglePictureInPicture()}><PictureInPicture/></button>}<button className="player-route player-desktop-control" aria-label="播放线路" aria-haspopup="menu" aria-expanded={options==='route'} onClick={()=>{setRateMenu(false);setOptions(options==='route'?null:'route')}}>{quality!=='original'?'转码':actualRoute==='direct'?'直连':'中转'}</button><button className="player-more-toggle" aria-label="更多播放设置" aria-expanded={options==='more'} onClick={()=>{setRateMenu(false);setMarkersOpen(false);setDirectoryOpen(false);setOptions(options==='more'?null:'more')}}><MoreHorizontal/></button><button aria-label="全屏" onClick={()=>void toggleFullscreen()}><Maximize/></button></div></footer>
        </div>
        {(rateMenu||options)&&<section className={`player-options ${options==='more'?'player-more-options':''}`} role="dialog" aria-label={rateMenu?'播放速度':options==='route'?'播放线路':options==='quality'?'画质':options==='more'?'更多播放设置':'画面设置'} onKeyDown={event=>{event.stopPropagation();if(event.key==='Escape'){event.preventDefault();setRateMenu(false);setOptions(null)}else if(event.key==='Tab'){const items=Array.from(event.currentTarget.querySelectorAll<HTMLElement>('button:not([disabled]),input:not([disabled])'));const first=items[0],last=items[items.length-1];if(event.shiftKey&&document.activeElement===first){event.preventDefault();last?.focus()}else if(!event.shiftKey&&document.activeElement===last){event.preventDefault();first?.focus()}}else if(['ArrowDown','ArrowUp','Home','End'].includes(event.key)&&!(event.target as HTMLElement).matches('input')){event.preventDefault();const buttons=Array.from(event.currentTarget.querySelectorAll<HTMLElement>('[role=menuitemradio],.player-settings-list button'));const index=buttons.indexOf(document.activeElement as HTMLElement);buttons[event.key==='Home'?0:event.key==='End'?buttons.length-1:(index+(event.key==='ArrowDown'?1:-1)+buttons.length)%buttons.length]?.focus()}}}>
          <header><strong>{rateMenu?'播放速度':options==='route'?'播放线路':options==='quality'?'画质':options==='more'?'更多播放设置':'画面设置'}</strong><button aria-label="关闭播放设置" onClick={()=>{setRateMenu(false);setOptions(null)}}><X/></button></header>
          <div className="player-options-body" key={options||'rate'}>
          {!rateMenu&&options!=='more'&&<button className="player-settings-back" onClick={()=>setOptions('more')}><ArrowLeft/>全部播放设置</button>}
          {options==='more'&&<div className="player-settings-list">
            <button aria-label="画质" onClick={()=>setOptions('quality')}><span>画质</span><small>{quality==='original'?'原画':quality.toUpperCase()}</small><ChevronRight/></button>
            <button aria-label="播放线路" onClick={()=>setOptions('route')}><span>播放线路</span><small>{quality!=='original'?'转码':actualRoute==='direct'?'直连':'服务端中转'}</small><ChevronRight/></button>
            <button aria-label="画面设置" onClick={()=>setOptions('picture')}><span>画面设置</span><small>{({contain:'原始比例',fill:'拉伸',cover:'铺满',custom:'自定义'} as const)[picture]}</small><ChevronRight/></button>
            <button aria-label="视频时间点" onClick={()=>{setOptions(null);setMarkersOpen(true);showControls(true)}}><span>视频时间点</span><small>{markers.length} 个</small><ChevronRight/></button>
            {document.pictureInPictureEnabled&&<button aria-label="画中画" disabled={!pipReady} title={pipReady?"画中画":"视频加载后可用"} onClick={()=>{setOptions(null);void togglePictureInPicture()}}><span>画中画</span><PictureInPicture/></button>}
          </div>}
          {rateMenu&&<div role="menu">{[.5,.75,1,1.25,1.5,2].map(value=><button role="menuitemradio" aria-checked={rate===value} key={value} onClick={()=>{if(element.current)element.current.playbackRate=value;resume.current.rate=value;setRate(value);setRateMenu(false)}}>{value}×</button>)}</div>}
          {options==='route'&&<><div role="menu">{(['direct','proxy'] as const).map(value=><button role="menuitemradio" aria-checked={route===value} key={value} onClick={()=>chooseRoute(value)}>{value==='direct'?'直连':'服务端中转'}</button>)}</div></>}
          {options==='quality'&&<><div role="menu">{qualities.map(item=><button key={item.id} role="menuitemradio" aria-checked={quality===item.id} onClick={()=>{void switchQuality(item.id);setOptions(null)}}>{item.label}</button>)}</div></>}{options==='picture'&&<><button type="button" aria-label="顺时针旋转 90°" onClick={()=>setRotation(value=>(value+90)%360)}>顺时针旋转 90° · 当前 {rotation}°</button><div role="menu">{([['contain','原始比例'],['fill','拉伸'],['cover','铺满'],['custom','自定义']] as const).map(([value,label])=><button key={value} role="menuitemradio" aria-checked={picture===value} onClick={()=>setPicture(value)}>{label}</button>)}</div>{picture==='custom'&&<>{[['缩放',zoom,.5,3,.05],['水平位置',pan.x,-100,100,1],['垂直位置',pan.y,-100,100,1]].map(([label,value,min,max,step],index)=><label key={label}>{label} · {index===0?`${Math.round(Number(value)*100)}%`:value}<input aria-label={String(label)} type="range" min={min} max={max} step={step} value={value} onChange={event=>{const n=Number(event.target.value);if(index===0)setZoom(n);else setPan(old=>({...old,[index===1?'x':'y']:n}))}}/></label>)}<small>可拖动画面调整位置</small></>}<button type="button" onClick={()=>{setRotation(0);setPicture('contain');setZoom(1);setPan({x:0,y:0})}}>重置画面</button><small>铺满会裁切边缘；原始比例保留完整画面。</small></>}
          </div>
        </section>}
        {markersOpen&&<section className="player-marker-drawer" aria-label="视频时间点"><header><div><strong><Clock3/>视频时间点</strong><small>当前 {formatTime(currentTime*1000)}</small></div><button aria-label="关闭时间点" onClick={()=>{setMarkersOpen(false);showControls()}}><X/></button></header><button className="player-marker-add" onClick={addMarker}><Plus/>标记当前位置</button><div className="player-marker-list">{markersLoading?<div className="player-marker-loading"><RefreshCw className="spin"/>正在读取时间点…</div>:markers.length?markers.map(marker=><article key={marker.id}><button className="marker-jump" onClick={()=>jumpMarker(marker)}><Play/><span><strong>{marker.title||formatTime(marker.position_ms)}</strong><small>{formatTime(marker.position_ms)}</small></span></button><button aria-label="编辑时间点" onClick={()=>renameMarker(marker)}><Pencil/></button><button className="danger-text" aria-label="删除时间点" onClick={()=>deleteMarker(marker)}><Trash2/></button></article>):<p className="player-marker-empty">暂无时间点</p>}</div>{markerError&&<div className="player-marker-error"><AlertCircle/><span>{markerError}</span><button onClick={()=>setMarkerError("")}><X/></button></div>}</section>}
        {directoryOpen&&collectionDetail&&<section className="player-directory-drawer" aria-label="合集目录"><header><div><strong><ListPlus/>{collectionDetail.name}</strong><small>{collectionDetail.videos.length} 部 · 当前第 {collectionIndex+1} 部</small></div><button aria-label="关闭合集目录" onClick={()=>{setDirectoryOpen(false);showControls()}}><X/></button></header><div className="player-directory-tree">{directoryNodes(collectionDetail.items)}</div></section>}
        {masked && <button className="unmask-player" onClick={() => setMasked(false)}><Eye />显示画面</button>}
      </div>
      {playerStatus==='error'&&route==='direct'&&<div className="direct-playback-error" role="alert"><p>直连播放失败，可重试或手动切换播放线路。</p><details><summary>查看错误详情</summary><p>{message}</p></details><button className="secondary" onClick={retryPlayback}>重试直连</button><button className="secondary" onClick={()=>chooseRoute('proxy')}>切换服务端中转</button></div>}
      <div className="player-details">{collectionError&&<p role="alert">合集目录加载失败：{collectionError}<button className="secondary" onClick={()=>setCollectionRevision(n=>n+1)}>重试读取合集</button></p>}<div className="player-details-header">
      <div className="player-title"><p className="eyebrow">{video.catalog_code || sourceLabel(video)}</p><h1>{displayTitle}</h1>
        {/* 标题下方的元信息行，按原型 player() 的 .sub：
            风格依次为「来源/标签 · 分辨率 · 时长 · 日期」。
            原型写的是演示值（自然 · 4K · 42:18 · 2026-10-03），这里全部取真实字段；
            缺字段就不占位，避免出现「· ·」这种空片段。 */}
        <p className="sub">{[videoTagNames(video.tags)[0],video.width?`${video.width>=3800?"4K":video.width>=1900?"1080P":"标清"}`:"",video.duration_ms?formatTime(video.duration_ms):"",video.release_date||video.modified_at||video.created_at?(video.release_date||new Date(video.modified_at||video.created_at||"").toLocaleDateString("zh-CN")):""].filter(Boolean).join(" · ")}</p>
        {displayTitle!==video.display_name&&video.title===video.display_name&&<small className="raw-media-name">{video.display_name}</small>}</div>
      <div className="player-actions">
        <button aria-label="喜欢" aria-pressed={liked} className={liked ? "action active" : "action"} onClick={() => toggleState("liked",!liked)}><ThumbsUp /><span>喜欢</span></button>
        <button aria-label="收藏" aria-pressed={saved} className={saved ? "action active" : "action"} onClick={() => toggleState("favorited",!saved)}><Bookmark /><span>收藏</span></button>
        <details className="player-more-actions"><summary aria-label="更多视频操作"><MoreHorizontal/></summary><div className="player-more-panel"><div className="owner"><span className="library-avatar">{video.source_mode === "encrypted" ? <LockKeyhole /> : video.source_name.slice(0, 1)}</span><div><strong>{video.source_name}</strong><span>{sourceLabel(video)}</span></div></div>
        <button aria-label={video.collection_name||"加入合集"} className={video.collection_id?"action active":"action"} title={video.collection_name||"加入合集"} onClick={()=>setCollectionOpen(true)}><Boxes/><span>{video.collection_name||"加入合集"}</span></button>
        <VideoDownload video={video}/>
        <button aria-label="遮罩" className="action" onClick={() => setMasked(!masked)}>{masked ? <Eye /> : <EyeOff />}<span>遮罩</span></button>
        <button aria-label="设置封面" className="action" onClick={()=>{element.current?.pause();setCoverOpen(true)}}><ImageIcon/><span>设置封面</span></button>
        <button aria-label="编辑资料" className="action" onClick={onEdit}><Pencil /><span>编辑资料</span></button>
        <button aria-label="删除视频" className="action danger-action" disabled={deleting} onClick={deleteVideo}>{deleting?<RefreshCw className="spin"/>:<Trash2 />}<span>{deleting?"正在删除…":"删除视频"}</span></button>
        </div></details>
      </div>
      </div>
      {deleteError&&<div className="error player-delete-error"><AlertCircle/>{deleteError}<button onClick={()=>setDeleteError("")}>关闭</button></div>}
      <section className="description-card">
        {/* ≤720px：简介折叠为一行摘要；桌面端直接铺开，不使用 details 包裹。 */}
        {isMobile
          ? <details className="player-intro-fold">
              <summary>视频简介{!video.description&&<em>（尚未添加）</em>}</summary>
              <PlayerIntro video={video}/>
            </details>
          : <PlayerIntro video={video}/>}
      </section>
      <section className="ai-panel"><div className="ai-head"><span><Sparkles /></span><div><h2>视频内智能检索</h2></div></div>
        <form className="within-search" onSubmit={event => { event.preventDefault(); const input = event.currentTarget.elements.namedItem("within") as HTMLInputElement; if (input.value.trim()) window.dispatchEvent(new CustomEvent("imagefind-search", { detail: input.value.trim() })); }}><Search /><input name="within" placeholder="例如：红色衣服、字幕中的关键词、演员名字…"/><button>搜索</button></form>
      </section>
      </div>
    </div>
    <aside className={`related player-side-panel ${collectionDetail?"player-collection-directory":""}`}>
      <header className="player-side-head"><div><h2>{collectionDetail?collectionDetail.name:"接下来播放"}</h2><p>{collectionDetail?`合集选集 · ${collectionDetail.videos.length} 部`:"根据当前影片为你推荐"}</p></div><button className={`switch ${preferences.autoplay?"on":""}`} onClick={()=>onPreferences({autoplay:!preferences.autoplay})}>自动播放 <i /></button></header>
      {collectionDetail&&<section className="player-queue"><div className="player-directory-tree">{directoryNodes(collectionDetail.items)}</div></section>}
      <section className="player-recommendations"><div className="player-recommendations-title"><h3>{collectionDetail?"接下来播放":"相关推荐"}</h3><span>{related.length} 部影片</span></div><div className="player-recommendations-list">{related.map(item => {const title=mediaTitle(item);return <article key={item.id} role="button" tabIndex={0} aria-label={`播放 ${title}`} onClick={() => onPlay(item)} onKeyDown={event=>{if(event.key==="Enter"||event.key===" "){event.preventDefault();onPlay(item)}}}><div className="related-thumb"><Thumb src={item.thumbnail_url} title={title}/><span className="duration">{formatTime(item.duration_ms)}</span></div><div><h3>{title}</h3><p>{item.catalog_code || item.source_name}</p><p>{sourceLabel(item)}</p></div></article>})}</div></section>
    </aside></div>
    {coverOpen&&<CoverDialog video={video} timestampMs={Math.round(currentTime*1000)} onClose={()=>setCoverOpen(false)} onSaved={async()=>{const updated=await api<Video>(`/videos/${video.id}`);onState(video,{thumbnail_url:updated.thumbnail_url,cover_version:updated.cover_version});await onCollectionsChanged()}}/>}
    {collectionOpen&&<CollectionPickerDialog video={video} collections={collections} onClose={()=>setCollectionOpen(false)} onAssigned={async collection=>{onState(video,{collection_id:collection?.id,collection_name:collection?.name,series:collection?.name});await onCollectionsChanged()}}/>}
  </div>;
}

function CollectionPickerDialog({video,collections,onClose,onAssigned}:{video:Video;collections:CollectionItem[];onClose:()=>void;onAssigned:(collection:CollectionItem|null)=>void|Promise<void>}){
  const [name,setName]=useState("");const [busy,setBusy]=useState(false);const [error,setError]=useState("");const [collectionId,setCollectionId]=useState(video.collection_id||collections[0]?.id||"");const [parentId,setParentId]=useState(video.collection_parent_id||"");const [detail,setDetail]=useState<CollectionDetail|null>(null);const [loading,setLoading]=useState(false);
  useEffect(()=>{if(!collectionId){setDetail(null);return}let active=true;setLoading(true);api<CollectionDetail>(`/collections/${collectionId}?media_type=all`).then(value=>{if(active)setDetail(normalizeCollectionDetail(value))}).catch(reason=>{if(active)setError((reason as Error).message)}).finally(()=>{if(active)setLoading(false)});return()=>{active=false}},[collectionId]);
  async function assign(){
    const collection=collections.find(item=>item.id===collectionId);if(!collection)return;
    setBusy(true);setError("");try{await api(`/collections/${collection.id}/videos`,{method:"POST",body:JSON.stringify({video_ids:[video.id],parent_id:parentId||null})});await onAssigned(collection);toast(`已加入“${collection.name}”${parentId?"的指定分组":""}`);onClose()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function create(event:FormEvent){
    event.preventDefault();if(!name.trim())return;setBusy(true);setError("");try{const collection=await createCollection<CollectionItem>(name,[video.id]);await onAssigned(collection);toast(`已创建并加入“${collection.name}”`);onClose()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function remove(){
    if(!video.collection_id)return;setBusy(true);setError("");try{await api(`/collections/${video.collection_id}/videos/${video.id}`,{method:"DELETE"});await onAssigned(null);toast("已移出合集");onClose()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  return <ModalBackdrop className="modal-backdrop collection-picker-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget)onClose()}}><section className="dialog collection-picker" role="dialog" aria-modal="true" aria-label="加入合集"><header><div><h2>加入合集</h2></div><button className="icon-button" aria-label="关闭" onClick={onClose}><X/></button></header><p className="collection-picker-video">{video.title}</p>{collections.length?<div className="collection-picker-fields"><label>合集<Select value={collectionId} disabled={busy} onChange={event=>{setCollectionId(event.target.value);setParentId("")}}>{collections.map(collection=><option value={collection.id} key={collection.id}>{collection.name} · {collection.video_count} 部</option>)}</Select></label><label>章节或小节<Select value={parentId} disabled={busy||loading} onChange={event=>setParentId(event.target.value)}><option value="">合集根级（未分组）</option>{collectionGroups(detail?.items||[]).map(({item,depth})=><option key={item.id} value={item.id}>{"　".repeat(depth)}{item.name}</option>)}</Select></label>{loading&&<AsyncNotice compact label="正在读取合集目录…"/>}<button className="primary collection-picker-assign" disabled={busy||loading||!collectionId} onClick={assign}><Boxes/>加入所选位置</button></div>:<div className="empty compact"><Boxes/><p>还没有合集，可以在下方直接创建。</p></div>}<form className="collection-picker-create" onSubmit={create}><label>新建合集<input maxLength={200} value={name} onChange={event=>setName(event.target.value)} placeholder="输入合集名称"/></label><button className="primary" disabled={busy||!name.trim()}><Plus/>创建并加入</button></form>{video.collection_id&&<button className="danger-text collection-picker-remove" disabled={busy} onClick={remove}><X/>从“{video.collection_name||video.series}”移出</button>}{error&&<div className="error"><AlertCircle/>{error}</div>}</section></ModalBackdrop>
}

function DirectoryPicker({sourceId,value,onChange}:{sourceId:string;value:string;onChange:(value:string)=>void}){
  const [directories,setDirectories]=useState<FileItem[]>([]);const [loading,setLoading]=useState(false);const [manual,setManual]=useState(false);const [error,setError]=useState("");
  const load=useCallback(async()=>{if(!sourceId)return;setLoading(true);setError("");try{const rows=await api<FileItem[]>(`/files?source_id=${encodeURIComponent(sourceId)}&path=${encodeURIComponent(value)}`);setDirectories(rows.filter(item=>item.is_dir));}catch(reason){setDirectories([]);setError((reason as Error).message)}finally{setLoading(false)}},[sourceId,value]);
  useEffect(()=>{load()},[load]);
  const crumbs=value.split("/").filter(Boolean);
  async function mkdir(){const name=await appPrompt("新建目录","","目录名称");if(!name?.trim())return;await api("/files/directories",{method:"POST",body:JSON.stringify({source_id:sourceId,path:[value,name.trim()].filter(Boolean).join("/")})});await load();}
  return <div className="directory-picker"><header><strong>保存到目录</strong><div><button type="button" onClick={()=>setManual(!manual)}>{manual?"浏览目录":"手动输入"}</button><button type="button" onClick={mkdir}><FolderPlus/>新建</button></div></header>
    {manual?<input value={value} onChange={event=>onChange(event.target.value)} placeholder="例如：待整理/2026"/>:<><p className="picker-crumbs"><button type="button" onClick={()=>onChange("")}>根目录</button>{crumbs.map((part,index)=><span key={`${part}-${index}`}><ChevronRight/><button type="button" onClick={()=>onChange(crumbs.slice(0,index+1).join("/"))}>{part}</button></span>)}</p><div className="directory-list">{value&&<button type="button" onClick={()=>onChange(crumbs.slice(0,-1).join("/"))}><ArrowLeft/><span>上一级</span></button>}{directories.map(directory=><button type="button" key={directory.key} onClick={()=>onChange(directory.key)}><Folder/><span>{directory.name}</span><ChevronRight/></button>)}{loading&&<p><RefreshCw className="spin"/>读取目录…</p>}{!loading&&!directories.length&&<p>当前目录没有子目录</p>}</div></>}
    {error&&<div className="error"><AlertCircle/>{error}</div>}<small>当前选择：/{value||""}</small>
  </div>;
}

function UploadDialog({ open, sources, groups, collections, preferences, onPreferences, onClose, onEnqueue, onCollectionsChanged }: { open:boolean;sources: Source[];groups:TagGroup[];collections:CollectionItem[];preferences:Preferences;onPreferences:(value:Partial<Preferences>)=>void;onClose:()=>void;onEnqueue:(files:File[],options:EnqueueOptions)=>Promise<number>;onCollectionsChanged:()=>Promise<void> }) {
  const [uploadOrigin,setUploadOrigin]=useState<"browser"|"server">("browser");
  const writable = sources.filter(source => source.config.writable || source.config.driver === "alist" || source.config.storage_backend === "openlist_native");
  const [sourceId, setSourceId] = useState(writable[0]?.id || "");
  const [path, setPath] = useState(preferences.upload_paths[writable[0]?.id] || "");
  const [conflict,setConflict]=useState<"rename"|"replace"|"skip">("rename");
  const [files, setFiles] = useState<File[]>([]);
  const [fileTitles,setFileTitles]=useState<Record<string,string>>({});
  const [collectionId,setCollectionId]=useState("");
  const [collectionParentId,setCollectionParentId]=useState("");const [collectionDetail,setCollectionDetail]=useState<CollectionDetail|null>(null);
  const [tagIds,setTagIds]=useState<string[]>([]);
  const [progress, setProgress] = useState<Record<string, number>>({});
  const [fileErrors, setFileErrors] = useState<Record<string,string>>({});
  const [status, setStatus] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");

  const fileKey=(file:File)=>`${file.webkitRelativePath||file.name}:${file.size}:${file.lastModified}`;
  useEffect(()=>{if(!sourceId&&writable[0]){setSourceId(writable[0].id);setPath(preferences.upload_paths[writable[0].id]||"")}},[preferences.upload_paths,sourceId,writable]);
  useEffect(()=>{if(!collectionId){setCollectionDetail(null);setCollectionParentId("");return}let active=true;api<CollectionDetail>(`/collections/${collectionId}?media_type=all`).then(value=>{if(active)setCollectionDetail(normalizeCollectionDetail(value))}).catch(reason=>{if(active)setError((reason as Error).message)});return()=>{active=false}},[collectionId]);
  function toggleTag(group:TagGroup,tagId:string){setTagIds(current=>{if(current.includes(tagId))return current.filter(id=>id!==tagId);const withoutSingle=group.selection_mode==="single"?current.filter(id=>!group.tags.some(tag=>tag.id===id)):current;return [...withoutSingle,tagId]})}
  async function quickCollection(){const name=await appPrompt("新建合集","","输入合集名称，本批上传的媒体会自动加入");if(!name?.trim())return;try{const value=await api<CollectionItem>("/collections",{method:"POST",body:JSON.stringify({name:name.trim()})});await onCollectionsChanged();setCollectionId(value.id);setCollectionParentId("")}catch(reason){setError((reason as Error).message)}}
  function addFiles(selected:FileList|null){
    if(!selected)return;
    const picked=Array.from(selected);
    const additions=picked.filter(isSupportedMediaFile);
    if(additions.length!==picked.length)setStatus(`已跳过 ${picked.length-additions.length} 个不支持的文件；选择了 ${additions.length} 个媒体文件。`);
    setFileTitles(current=>{
      const next={...current};
      for(const file of additions){
        const key=fileKey(file);if(key in next)continue;
        next[key]="";
      }
      return next;
    });
    setFiles(current=>{
      const known=new Set(current.map(fileKey));
      return [...current,...additions.filter(file=>!known.has(fileKey(file)))];
    });
  }
  // 「开始上传」只把整批文件交给应用级队列：任务立刻出现在上传中心，关闭弹窗或切换
  // 页面都不会打断；真正的调度与暂停/继续由队列负责。
  async function start() {
    if (!sourceId || !files.length) return;
    setBusy(true); setError("");
    try {
      const added = await onEnqueue(files, {
        sourceId,
        relativePath: path,
        conflict,
        title: file => fileTitles[fileKey(file)] || "",
        collectionId,
        collectionParentId,
        tagIds,
      });
      await onPreferences({upload_paths:{...preferences.upload_paths,[sourceId]:path}});
      const target=writable.find(source=>source.id===sourceId);
      toast(added
        ? `已把 ${added} 个文件加入上传队列，可在上传中心查看`
        : "所选文件已经在上传队列里，未重复添加");
      setFiles([]);setFileTitles({});setProgress({});setFileErrors({});setStatus("");
      void target;
      setTimeout(onClose,500);
    } catch (reason) { setError((reason as Error).message); } finally { setBusy(false); }
  }
  if(!open)return null;
  return <ModalBackdrop className="modal-backdrop"><section className="dialog upload-dialog"><header><div><h2>把新的影像带进来</h2></div><button className="icon-button" aria-label={busy?"关闭弹窗并在后台继续":"关闭"} onClick={onClose}><X /></button></header>
    {!writable.length ? <div className="empty compact"><AlertCircle /><h3>没有可写入的媒体库</h3><p>请先添加 AList，或在资料库中为本地目录启用写入。</p></div> : <>
      <div className="resource-profile upload-origin-options" role="group" aria-label="上传来源"><button type="button" className={uploadOrigin==="browser"?"active":""} onClick={()=>setUploadOrigin("browser")}>本机文件</button><button type="button" className={uploadOrigin==="server"?"active":""} onClick={()=>setUploadOrigin("server")}>服务端路径</button></div>
      {uploadOrigin==="server"?<ServerDirectoryUpload sources={writable} onQueued={()=>{void onCollectionsChanged()}}/>:<>
      <label className="drop-zone" onDragOver={event=>event.preventDefault()} onDrop={event=>{event.preventDefault();addFiles(event.dataTransfer.files)}}><Upload /><strong>拖拽图片或视频到这里，或选择文件</strong><span>支持大文件分块续传，单文件最大 100 GB</span><span className="secondary upload-file-action"><Folder/>选择文件</span><input type="file" multiple accept={MEDIA_UPLOAD_ACCEPT} onChange={event=>{addFiles(event.target.files);event.currentTarget.value=""}}/></label>
      <label className="secondary upload-folder-action"><FolderPlus/>选择文件夹<input type="file" multiple ref={node=>{node?.setAttribute("webkitdirectory","")}} onChange={event=>{addFiles(event.target.files);event.currentTarget.value=""}}/><small>上传目录内的视频，保留子目录结构（不包含空目录）</small></label>
      {!!files.length && <div className="selected-files">{files.map(file => {const key=fileKey(file);return <div className={fileErrors[key]?"failed":""} key={key}><Film /><span><strong>{file.webkitRelativePath||file.name}</strong><label className="upload-title-field"><span>视频标题（可选）</span><input maxLength={500} disabled={busy} value={fileTitles[key]||""} onChange={event=>setFileTitles(current=>({...current,[key]:event.target.value}))} placeholder="留空则使用文件名"/></label><small>{fileErrors[key]||formatSize(file.size)}</small><i><b style={{width:`${(progress[key] || 0) * 100}%`}} /></i></span><button type="button" aria-label={`移除 ${file.name}`} disabled={busy} onClick={()=>{setFiles(current=>current.filter(item=>fileKey(item)!==key));setFileTitles(current=>{const next={...current};delete next[key];return next})}}><X/></button></div>})}</div>}
      <div className="upload-destination"><label>目标媒体库<Select value={sourceId} onChange={e => {setSourceId(e.target.value);setPath(preferences.upload_paths[e.target.value]||"")}}>{writable.map(source => <option value={source.id} key={source.id}>{source.name} · {sourceLabel(source)}</option>)}</Select></label></div>
<details className="upload-advanced"><summary><Settings/>高级选项：目录、同名文件与分类</summary><div className="form-row"><label>同名文件<Select value={conflict} onChange={event=>setConflict(event.target.value as typeof conflict)}><option value="rename">自动重命名</option><option value="replace">替换原文件</option><option value="skip">跳过</option></Select></label></div>
      <DirectoryPicker sourceId={sourceId} value={path} onChange={setPath}/>
      <section className="upload-batch-metadata"><header><div><strong>本批分类与合集</strong><small>应用到本次上传的视频</small></div><button type="button" onClick={quickCollection}><Plus/>新建合集</button></header><div className="upload-collection-fields"><label>加入合集<Select value={collectionId} disabled={busy} onChange={event=>{setCollectionId(event.target.value);setCollectionParentId("")}}><option value="">不加入合集</option>{collections.map(collection=><option key={collection.id} value={collection.id}>{collection.name}</option>)}</Select></label>{collectionId&&<label>章节或小节<Select value={collectionParentId} disabled={busy||!collectionDetail} onChange={event=>setCollectionParentId(event.target.value)}><option value="">合集根级（未分组）</option>{collectionGroups(collectionDetail?.items||[]).map(({item,depth})=><option key={item.id} value={item.id}>{"　".repeat(depth)}{item.name}</option>)}</Select></label>}</div>{groups.some(group=>group.tags.length>0)&&<div className="upload-tag-groups">{groups.filter(group=>group.tags.length>0).map(group=><fieldset key={group.id}><legend>{group.name}<small>{group.selection_mode==="single"?"单选":"多选"}</small></legend><div>{group.tags.map(tag=><button type="button" disabled={busy} aria-pressed={tagIds.includes(tag.id)} className={tagIds.includes(tag.id)?"active":""} key={tag.id} onClick={()=>toggleTag(group,tag.id)}>{tagIds.includes(tag.id)&&<CheckCircle2/>}{tag.name}</button>)}</div></fieldset>)}</div>}</section>
</details>
      {status && <p className="status-line"><Activity />{status}</p>}{error && <div className="error"><AlertCircle />{error}</div>}
      <footer><button className="secondary" onClick={onClose}>{busy?"后台继续":"取消"}</button><button className="primary" disabled={busy || !files.length} onClick={start}>{busy ? <RefreshCw className="spin" /> : <Upload />}{busy?"正在后台上传":"开始上传"}</button></footer>
    </>}
    </>}
  </section></ModalBackdrop>;
}

function MetadataDialog({ video, groups, seriesOptions, onClose, onSaved }: { video: Video; groups:TagGroup[];seriesOptions:string[]; onClose: () => void; onSaved: () => void }) {
  const [form, setForm] = useState({ title: video.title, catalog_code: video.catalog_code || "", studio: video.studio || "", series: video.series || "", release_date: video.release_date || "", description: video.description || "", actors: video.actors.join(", ") });
  const [tagIds,setTagIds]=useState(video.tag_items.map(tag=>tag.id));const [suggestions,setSuggestions]=useState<Suggestion[]>([]);const [analyzing,setAnalyzing]=useState(false);
  const [error, setError] = useState(""); const [busy, setBusy] = useState(false);
  const loadSuggestions=useCallback(()=>api<Suggestion[]>(`/videos/${video.id}/tag-suggestions`).then(setSuggestions).catch(()=>{}),[video.id]);
  useEffect(()=>{loadSuggestions()},[loadSuggestions]);
  async function save(event: FormEvent) {
    event.preventDefault(); setBusy(true); setError("");
    try {
      await api(`/videos/${video.id}/metadata`, { method: "PATCH", body: JSON.stringify({ ...form, actors: form.actors.split(/[,，]/).map(x => x.trim()).filter(Boolean), tag_ids:tagIds }) });
      onSaved(); onClose();
    } catch (reason) { setError((reason as Error).message); } finally { setBusy(false); }
  }
  function selectTag(group:TagGroup,tagId:string,checked:boolean){setTagIds(current=>group.selection_mode==="single"?[...current.filter(id=>!group.tags.some(tag=>tag.id===id)),...(checked?[tagId]:[])]:checked?[...new Set([...current,tagId])]:current.filter(id=>id!==tagId))}
  async function decide(suggestion:Suggestion,action:"accept"|"reject",replace=false){try{await api("/tag-suggestions/decide",{method:"POST",body:JSON.stringify({suggestion_ids:[suggestion.id],action,replace_single:replace})});if(action==="accept")selectTag(groups.find(group=>group.id===suggestion.group_id)!,suggestion.tag_id,true);loadSuggestions();}catch(reason){if((reason as Error).message.includes("确认替换")&&await appConfirm("替换单选标签","该单选组已有标签，继续后会替换现有标签。"))return decide(suggestion,action,true);setError((reason as Error).message)}}
  async function analyze(){setAnalyzing(true);setError("");try{await api("/tag-suggestions/analyze",{method:"POST",body:JSON.stringify({video_ids:[video.id],force:true})});setError("分析任务已创建，完成后重新打开或刷新候选。")}catch(reason){setError((reason as Error).message)}finally{setAnalyzing(false)}}
  return <ModalBackdrop className="modal-backdrop"><form className="dialog metadata-dialog" onSubmit={save}><header><div><p className="eyebrow">影片资料</p><h2>编辑影片资料</h2></div><button type="button" className="icon-button" onClick={onClose}><X /></button></header>
    <label>显示标题<input value={form.title} onChange={e => setForm({...form,title:e.target.value})}/></label>
    <div className="form-row"><label>番号<input value={form.catalog_code} onChange={e => setForm({...form,catalog_code:e.target.value})} placeholder="例如 ABC-123"/></label><label>发行日期<input type="date" value={form.release_date} onChange={e => setForm({...form,release_date:e.target.value})}/></label></div>
    <div className="form-row"><label>片商<input value={form.studio} onChange={e => setForm({...form,studio:e.target.value})}/></label><label>合集<input list="series-suggestions" value={form.series} onChange={e => setForm({...form,series:e.target.value})}/><datalist id="series-suggestions">{seriesOptions.map(name=><option key={name} value={name}/>)}</datalist></label></div>
    <label>演员（逗号分隔）<input value={form.actors} onChange={e => setForm({...form,actors:e.target.value})}/></label>
    <div className="metadata-tags"><header><strong>分类与标签</strong><button type="button" onClick={analyze} disabled={analyzing}><Sparkles/>{analyzing?"创建任务…":"重新 AI 分析"}</button></header>{groups.map(group=><fieldset key={group.id}><legend>{group.name}<small>{group.selection_mode==="single"?"单选":"多选"}</small></legend><div>{group.selection_mode==="single"&&<label><input type="radio" name={`tag-${group.id}`} checked={!group.tags.some(tag=>tagIds.includes(tag.id))} onChange={()=>setTagIds(current=>current.filter(id=>!group.tags.some(tag=>tag.id===id)))}/>未选择</label>}{group.tags.map(tag=><label key={tag.id}><input type={group.selection_mode==="single"?"radio":"checkbox"} name={`tag-${group.id}`} checked={tagIds.includes(tag.id)} onChange={event=>selectTag(group,tag.id,event.target.checked)}/>{tag.name}</label>)}</div></fieldset>)}</div>
    {!!suggestions.length&&<div className="suggestions"><header><Sparkles/><strong>AI 标签建议</strong></header>{suggestions.map(item=><article key={item.id}><div><b>{item.group_name} / {item.tag_name}</b><span>匹配分 {item.confidence.toFixed(3)}</span>{item.evidence[0]?.thumbnail_url&&<img src={appMediaUrl(item.evidence[0].thumbnail_url)} alt="AI 建议证据画面"/>}</div><button type="button" onClick={()=>decide(item,"reject")}>拒绝</button><button type="button" className="primary" onClick={()=>decide(item,"accept")}>接受</button></article>)}</div>}
    <label>简介<textarea value={form.description} onChange={e => setForm({...form,description:e.target.value})}/></label>
    <p className="muted tiny">编辑资料不会重命名或移动源文件。</p>{error && <div className="error"><AlertCircle />{error}</div>}
    <footer><button type="button" className="secondary" onClick={onClose}>取消</button><button className="primary" disabled={busy}>{busy ? <RefreshCw className="spin"/> : <Pencil/>}保存</button></footer>
  </form></ModalBackdrop>;
}

function TagsPage({groups,videos,reload,onVideosChanged,onBrowse}:{groups:TagGroup[];videos:Video[];reload:()=>void;onVideosChanged:()=>void;onBrowse:(tagId:string)=>void}){
  const [editing,setEditing]=useState<{tag?:Tag;groupId:string;examples?:boolean}|null>(null);const [suggestions,setSuggestions]=useState<Suggestion[]>([]);const [selected,setSelected]=useState<string[]>([]);const [bulkTag,setBulkTag]=useState("");const [error,setError]=useState("");
  const loadSuggestions=useCallback(()=>api<Suggestion[]>("/tag-suggestions?status=pending&limit=200").then(setSuggestions).catch(reason=>setError((reason as Error).message)),[]);
  useEffect(()=>{loadSuggestions()},[loadSuggestions]);
  async function addGroup(){const name=await appPrompt("新建分类组","","例如：场景、类型、服装");if(!name?.trim())return;await api("/tag-groups",{method:"POST",body:JSON.stringify({name:name.trim(),selection_mode:"multi"})});reload()}
  async function editGroup(group:TagGroup){const name=await appPrompt("修改分类组",group.name);if(!name?.trim())return;await api(`/tag-groups/${group.id}`,{method:"PATCH",body:JSON.stringify({name:name.trim()})});reload()}
  async function toggleMode(group:TagGroup){try{await api(`/tag-groups/${group.id}`,{method:"PATCH",body:JSON.stringify({selection_mode:group.selection_mode==="single"?"multi":"single"})});reload()}catch(reason){setError((reason as Error).message)}}
  async function removeGroup(group:TagGroup){if(!await appConfirm(`删除分类组“${group.name}”`,"只允许删除不含标签的分类组。",true))return;try{await api(`/tag-groups/${group.id}`,{method:"DELETE"});reload()}catch(reason){setError((reason as Error).message)}}
  async function removeTag(tag:Tag){if(!await appConfirm(`删除标签“${tag.name}”`,"影片与该标签的关联也会移除。",true))return;await api(`/tags/${tag.id}`,{method:"DELETE"});setEditing(null);reload();onVideosChanged()}
  async function mergeTag(tag:Tag,group:TagGroup){const targetName=await appPrompt("合并标签","",`请输入“${group.name}”中的目标标签名称`);if(!targetName)return;const target=group.tags.find(item=>item.name===targetName&&item.id!==tag.id);if(!target)return setError("未找到同组目标标签");await api(`/tags/${target.id}/merge`,{method:"POST",body:JSON.stringify({source_ids:[tag.id]})});setEditing(null);reload();onVideosChanged()}
  async function decide(ids:string[],action:"accept"|"reject",replace_single=false){try{await api("/tag-suggestions/decide",{method:"POST",body:JSON.stringify({suggestion_ids:ids,action,replace_single})});loadSuggestions();onVideosChanged()}catch(reason){if((reason as Error).message.includes("确认替换")&&await appConfirm("替换单选标签","部分单选组已有标签，继续后将替换。"))return decide(ids,action,true);setError((reason as Error).message)}}
  async function bulk(action:"add"|"remove"|"replace"){if(!selected.length||!bulkTag)return;await api("/videos/tags/bulk",{method:"POST",body:JSON.stringify({video_ids:selected,tag_ids:[bulkTag],action})});onVideosChanged();setSelected([])}
  async function analyzeAll(){if(!videos.length)return;await api("/tag-suggestions/analyze",{method:"POST",body:JSON.stringify({video_ids:videos.map(video=>video.id),force:false})});setError("已创建全库标签分析任务，可在通知中心查看进度")}
  const browsable=groups.filter(group=>group.tags.length>0);
  return <div className="page tags-page"><PageHead title={PAGE_HEAD.tags.title} subtitle={PAGE_HEAD.tags.subtitle} back actions={<button className="primary" disabled={!groups.length} onClick={()=>setEditing({groupId:groups[0]?.id||""})}><Plus/>{PAGE_ACTIONS.newTag}</button>}/>{error&&<div className="error banner"><AlertCircle/>{error}</div>}
    {/* 分类浏览：原型（app.js L112）的第一个区块是三张**带封面的图块**，标题与视频数压
        在封面左下、箭头压右下。正式版用真实标签组当分类、封面取该组任意视频的缩略图，
        点击进入资料库并按该分类过滤 —— 原型的固定演示分类（自然/旅行/城市）不迁移。 */}
    {browsable.length>0&&<><div className="section-head"><h2>{SECTIONS.categoryBrowse.title}</h2></div>
      <div className="collection-grid">{browsable.flatMap(group=>group.tags.map(tag=>{
        const cover=videos.find(video=>video.tag_items.some(item=>item.id===tag.id));
        return <article className="tag-browse-item" key={tag.id}>
          <button type="button" className="collection" onClick={()=>onBrowse(tag.id)} aria-label={`浏览标签 ${tag.name}`}><Thumb src={cover?.thumbnail_url} title={tag.name}/><div><h3>{tag.name}</h3><p>{tag.video_count||0} 部视频{groups.flatMap(g=>g.tags).filter(t=>t.name===tag.name).length>1?` · ${group.name}`:''}</p><ChevronRight/></div></button>
          <CategoryMenu name={tag.name} onExamples={()=>setEditing({tag,groupId:group.id,examples:true})} onEdit={()=>setEditing({tag,groupId:group.id})}/>
        </article>;
      }))}</div></>}
    <div className="section-head"><h2>{SECTIONS.myTags.title}</h2></div>
    {/* 按原型（app.js L112）：我的标签是**一整排扁平药丸**（带计数），点击进入该标签的设置。
        原型没有「每组一张带工具栏的大卡」这种结构。 */}
    <div className="tag-pills">
      {groups.flatMap(group=>group.tags.map(tag=><button type="button" className={`tag-pill ${tag.ai_enabled?"ai":""}`} key={tag.id} onClick={()=>setEditing({tag,groupId:group.id})} title={tag.ai_enabled?(tag.ai_method==="examples"?`示例画面匹配 ≥ ${(tag.example_threshold??.75).toFixed(2)}`:tag.ai_method==="visual"?`画面识别 ≥ ${tag.ai_threshold.toFixed(2)}`:`文本规则 ${tag.match_terms.join(" / ")||tag.name}`):"仅手动"}><Tags/>{tag.name}<b>{tag.video_count}</b></button>))}
      <button type="button" className="tag-pill add" onClick={()=>setEditing({groupId:groups[0]?.id||""})} disabled={!groups.length}><Plus/>添加标签</button>
    </div>
    <div className="section-head"><h2>{SECTIONS.pendingSuggestions.title}</h2><button type="button" className="text-link" onClick={()=>void analyzeAll()}><Sparkles/>分析全库</button></div>
    <section className="panel suggestion-review">{suggestions.length?<><div className="suggestion-actions"><span className="subtle-label">{suggestions.length} 条待确认</span><button onClick={()=>decide(suggestions.map(item=>item.id),"reject")}>全部拒绝</button><button className="primary" onClick={()=>decide(suggestions.map(item=>item.id),"accept")}>全部接受</button></div>{suggestions.map(item=><article key={item.id}>{item.evidence[0]?.thumbnail_url?<img src={appMediaUrl(item.evidence[0].thumbnail_url)} alt="AI 建议证据画面"/>:<span><Sparkles/></span>}<div><strong>{item.video_title}</strong><b>{item.group_name} / {item.tag_name}</b><small>匹配分 {item.confidence.toFixed(3)}{item.evidence[0]?.text?` · ${item.evidence[0].text}`:""}</small></div><button onClick={()=>decide([item.id],"reject")}>拒绝</button><button className="primary" onClick={()=>decide([item.id],"accept")}>接受</button></article>)}</>:<div className="empty compact"><Sparkles/><h3>暂无待确认建议</h3></div>}</section>
    {/* 分组管理与批量赋值是正式版独有的能力，原型没有对应结构；收进默认折叠的「更多管理」里，
        让页面自上而下的可见结构与原型一致，功能一个都不少。 */}
    <details className="page-advanced">
      <summary><Settings/>更多管理 · 分类组与批量赋值</summary>
      <div className="tag-group-manage">
        <header><strong>分类组</strong><button type="button" onClick={addGroup}><Plus/>新建分类组</button></header>
        {groups.map(group=><span key={group.id}><strong>{group.name}</strong><small>{group.selection_mode==="single"?"单选组":"多选组"} · {group.tag_count} 个标签 · {group.video_count} 部影片</small><button onClick={()=>toggleMode(group)}>{group.selection_mode==="single"?"改为多选":"改为单选"}</button><button aria-label={`编辑分类组 ${group.name}`} onClick={()=>editGroup(group)}><Pencil/></button><button aria-label={`删除分类组 ${group.name}`} className="danger-text" onClick={()=>removeGroup(group)}><Trash2/></button></span>)}
      </div>
      <section className="panel batch-panel"><h2><Tags/>批量赋值</h2><div className="batch-controls"><Select value={bulkTag} onChange={event=>setBulkTag(event.target.value)}><option value="">选择标签</option>{groups.map(group=><optgroup label={group.name} key={group.id}>{group.tags.map(tag=><option value={tag.id} key={tag.id}>{tag.name}</option>)}</optgroup>)}</Select><button onClick={()=>bulk("add")}>添加</button><button onClick={()=>bulk("remove")}>移除</button><button className="danger-text" onClick={()=>bulk("replace")}>替换全部标签</button></div><div className="batch-videos">{videos.map(video=><label key={video.id}><input type="checkbox" aria-label={`选择 ${video.title}`} checked={selected.includes(video.id)} onChange={event=>setSelected(current=>event.target.checked?[...current,video.id]:current.filter(id=>id!==video.id))}/><Thumb src={video.thumbnail_url||video.preview_url} title={video.title}/><span>{video.title}</span></label>)}</div></section>
    </details>
    {editing&&<TagEditor initialExamples={editing.examples} value={editing.tag} groupId={editing.groupId} group={groups.find(g=>g.id===editing.groupId)} onMerge={mergeTag} onDelete={removeTag} onClose={()=>setEditing(null)} onSaved={()=>{setEditing(null);reload()}}/>}
  </div>;
}

function TagEditor({value,groupId,group,onMerge,onDelete,onClose,onSaved,hideManagement=false,initialExamples=false}:{initialExamples?:boolean;hideManagement?:boolean;value?:Tag;groupId:string;group?:TagGroup;onMerge:(tag:Tag,group:TagGroup)=>void;onDelete:(tag:Tag)=>void;onClose:()=>void;onSaved:()=>void}){
  const [tagId,setTagId]=useState(value?.id);const persistedId=useRef(value?.id),savePending=useRef<Promise<string>|null>(null);const [exampleFrames,setExampleFrames]=useState<ReferenceFrame[]|null>(null);
  const [form,setForm]=useState({name:value?.name||"",ai_enabled:initialExamples||value?.ai_enabled||false,ai_method:initialExamples?"examples":value?.ai_method||"visual",ai_description:value?.ai_description||"",ai_threshold:value?.ai_threshold??.28,example_threshold:value?.example_threshold??.75,match_terms:value?.match_terms.join("，")||""});const [error,setError]=useState("");const [busy,setBusy]=useState(false);
  async function persist(){
    if(savePending.current)return savePending.current;
    const operation=(async()=>{
    if(form.ai_enabled&&form.ai_method==='examples'&&(!exampleFrames||!exampleFrames.length))throw new Error('请先选择示例画面');
    const body={group_id:groupId,name:form.name,ai_enabled:form.ai_enabled,ai_method:form.ai_method,ai_description:form.ai_description,ai_threshold:Number(form.ai_threshold),example_threshold:Number(form.example_threshold),match_terms:form.match_terms.split(/[,，]/).map(item=>item.trim()).filter(Boolean)};
    const currentId=persistedId.current;
    const result=await api<{id?:string}>(currentId?`/tags/${currentId}`:'/tags',{method:currentId?'PATCH':'POST',body:JSON.stringify(body)});
    const id=currentId||result.id;if(!id)throw new Error('未获得分类标识');persistedId.current=id;
    if(exampleFrames)await api(`/tags/${id}/examples`,{method:'PUT',body:JSON.stringify({frame_ids:exampleFrames.map(f=>f.frame_id||f.id)})});
    setTagId(id);
    return id;
    })();
    savePending.current=operation;
    try{return await operation}finally{if(savePending.current===operation)savePending.current=null}
  }
  async function save(event:FormEvent){event.preventDefault();setBusy(true);setError('');try{await persist();onSaved()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
  return <ModalBackdrop className="modal-backdrop"><form className="dialog" onSubmit={save}><header><h2>{value?"配置标签":PAGE_ACTIONS.newTag}</h2><button type="button" className="icon-button" aria-label="关闭" onClick={onClose}><X/></button></header>{initialExamples&&<p role="note">保存后将启用示例画面匹配，替换原识别方式。</p>}<label>标签名称<input required value={form.name} onChange={event=>setForm({...form,name:event.target.value})}/></label><label className="check"><input type="checkbox" aria-label="启用 AI 建议" checked={form.ai_enabled} onChange={event=>setForm({...form,ai_enabled:event.target.checked})}/>启用 AI 建议</label>{<><div className="form-row"><label>识别方式<Select value={form.ai_method} onChange={event=>setForm({...form,ai_method:event.target.value as "visual"|"text"|"examples"})}><option value="visual">画面语义</option><option value="text">文本规则</option><option value="examples">示例画面匹配</option></Select></label><label>匹配阈值<input type="number" min="-1" max="1" step="0.01" value={form.ai_method==='examples'?form.example_threshold:form.ai_threshold} onChange={event=>setForm({...form,...(form.ai_method==='examples'?{example_threshold:Number(event.target.value)}:{ai_threshold:Number(event.target.value)})})}/></label></div>{form.ai_method==="examples"?<TagExamplesEditor autoChoose={initialExamples} tagId={tagId} onChange={setExampleFrames} save={persist}/>:form.ai_method==="visual"?<label>AI 画面描述<textarea value={form.ai_description} onChange={event=>setForm({...form,ai_description:event.target.value})} placeholder="描述这个标签在画面中的视觉特征"/></label>:<label>匹配关键词（逗号分隔）<textarea value={form.match_terms} onChange={event=>setForm({...form,match_terms:event.target.value})} placeholder="番号、片商、字幕或 OCR 关键词"/></label>}</>}{error&&<div className="error"><AlertCircle/>{error}</div>}{/* 删除标签与合并标签原本挂在每个标签行的按钮上；改成一排药丸后没有行内按钮了，
        能力移到这个对话框里，避免为了形态丢掉功能。 */}{!hideManagement&&value&&group&&<div className="management-row"><button type="button" className="secondary" onClick={()=>onMerge(value,group)}><Share2/>合并到其他标签</button><button type="button" className="danger-text" onClick={()=>onDelete(value)}><Trash2/>删除标签</button></div>}<footer><button type="button" className="secondary" onClick={onClose}>取消</button><button className="primary" disabled={busy}>{busy?<RefreshCw className="spin"/>:value?<Pencil/>:<Plus/>}{value?"保存":"添加"}</button></footer></form></ModalBackdrop>;
}

function TrashDialog({sources,initialSourceId,onClose}:{sources:Source[];initialSourceId?:string;onClose:()=>void}){
  const [sourceId,setSourceId]=useState(initialSourceId||"");
  const [items,setItems]=useState<TrashItem[]>([]);
  const [phase,setPhase]=useState<"loading"|"ready"|"error">("loading");
  const [refreshing,setRefreshing]=useState(false);
  const [pending,setPending]=useState("");
  const [error,setError]=useState("");
  const dialog=useRef<HTMLElement>(null);const loaded=useRef(false);
  const load=useCallback(async()=>{
    if(loaded.current)setRefreshing(true);else setPhase("loading");
    setError("");
    try{
      setItems(await api<TrashItem[]>(`/trash${sourceId?`?source_id=${encodeURIComponent(sourceId)}`:""}`));
      loaded.current=true;setPhase("ready");
    }catch(reason){if(loaded.current)setError((reason as Error).message);else{setPhase("error");setError((reason as Error).message)}}
    finally{setRefreshing(false)}
  },[sourceId]);
  useEffect(()=>{loaded.current=false;setItems([]);void load()},[load]);
  useEffect(()=>{
    const previous=document.activeElement as HTMLElement|null;const bodyOverflow=document.body.style.overflow;
    const content=document.querySelector<HTMLElement>(".content");const contentOverflow=content?.style.overflow||"";
    document.body.style.overflow="hidden";if(content)content.style.overflow="hidden";
    return()=>{document.body.style.overflow=bodyOverflow;if(content)content.style.overflow=contentOverflow;previous?.focus()};
  },[onClose]);
  async function restore(item:TrashItem){
    setPending(item.id);setError("");
    try{const value=await api<{key:string}>(`/trash/${item.id}/restore`,{method:"POST",body:"{}"});toast(`已恢复到 ${value.key}`);await load()}
    catch(reason){setError((reason as Error).message)}finally{setPending("")}
  }
  async function purge(item:TrashItem){
    if(!await appConfirm(`永久删除“${item.display_name}”`,"源文件将被彻底删除且无法恢复。",true))return;
    setPending(item.id);setError("");
    try{await api(`/trash/${item.id}`,{method:"DELETE"});toast("已永久删除");await load()}
    catch(reason){setError((reason as Error).message)}finally{setPending("")}
  }
  return createPortal(<ModalBackdrop className="modal-backdrop trash-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget)onClose()}}><section ref={dialog} className="dialog trash-dialog" role="dialog" aria-modal="true" aria-labelledby="trash-title" aria-busy={phase==="loading"||refreshing}><header><div><p className="eyebrow">回收站</p><h2 id="trash-title">回收站</h2></div><button className="icon-button" aria-label="关闭回收站" onClick={onClose}><X/></button></header><div className="trash-toolbar"><label>媒体库<Select value={sourceId} onChange={event=>setSourceId(event.target.value)}><option value="">全部媒体库</option>{sources.map(source=><option key={source.id} value={source.id}>{source.name}</option>)}</Select></label><button className="secondary" disabled={refreshing||phase==="loading"} onClick={()=>void load()}><RefreshCw className={refreshing?"spin":""}/>{refreshing?"正在刷新":"刷新"}</button></div>{error&&<div className="error trash-error"><AlertCircle/><span>{error}</span><button onClick={()=>void load()}>重试</button></div>}{phase==="loading"?<div className="loading trash-loading" role="status"><RefreshCw className="spin"/><p>正在读取回收站…</p></div>:phase==="error"?<div className="empty compact"><Trash2/><h3>暂时无法读取回收站</h3><p>请检查媒体库连接后重试。</p><button className="secondary" onClick={()=>void load()}><RefreshCw/>重新加载</button></div>:items.length?<div className="trash-list">{items.map(item=>{const source=sources.find(value=>value.id===item.source_id);const working=pending===item.id;return <article key={item.id}><span className="trash-item-icon"><Trash2/></span><div className="trash-item-main"><strong>{item.display_name}</strong><p>{item.original_key}</p><div><span>{source?.name||"未知媒体库"}</span><span>{item.size_bytes?formatSize(item.size_bytes):"大小未知"}</span><span>删除于 {new Date(item.deleted_at).toLocaleString()}</span><span>清理于 {new Date(item.expires_at).toLocaleString()}</span></div></div><div className="trash-actions"><button className="secondary" disabled={Boolean(pending)} onClick={()=>void restore(item)}>{working?<RefreshCw className="spin"/>:<RefreshCw/>}恢复</button><button className="danger-text" disabled={Boolean(pending)} onClick={()=>void purge(item)}><Trash2/>永久删除</button></div></article>})}</div>:<div className="empty trash-empty"><Trash2/><h3>回收站是空的</h3><p>{sourceId?"这个媒体库没有待清理的项目。":"删除的视频和文件会在保留期内显示在这里。"}</p></div>}</section></ModalBackdrop>,document.body);
}

function LibraryPage({ active, sources, videos, uploads, uploadCounts, downloads, queue, transfersLoading, reload, onUpload, onUploadCenter,groups,tagId,onTag,onPlay,masked,onChanged }: { active:boolean; sources: Source[]; videos:Video[];uploads:UploadTask[];uploadCounts:Pick<UploadPage,"active_count"|"failed_count">;downloads:DownloadTask[];queue:QueueEntry[];transfersLoading:boolean;reload: () => void; onUpload: () => void;onUploadCenter:()=>void;groups:TagGroup[];tagId:string;onTag:(id:string)=>void;onPlay:ListPlay;masked:boolean;onChanged:()=>void }) {
  const [manageSources,setManageSources]=useState(false);
  const sourceScroll=useRef(0),wasManaging=useRef(false);
  useLayoutEffect(()=>{
    if(manageSources){sourceScroll.current=scrollPosition();scrollInstant(0)}
    else if(wasManaging.current)scrollInstant(sourceScroll.current);
    wasManaging.current=manageSources;
  },[manageSources]);
  const scanPending=useRef(new Set<string>());
  const [scanStatus,setScanStatus]=useState<Record<string,{pending:boolean;error?:string}>>({});
  async function scanSource(source:Source){
    if(scanPending.current.has(source.id))return;
    scanPending.current.add(source.id);
    setScanStatus(current=>({...current,[source.id]:{pending:true}}));
    try{
      await api(`/sources/${source.id}/scan`,{method:"POST",body:"{}"});
      setScanStatus(current=>({...current,[source.id]:{pending:false}}));
    }catch(reason){setScanStatus(current=>({...current,[source.id]:{pending:false,error:(reason as Error).message}}))}
    finally{scanPending.current.delete(source.id)}
  }
  const [sourceSheet,setSourceSheet]=useState(()=>{const open=sessionStorage.getItem("imagefind:open-sources")==="1";sessionStorage.removeItem("imagefind:open-sources");return open});
  const [showAdd, setShowAdd] = useState(false);
  const [mode, setMode] = useState<"local"|"webdav"|"alist-direct"|"alist-encrypted">("alist-encrypted");
  const [form, setForm] = useState({ name:"", path:"", base_url:"", root_path:"", username:"", password:"", verify_tls:true });
  const [recovery, setRecovery] = useState<Record<string, string> | null>(null);
  const [activeSource, setActiveSource] = useState<Source | null>(null); const [currentPath, setCurrentPath] = useState("");
  const [files, setFiles] = useState<FileItem[]>([]); const [showTrash,setShowTrash]=useState(false);
  const [filesLoad,setFilesLoad]=useState<LoadStatus>(idleLoad());
  const [selected,setSelected]=useState<string[]>([]);
  const [error, setError] = useState(""); const [busy, setBusy] = useState(false);
  const [nativeSource,setNativeSource]=useState<Source|null>(null);
  const [nativeBusy,setNativeBusy]=useState<""|"test"|"save"|"disable">("");
  const [nativeResult,setNativeResult]=useState("");
  const [nativeForm,setNativeForm]=useState({endpoint:"",username:"",password:"",local_staging_path:"",source_path:"",target_path:"",verify_tls:true});
  const loadFiles = useCallback(async (source: Source, path = "") => { setActiveSource(source);setCurrentPath(path);setSelected([]);setFiles([]);setFilesLoad({phase:"loading",refreshing:false});setError("");try{setFiles(await api(`/files?source_id=${encodeURIComponent(source.id)}&path=${encodeURIComponent(path)}`));setFilesLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setError(message);setFilesLoad({phase:"error",refreshing:false,error:message})}}, []);
  async function selectRecovery(file?: File) {
    if (!file) return;
    setError("");
    try {
      const value = JSON.parse(await file.text()) as Record<string, string>;
      if (value.format !== "imagefind-rclone-crypt-v1" || !value.base_url || !value.username || !value.crypt_password || !value.crypt_salt) {
        throw new Error("这不是有效的 ImageFind 加密库恢复文件");
      }
      setRecovery(value);
      setForm(current => ({
        ...current,
        name: current.name || "恢复的加密媒体库",
        base_url: value.base_url,
        root_path: value.root_path || "",
        username: value.username,
      }));
    } catch (reason) { setRecovery(null); setError((reason as Error).message); }
  }
  async function addSource(event: FormEvent) {
    event.preventDefault(); setBusy(true); setError("");
    try {
      let value: { recovery?: object };
      if (mode === "local") value = await api("/sources/local", {method:"POST",body:JSON.stringify({name:form.name,path:form.path})});
      else if (mode === "webdav") value = await api("/sources/webdav", {method:"POST",body:JSON.stringify({name:form.name,base_url:form.base_url,username:form.username,password:form.password,verify_tls:form.verify_tls})});
      else if (mode === "alist-encrypted" && recovery) value = await api("/sources/alist/restore", {method:"POST",body:JSON.stringify({name:form.name,password:form.password,verify_tls:form.verify_tls,recovery})});
      else value = await api("/sources/alist", {method:"POST",body:JSON.stringify({name:form.name,base_url:form.base_url,root_path:form.root_path,username:form.username,password:form.password,mode:mode === "alist-encrypted" ? "encrypted" : "direct",verify_tls:form.verify_tls})});
      if (value.recovery) { const blob = new Blob([JSON.stringify(value.recovery,null,2)],{type:"application/json"}); const link=document.createElement("a");link.href=URL.createObjectURL(blob);link.download=`imagefind-vault-recovery-${Date.now()}.json`;link.click();URL.revokeObjectURL(link.href); }
      setShowAdd(false); setRecovery(null); setForm({name:"",path:"",base_url:"",root_path:"",username:"",password:"",verify_tls:true}); reload();
    } catch (reason) { setError((reason as Error).message); } finally { setBusy(false); }
  }
  async function toggleWritable(source: Source) { try { await api(`/sources/${source.id}/writable`,{method:"PATCH",body:JSON.stringify({writable:!source.config.writable})});reload(); } catch(reason){setError((reason as Error).message);} }
  function openNative(source:Source){
    const base=String(source.config.base_url||"");const marker=base.toLowerCase().indexOf("/dav");
    setNativeSource(source);setNativeResult("");setError("");
    setNativeForm({
      endpoint:String(source.config.openlist_endpoint||(marker>=0?base.slice(0,marker):base)),
      username:"",password:"",
      local_staging_path:String(source.config.openlist_local_staging_path||""),
      source_path:String(source.config.openlist_source_path||""),
      target_path:String(source.config.openlist_target_path||source.config.root_path||(marker>=0?decodeURIComponent(base.slice(marker+4).replace(/^\/+|\/+$/g,"")):"")),
      verify_tls:source.config.verify_tls!==false,
    });
  }
  async function nativeAction(action:"test"|"save"|"disable"){
    if(!nativeSource)return;setNativeBusy(action);setNativeResult("");setError("");
    const body=action==="disable"?{enabled:false}:{enabled:true,...nativeForm};
    try{
      const result=await api<{message?:string}>(`/sources/${nativeSource.id}/openlist${action==="test"?"/test":""}`,{method:action==="test"?"POST":"PATCH",body:JSON.stringify(body)});
      setNativeResult(result.message||(action==="disable"?"已恢复旧 WebDAV 上传方式":"OpenList 原生后台复制已启用"));
      if(action!=="test"){reload();if(action==="disable")setNativeSource(null)}
    }catch(reason){setError((reason as Error).message)}finally{setNativeBusy("")}
  }
  async function moveFile(file:FileItem){if(!activeSource)return;const destination=await appPrompt("移动或重命名",file.key,"填写相对媒体库路径");if(!destination||destination===file.key)return;try{await api("/files/move",{method:"POST",body:JSON.stringify({source_id:activeSource.id,source_key:file.key,destination_key:destination,overwrite:false})});loadFiles(activeSource,currentPath)}catch(reason){setError((reason as Error).message)}}
  async function trashSelected(){if(!activeSource||!selected.length||!await appConfirm(`回收 ${selected.length} 项`,"项目将移入 ImageFind 回收站。",true))return;await api("/files/trash",{method:"POST",body:JSON.stringify({source_id:activeSource.id,keys:selected})});loadFiles(activeSource,currentPath)}
  async function createDirectory(){if(!activeSource)return;const name=await appPrompt("新建目录");if(!name?.trim())return;await api("/files/directories",{method:"POST",body:JSON.stringify({source_id:activeSource.id,path:[currentPath,name.trim()].filter(Boolean).join("/")})});loadFiles(activeSource,currentPath)}
  async function trashOne(file:FileItem){if(!activeSource||!await appConfirm(`回收“${file.name}”`,"项目可在回收站恢复。",true))return;await api("/files/trash",{method:"POST",body:JSON.stringify({source_id:activeSource.id,keys:[file.key]})});loadFiles(activeSource,currentPath)}
  return <div className={`page library-page${manageSources?" managing-sources":""}`}><MediaBrowser active={active&&!manageSources} sources={sources} groups={groups} tagId={tagId} onTag={onTag} onPlay={(video,queue)=>onPlay(video,undefined,queue)} masked={masked} onManage={()=>setSourceSheet(true)} onUpload={onUpload} onChanged={onChanged} onMessage={(message,error)=>toast(message,error?"error":"success")}/>{sourceSheet&&<Sheet title="媒体来源" className="form-sheet source-sheet" onClose={()=>setSourceSheet(false)}><div className="source-sheet-list">{sources.map(source=><button key={source.id} aria-label={`打开媒体来源 ${source.name}`} onClick={()=>{setSourceSheet(false);setManageSources(true);void loadFiles(source)}}><span className="source-icon">{source.kind==="local"?<HardDrive/>:<Cloud/>}</span><span><strong>{source.name}</strong><small>{sourceLabel(source)} · {source.status==="idle"?"可用":source.status}</small></span><ChevronRight/></button>)}</div><footer className="sheet-actions"><button className="secondary" onClick={()=>{setSourceSheet(false);setManageSources(true)}}><Settings/>管理文件与目录</button><button className="primary" onClick={()=>{setShowAdd(true)}}><Plus/>添加媒体来源</button></footer></Sheet>}<div className="source-management" hidden={!manageSources}><button className="secondary" onClick={()=>setManageSources(false)}><ArrowLeft/>返回视频</button><header className="page-heading page-head"><div><h1>媒体来源</h1></div><div className="page-heading-actions"><button className="secondary" onClick={()=>setShowTrash(true)}><Trash2/>回收站</button><UploadStatusButton uploads={uploads} uploadCounts={uploadCounts} downloads={downloads} queue={queue} loading={transfersLoading} onUpload={onUpload} onCenter={onUploadCenter}/><button className="primary" onClick={()=>setShowAdd(true)}><Plus/>添加资料库</button></div></header>
    {error && <div className="error banner"><AlertCircle/>{error}</div>}
    <div className="source-grid">{sources.map(source=><article className={`source-card ${activeSource?.id===source.id?"active":""}`} key={source.id} role="button" tabIndex={0} aria-label={`打开媒体来源 ${source.name}`} onClick={()=>loadFiles(source)} onKeyDown={event=>{if(event.target===event.currentTarget&&(event.key==="Enter"||event.key===" ")){event.preventDefault();loadFiles(source)}}}><span className={`source-icon ${source.config.mode||source.kind}`}>{source.config.mode==="encrypted"?<LockKeyhole/>:source.config.storage_backend==="openlist_native"?<Cloud/>:source.config.mode==="direct"?<Wifi/>:source.kind==="local"?<HardDrive/>:<Cloud/>}</span><div><h3>{source.name}</h3><p>{sourceLabel(source)}</p><small className={source.status}>{source.status === "idle" ? "可用" : source.status}</small>{scanStatus[source.id]&&<small style={{display:"block",overflowWrap:"anywhere"}} role={scanStatus[source.id].error?"alert":"status"}>{scanStatus[source.id].pending?"正在提交扫描…":scanStatus[source.id].error?`扫描提交失败：${scanStatus[source.id].error}`:"扫描任务已创建，可在任务中心查看进度"}</small>}</div><button className="icon-button mini" disabled={scanStatus[source.id]?.pending} aria-label={`${scanStatus[source.id]?.pending?"正在提交扫描":scanStatus[source.id]?.error?"重试扫描":"扫描"} ${source.name}`} onClick={event=>{event.stopPropagation();void scanSource(source)}}><RefreshCw className={scanStatus[source.id]?.pending?"spin":""}/></button>{source.kind==="webdav"&&<button className={`icon-button mini native-config ${source.config.storage_backend==="openlist_native"?"active":""}`} aria-label={`配置 ${source.name} 的 OpenList 后台复制`} onClick={event=>{event.stopPropagation();openNative(source)}}><Settings/></button>}{source.kind==="local"&&<button className={source.config.writable?"write-toggle on":"write-toggle"} onClick={event=>{event.stopPropagation();toggleWritable(source)}}>{source.config.writable?"可写":"只读"}</button>}</article>)}</div>
    {activeSource && <section className="file-panel"><header><div><h2>{activeSource.name}</h2><p className="breadcrumbs"><button onClick={()=>loadFiles(activeSource,"")}>根目录</button>{currentPath.split("/").filter(Boolean).map((part,index,parts)=><span key={`${part}-${index}`}><ChevronRight/><button onClick={()=>loadFiles(activeSource,parts.slice(0,index+1).join("/"))}>{part}</button></span>)}</p></div><div className="page-heading-actions">{!!selected.length&&<button className="danger-text" onClick={trashSelected}><Trash2/>回收 {selected.length} 项</button>}<button className="secondary" onClick={createDirectory}><FolderPlus/>新建目录</button></div></header>
      {filesLoad.phase==="loading"?<AsyncNotice label="正在读取目录…"/>:filesLoad.phase==="error"?<div className="empty compact async-error"><AlertCircle/><h3>目录加载失败</h3><p>{filesLoad.error}</p><button className="secondary" onClick={()=>void loadFiles(activeSource,currentPath)}><RefreshCw/>重试</button></div>:<div className="file-table"><div className="file-row file-head"><span><input type="checkbox" aria-label="选择当前目录全部文件" checked={!!files.length&&selected.length===files.length} onChange={event=>setSelected(event.target.checked?files.map(file=>file.key):[])}/>名称</span><span>大小</span><span>修改时间</span><span/></div>{files.map(file=>{const video=videos.find(item=>item.source_id===activeSource.id&&item.source_key===file.key);return <div className="file-row" key={file.key} onDoubleClick={()=>file.is_dir&&loadFiles(activeSource,file.key)}><span><input type="checkbox" checked={selected.includes(file.key)} onChange={event=>setSelected(current=>event.target.checked?[...current,file.key]:current.filter(key=>key!==file.key))}/>{file.is_dir?<Folder/>:<Film/>}<strong>{file.name}</strong></span><span>{file.is_dir?"—":formatSize(file.size_bytes)}</span><span>{file.modified_at?new Date(file.modified_at).toLocaleDateString():"—"}</span><span className="file-actions">{video&&<VideoDownload video={video} className="icon-button mini" compact/>}<button className="icon-button mini" onClick={()=>moveFile(file)}><Pencil/></button><button className="icon-button mini danger" onClick={()=>trashOne(file)}><Trash2/></button></span></div>})}{!files.length&&<div className="empty compact file-empty"><Folder/><h3>当前目录为空</h3></div>}</div>}
    </section>}
    </div>
    {showTrash&&<TrashDialog sources={sources} initialSourceId={activeSource?.id} onClose={()=>setShowTrash(false)}/>}
    {nativeSource&&<ModalBackdrop className="modal-backdrop"><form className="dialog source-dialog openlist-dialog" onSubmit={event=>{event.preventDefault();void nativeAction("save")}}><header><div><p className="eyebrow">OpenList 原生 API</p><h2>后台复制到“{nativeSource.name}”</h2></div><button type="button" className="icon-button" aria-label="关闭" onClick={()=>setNativeSource(null)}><X/></button></header><div className="info-callout"><Cloud/><span><strong>网盘传输由 OpenList 执行</strong>ImageFind 只接收、加密和校验；这里显示的是 OpenList 后台任务真实进度。</span></div><label>OpenList API 地址<input required type="url" value={nativeForm.endpoint} onChange={event=>setNativeForm({...nativeForm,endpoint:event.target.value})} placeholder="http://127.0.0.1:5244"/><small>填写站点根地址，不要包含 /dav。</small></label><div className="form-row"><label>用户名<input value={nativeForm.username} onChange={event=>setNativeForm({...nativeForm,username:event.target.value})} placeholder="留空沿用原账号"/></label><label>密码<input type="password" value={nativeForm.password} onChange={event=>setNativeForm({...nativeForm,password:event.target.value})} placeholder={nativeSource.has_password?"留空沿用已保存密码":"请输入密码"}/></label></div><label>ImageFind 本地中转目录<input required value={nativeForm.local_staging_path} onChange={event=>setNativeForm({...nativeForm,local_staging_path:event.target.value})} placeholder="/vol1/@appdata/imagefind/openlist-staging"/></label><label>OpenList 源挂载路径<input required value={nativeForm.source_path} onChange={event=>setNativeForm({...nativeForm,source_path:event.target.value})} placeholder="/ImageFind中转"/><small>OpenList 中的本地存储必须映射到上面的同一物理目录。</small></label><label>OpenList 目标根目录<input value={nativeForm.target_path} onChange={event=>setNativeForm({...nativeForm,target_path:event.target.value})} placeholder="/网盘/视频"/></label><label className="check"><input type="checkbox" aria-label="验证 HTTPS 证书" checked={nativeForm.verify_tls} onChange={event=>setNativeForm({...nativeForm,verify_tls:event.target.checked})}/>验证 HTTPS 证书</label>{nativeResult&&<div className="success-callout"><CheckCircle2/>{nativeResult}</div>}{error&&<div className="error"><AlertCircle/>{error}</div>}<footer className="openlist-actions">{nativeSource.config.storage_backend==="openlist_native"&&<button type="button" className="danger-text" disabled={!!nativeBusy} onClick={()=>void nativeAction("disable")}>{nativeBusy==="disable"?<RefreshCw className="spin"/>:<X/>}停用原生模式</button>}<span/><button type="button" className="secondary" disabled={!!nativeBusy} onClick={()=>void nativeAction("test")}>{nativeBusy==="test"?<RefreshCw className="spin"/>:<Activity/>}测试完整链路</button><button className="primary" disabled={!!nativeBusy}>{nativeBusy==="save"?<RefreshCw className="spin"/>:<CheckCircle2/>}测试并启用</button></footer></form></ModalBackdrop>}
    {showAdd && <ModalBackdrop className="modal-backdrop"><form className="dialog source-dialog" onSubmit={addSource}><header><div><p className="eyebrow">添加来源</p><h2>添加媒体资料库</h2></div><button type="button" className="icon-button" onClick={()=>setShowAdd(false)}><X/></button></header>
      <div className="mode-tabs"><button type="button" className={mode==="alist-encrypted"?"active":""} onClick={()=>setMode("alist-encrypted")}><LockKeyhole/>AList 加密</button><button type="button" className={mode==="alist-direct"?"active":""} onClick={()=>setMode("alist-direct")}><Wifi/>AList 直连</button><button type="button" className={mode==="local"?"active":""} onClick={()=>setMode("local")}><HardDrive/>本地</button><button type="button" className={mode==="webdav"?"active":""} onClick={()=>setMode("webdav")}><Cloud/>WebDAV</button></div>
      {mode==="alist-encrypted"&&<div className="info-callout"><ShieldCheck/><span><strong>{recovery?"正在恢复已有加密库":"推荐用于私有媒体"}</strong>{recovery?"地址、目录、账号和密钥已从恢复文件载入；请输入当前 AList 密码。":"文件内容和名称加密后存入网盘；AI 正常工作，播放经 NAS 解密。"}<label className="recovery-picker"><KeyRound/>{recovery?"更换恢复文件":"从恢复文件导入"}<input type="file" accept="application/json,.json" onChange={event=>selectRecovery(event.target.files?.[0])}/></label></span></div>}{mode==="alist-direct"&&<div className="warning-callout"><Wifi/><span><strong>节省 NAS 播放带宽</strong>浏览器通过 302 直接读取网盘，但远端保存的是明文。</span></div>}
      <label>显示名称<input required value={form.name} onChange={e=>setForm({...form,name:e.target.value})} placeholder={mode.startsWith("alist")?"私有云媒体":"私有影片"}/></label>
      {mode==="local"?<label>fnOS 目录路径<input required value={form.path} onChange={e=>setForm({...form,path:e.target.value})} placeholder="/vol1/1000/媒体/私有影片"/></label>:<><label>{mode.startsWith("alist")?"AList 地址":"WebDAV 地址"}<input required type="url" value={form.base_url} onChange={e=>setForm({...form,base_url:e.target.value})} placeholder="https://alist.example.com"/></label>{mode.startsWith("alist")&&<label>根目录<input value={form.root_path} onChange={e=>setForm({...form,root_path:e.target.value})} placeholder="例如：Private/Videos（可留空）"/></label>}<div className="form-row"><label>用户名<input required value={form.username} onChange={e=>setForm({...form,username:e.target.value})}/></label><label>密码<input required type="password" value={form.password} onChange={e=>setForm({...form,password:e.target.value})}/></label></div><label className="check"><input type="checkbox" checked={form.verify_tls} onChange={e=>setForm({...form,verify_tls:e.target.checked})}/>验证 HTTPS 证书</label></>}
      {error&&<div className="error"><AlertCircle/>{error}</div>}<footer><button type="button" className="secondary" onClick={()=>setShowAdd(false)}>取消</button><button className="primary" disabled={busy}>{busy?<RefreshCw className="spin"/>:<Plus/>}连接并扫描</button></footer>
    </form></ModalBackdrop>}
  </div>;
}

// 上传行的缩略图：有封面就渲染真封面，404（影片已删）回退成中性的阶段序号块；
// 右下角常显体积角标 —— 体积从「体积」列搬到这里，避免同一信息出现两次。
function UploadThumb({task,ordinal}:{task:UploadTask;ordinal:string}){
  const url=appMediaUrl(task.thumbnail_url||undefined);const [broken,setBroken]=useState(false);
  const show=Boolean(url)&&!broken;
  return <>
    {show?<img className="thumb-cover-image" src={url} alt="" loading="lazy" onError={()=>setBroken(true)}/>:<b className="thumb-glyph" aria-hidden="true">{ordinal}</b>}
    {task.size_bytes>0&&<b className="thumb-badge">{formatSize(task.size_bytes)}</b>}
  </>;
}

// 上传清理对话框：dry-run 先报数，确认按钮把同一个数字印在自己身上，
// 删除后再用服务端的 freed_bytes 复核（"说删了多少"和"实际删了多少"必须一致）。
type UploadPurgeScope="failed"|"cancelled"|"completed"|"terminal";
const UPLOAD_PURGE_SCOPES:Array<[UploadPurgeScope,string]>=[["failed","仅失败"],["cancelled","仅已取消"],["completed","仅已完成"],["terminal","全部已结束"]];
function UploadPurgeDialog({onClose,onDone}:{onClose:()=>void;onDone:(freed:number,removed:number)=>void|Promise<void>}){
  const [scope,setScope]=useState<UploadPurgeScope>("failed");
  const [days,setDays]=useState("30");
  const [includeRecovery,setIncludeRecovery]=useState(true);
  const [preview,setPreview]=useState<{signature:string;result:PurgeResult}|null>(null);
  const [previewing,setPreviewing]=useState(false);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState("");
  const [attempt,setAttempt]=useState(0);
  const validDays=/^\d+$/.test(days)&&Number.isSafeInteger(Number(days))&&Number(days)<=3650;
  const retained=Number(days);
  const signature=`${scope}|${days}|${includeRecovery}|${attempt}`;
  const currentPreview=validDays&&preview?.signature===signature?preview.result:null;
  const previewSignature=useRef("");
  const previewPromise=useRef<Promise<PurgeResult>|null>(null);
  useEffect(()=>{
    setPreview(null);setError("");
    if(!validDays){setPreviewing(false);return}
    if(previewSignature.current!==signature){previewSignature.current=signature;previewPromise.current=null}
    setPreviewing(true);
    const pending=previewPromise.current||api<PurgeResult>("/uploads/purge",{method:"POST",body:JSON.stringify({scope,older_than_days:retained,include_recovery:includeRecovery,dry_run:true})});
    previewPromise.current=pending;
    let cancelled=false;
    void pending.then(result=>{if(!cancelled)setPreview({signature,result})})
      .catch(reason=>{if(!cancelled)setError((reason as Error).message)})
      .finally(()=>{if(!cancelled)setPreviewing(false)});
    return()=>{cancelled=true};
  },[scope,retained,includeRecovery,signature,validDays]);
  async function confirm(){
    const matched=currentPreview?.matched??0;
    if(busy||previewing||!matched)return;
    setBusy(true);setError("");
    try{
      if(!await appConfirm(`删除 ${matched} 条上传记录`,`范围：${UPLOAD_PURGE_SCOPES.find(([key])=>key===scope)?.[1]}；${retained===0?"不限时间":`保留最近 ${retained} 天`}。${includeRecovery?"恢复副本会一并删除，删除后无法断点续传，只能重新上传。":"保留恢复副本。"}已入库媒体不受影响。`,true))return;
      const result=await api<PurgeResult>("/uploads/purge",{method:"POST",body:JSON.stringify({scope,older_than_days:retained,include_recovery:includeRecovery,dry_run:false})});
      await onDone(result.freed_bytes||0,result.removed||0);
      onClose();
    }catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  const count=currentPreview?.matched??0;
  const zeroReason=currentPreview&&count===0
    ?currentPreview.eligible_terminal_count===0?"没有对应状态的已结束记录。"
    :(currentPreview.skipped_recent??0)>0?`记录均在最近 ${retained} 天的保留期限内；可选择“不限时间”。`
    :"当前条件没有可删除的记录。" :"";
  return <ModalBackdrop className="modal-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget&&!busy)onClose()}}>
    <form className="dialog upload-purge-dialog" role="dialog" aria-modal="true" aria-label="清理上传记录" onSubmit={event=>{event.preventDefault();void confirm()}}>
      <header><div><h2>清理上传记录</h2></div><button type="button" className="icon-button" aria-label="关闭清理对话框" disabled={busy} onClick={onClose}><X/></button></header>
      <p className="muted">清理已结束的传输记录，保留媒体文件。</p>
      <label>范围<Select disabled={busy} value={scope} onChange={event=>setScope(event.target.value as UploadPurgeScope)}>{UPLOAD_PURGE_SCOPES.map(([key,label])=><option key={key} value={key}>{label}</option>)}</Select></label>
      <label>保留最近 N 天<input type="number" min="0" max="3650" step="1" disabled={busy} value={days} aria-invalid={!validDays} aria-describedby="upload-purge-age-help" onChange={event=>setDays(event.target.value)}/></label>
      <div className="purge-age-tools"><p className="muted" id="upload-purge-age-help">按任务最近更新时间计算；0 表示不限时间。</p><button type="button" className="secondary" disabled={busy||days==="0"} onClick={()=>setDays("0")}>不限时间</button></div>
      {!validDays&&<p className="error" role="alert">请输入 0–3650 之间的整数天数。</p>}
      <label className="check"><input type="checkbox" disabled={busy} checked={includeRecovery} onChange={event=>setIncludeRecovery(event.target.checked)}/>同时删除恢复副本</label>
      {includeRecovery&&<div className="warning-callout purge-warning" role="note"><AlertCircle/><span><strong>删除后无法断点续传，只能重新上传</strong>勾选后同时删除这些任务的恢复副本；已入库媒体不受影响。</span></div>}
      <div className="purge-preview" role="status" aria-live="polite">
        {!validDays?<span>请先修正保留天数。</span>:previewing||(!currentPreview&&!error)?<span>正在试算…</span>:currentPreview?<span data-dry-run-count={count}>将删除 <b>{count}</b> 条 · 约 {formatSize(currentPreview.will_free_bytes??currentPreview.freed_bytes??0)} · 跳过 <b>{currentPreview.skipped_active}</b> 条进行中{zeroReason&&<span className="purge-zero-reason">{zeroReason}</span>}</span>:<span>暂时无法试算</span>}
      </div>
      {error&&<div className="error" role="alert"><AlertCircle/>{error}<button type="button" className="secondary" disabled={busy||previewing} onClick={()=>setAttempt(value=>value+1)}>重新试算</button></div>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={onClose}>取消</button><button type="submit" className="primary destructive" disabled={busy||previewing||!currentPreview||!count}>{busy?<RefreshCw className="spin"/>:<Trash2/>}删除 {count} 条</button></footer>
    </form>
  </ModalBackdrop>;
}

// 任务清理对话框：契约里 jobs 的 freed_bytes 恒为 0（任务行不占文件），所以这里
// 只说"删掉多少条"，绝不出渲染"将释放 0 B"——那会读成"没什么可清"。
// 注意 scope:"terminal" 在后端含失败，而列表里的 terminal_count 只含已完成+已取消。
type JobPurgeScope="failed"|"completed"|"terminal";
const JOB_PURGE_SCOPES:Array<[JobPurgeScope,string]>=[["failed","仅失败"],["completed","仅已完成"],["terminal","全部已结束（已完成 + 已取消 + 失败）"]];
function JobCleanupDialog({scope=JOB_PURGE_SCOPES[0][0],onClose,onDone}:{scope?:JobPurgeScope;onClose:()=>void;onDone:(removed:number)=>void|Promise<void>}){
  const [chosen,setChosen]=useState<JobPurgeScope>(scope);
  const [days,setDays]=useState("30");
  const [preview,setPreview]=useState<PurgeResult|null>(null);
  const [previewing,setPreviewing]=useState(false);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState("");
  const retained=Math.max(0,Math.floor(Number(days)||0));
  // 同一组参数只试算一次（in-flight ref：StrictMode 重复执行 effect 也不会重复打 dry-run）。
  const previewSignature=useRef("");
  const previewPromise=useRef<Promise<PurgeResult>|null>(null);
  useEffect(()=>{
    const signature=`${chosen}|${retained}`;
    if(previewSignature.current!==signature){previewSignature.current=signature;previewPromise.current=null}
    const reuse=previewPromise.current;
    if(!reuse)setPreviewing(true);
    const pending=reuse||api<PurgeResult>("/jobs/purge",{method:"POST",body:JSON.stringify({scope:chosen,older_than_days:retained,dry_run:true})});
    if(!reuse)previewPromise.current=pending;
    let cancelled=false;
    void pending.then(value=>{if(!cancelled)setPreview(value)})
      .catch(reason=>{if(!cancelled){setError((reason as Error).message);setPreview(null)}})
      .finally(()=>{if(!cancelled)setPreviewing(false)});
    return()=>{cancelled=true};
  },[chosen,retained]);
  async function confirm(){
    const matched=preview?.matched??0;
    if(!matched)return;
    if(!await appConfirm(`删除 ${matched} 条任务记录`,`范围：${JOB_PURGE_SCOPES.find(([key])=>key===chosen)?.[1]}；保留最近 ${retained} 天。保留媒体文件。`,true))return;
    setBusy(true);setError("");
    try{
      const result=await api<PurgeResult>("/jobs/purge",{method:"POST",body:JSON.stringify({scope:chosen,older_than_days:retained,dry_run:false})});
      await onDone(result.removed||0);
      onClose();
    }catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  const count=preview?.matched??0;
  return <ModalBackdrop className="modal-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget&&!busy)onClose()}}>
    <form className="dialog job-cleanup-dialog" role="dialog" aria-modal="true" aria-label="清理任务记录" onSubmit={event=>{event.preventDefault();void confirm()}}>
      <header><div><p className="eyebrow">管理</p><h2>清理任务记录</h2></div><button type="button" className="icon-button" aria-label="关闭清理对话框" disabled={busy} onClick={onClose}><X/></button></header>
      <p className="muted">仅清理任务记录，视频文件和缓存保留。</p>
      <label>范围<Select value={chosen} onChange={event=>setChosen(event.target.value as JobPurgeScope)}>{JOB_PURGE_SCOPES.map(([key,label])=><option key={key} value={key}>{label}</option>)}</Select></label>
      <label>保留最近 N 天<input type="number" min="0" max="3650" value={days} onChange={event=>setDays(event.target.value)}/></label>
      <div className="purge-preview" role="status" aria-live="polite">
        {previewing?<span>正在试算…</span>:preview?<span data-dry-run-count={count}>将删除 <b>{count}</b> 条 · 跳过 <b>{preview.skipped_active}</b> 条未结束{preview.job_ids?.length?` · 例如 ${preview.job_ids.slice(0,3).join("、")}${count>preview.job_ids.length?" 等":""}`:""}</span>:<span>{error||"暂时无法试算"}</span>}
      </div>

      {error&&<div className="error"><AlertCircle/>{error}</div>}
      <footer><button type="button" className="secondary" disabled={busy} onClick={onClose}>取消</button><button type="submit" className="primary destructive" disabled={busy||previewing||!count}>{busy?<RefreshCw className="spin"/>:<Trash2/>}删除 {count} 条</button></footer>
    </form>
  </ModalBackdrop>;
}

// 「取消并清理暂存」的状态文案；idle 不显示，避免给没请求过清理的任务编状态。
const UPLOAD_CLEANUP_TEXT:Record<string,string>={pending:"等待在途写入退出后清理",done:"暂存已清理",failed:"清理失败，可重试",not_applicable:"已入库，无需清理"};
const UPLOAD_RECOVERY_TEXT:Record<string,string>={available:"恢复副本已保留，可直接重试",catalog:"已入库，只需重新整理目录",missing:"恢复副本已丢失，需要重新上传",released:"恢复副本已释放",receiving:"正在接收"};
// 本地队列条目的状态文案；详情面板借用上传任务的形状展示同一组字段。
const QUEUE_STATUS_TEXT:Record<string,string>={waiting:"待上传",uploading:"上传中",paused:"已暂停",offline:"等待网络","needs-file":"需要重新选择原文件",failed:"上传失败"};
function queueToTask(entry:QueueEntry):UploadTask{
  return {id:entry.id,filename:entry.name,title:entry.title,source_id:entry.sourceId,status:entry.status,progress:entry.progress,bytes_received:entry.liveBytesSent??entry.bytesSent,transfer_phase:"receiving",transfer_done_bytes:entry.liveBytesSent??entry.bytesSent,transfer_total_bytes:entry.size,transfer_speed:entry.bytesPerSecond,size_bytes:entry.size,relative_path:entry.relativePath,chunk_size:entry.chunkSize,total_chunks:entry.totalChunks,received_chunks:entry.receivedChunks,error:entry.error||undefined,stage_label:entry.stage?({hashing:"正在检查重复文件",creating:"创建上传任务",sending:"上传文件分块",completing:"确认上传完整性"}[entry.stage]):QUEUE_STATUS_TEXT[entry.status]||"待上传",created_at:new Date(entry.createdAt).toISOString()};
}

/**
 * 共用传输详情面板：上传与下载卡片点击后打开同一套面板。
 * 只展示已知字段——未知的字段直接不出现，不编造速度或预计时间。
 */
function TransferDetail({kind,task,target,statusText,onClose,onPlay,onTasks}:{kind:"upload"|"download";task:UploadTask|DownloadTask;target?:Source;statusText:string;onClose:()=>void;onPlay:(id:string)=>void;onTasks:()=>void}){
  const rows:Array<[string,ReactNode]>=[];
  const push=(label:string,value:ReactNode)=>{if(value===null||value===undefined||value==="")return;rows.push([label,value])};
  if(kind==="upload"){
    const t=task as UploadTask;
    push("完整文件名",t.filename);
    const title=t.title?.trim();
    if(title&&title!==cleanMediaTitle(t.filename))push("标题",title);
    push("大小",t.size_bytes?formatSize(t.size_bytes):"");
    push("目标路径",[target?.name,t.relative_path].filter(Boolean).join(" / ")||target?.name||"");
    push("传输阶段",t.stage_label||statusText);
    push('已传输 / 总大小', transferBytes(t.status === 'completed' ? t.size_bytes : t.transfer_done_bytes ?? (t.status === 'receiving' ? t.bytes_received : 0), t.status === 'completed' ? t.size_bytes : t.transfer_total_bytes ?? t.size_bytes));
    if (!['completed','failed','cancelled'].includes(t.status)) push('当前速度', transferSpeed(t.transfer_speed));
    if (['receiving','transferring'].includes(t.status)) push('预计剩余时间', transferRemaining(t.transfer_done_bytes??t.bytes_received,t.transfer_total_bytes??t.size_bytes,t.transfer_speed).replace(/^预计剩余 /,''));
    if(!["completed","cancelled","failed"].includes(t.status)&&t.progress>0)push("进度",`${Math.round(Math.max(0,Math.min(1,t.progress))*100)}%`);
    push("创建时间",t.created_at?new Date(t.created_at).toLocaleString():"");
    push("错误",t.error);
    if(t.recovery_state)push("恢复信息",UPLOAD_RECOVERY_TEXT[t.recovery_state]||t.recovery_state);
    if(t.cleanup_state&&t.cleanup_state!=="idle")push("暂存清理",UPLOAD_CLEANUP_TEXT[t.cleanup_state]||t.cleanup_state);
    if(t.cleanup_error)push("清理失败原因",t.cleanup_error);
  }else{
    const d=task as DownloadTask;
    push("完整文件名",d.display_name);
    push("目标路径",[target?.name,d.relative_path].filter(Boolean).join(" / ")||target?.name||"");
    push("类型",({url:"HTTP",magnet:"磁力链接",torrent:"种子文件"} as Record<string,string>)[d.kind]||"");
    push("状态",statusText);
    push('已传输 / 总大小', transferBytes(d.transfer_done_bytes ?? d.completed_bytes, d.transfer_total_bytes ?? d.total_bytes));
    if (!['completed','failed','cancelled'].includes(d.status)) push('当前速度', transferSpeed(d.transfer_speed ?? d.download_speed));
    if (['downloading','transferring'].includes(d.status)) push('预计剩余时间', transferRemaining(d.transfer_done_bytes??d.completed_bytes,d.transfer_total_bytes??d.total_bytes,d.transfer_speed??d.download_speed).replace(/^预计剩余 /,''));
    if(d.files?.length)push("包含文件",d.files.join("、"));
    push("创建时间",d.created_at?new Date(d.created_at).toLocaleString():"");
    push("错误",d.error);
  }
  return <Sheet title={kind==="upload"?"上传详情":"下载详情"} className="transfer-detail" onClose={onClose}>
    <dl className="transfer-detail-list">{rows.map(([label,value])=><div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
    {kind==='upload'&&<MediaReadiness videoId={(task as UploadTask).video_id} onPlay={id=>{onClose();onPlay(id)}} onTasks={()=>{onClose();onTasks()}}/>}
  </Sheet>;
}

function UploadsPage({ uploads, uploadPage, downloads, onDownloads, sources, filters, reload, onPage, onUpdate, onUpload, onTasks, queue, onQueuePause, onQueueResume, onQueueRetry, onQueueCancel, onQueueAttach, onPlay }: { onPlay:(id:string)=>void;uploads: UploadTask[];uploadPage:UploadPage;downloads:DownloadTask[];onDownloads:(items:DownloadTask[])=>void;sources:Source[];filters:UploadFilters;reload: () => Promise<unknown>;onPage:(page:number,filters?:UploadFilters)=>Promise<unknown>;onUpdate:(ids:string[],action:"cancel"|"retry"|"discard")=>void;onUpload:()=>void;onTasks:()=>void;queue:QueueEntry[];onQueuePause:(id:string)=>void;onQueueResume:(id:string)=>void;onQueueRetry:(id:string)=>void;onQueueCancel:(id:string)=>void;onQueueAttach:(id:string,file:File)=>Promise<{ok:boolean;error?:string}> }) {
  const isMobile=useIsMobile();const [mobilePanel,setMobilePanel]=useMobilePanel();
  const visiblePage=uploadPage;
  const visibleUploads=uploads.filter(task=>!queue.some(entry=>entry.serverId===task.id&&LOCAL_QUEUE_STATUSES.includes(entry.status))).map(task=>({...task,can_retry:task.can_retry??task.status==="failed",can_cancel:task.can_cancel??!["completed","cancelled","indexing"].includes(task.status)}));
  // 本地队列里还没有服务端会话的条目（等待、暂停、需要重新选择文件）。已经有 serverId
  // 的条目由服务端任务行代表，按稳定标识去重，不再重复渲染。
  const localRows=queue.filter(entry=>LOCAL_QUEUE_STATUSES.includes(entry.status));
  const attachInput=useRef<HTMLInputElement>(null);const attachTarget=useRef<string>("");
  // 详情面板按 id 记录，渲染时再从最新列表里取一次，保证「操作后列表与详情同步刷新」。
  const [detail,setDetail]=useState<{kind:"upload"|"download";id:string;fallback:UploadTask|DownloadTask}|null>(null);
  const openDetail=(kind:"upload"|"download",id:string,fallback:UploadTask|DownloadTask)=>setDetail({kind,id,fallback});
  const detailTask=detail
    ? detail.kind==="upload"
      ? visibleUploads.find(item=>item.id===detail.id)||(queue.find(entry=>entry.id===detail.id)?queueToTask(queue.find(entry=>entry.id===detail.id)!):undefined)
      : downloads.find(item=>item.id===detail.id)||(detail.fallback as DownloadTask)
    : null;
  useEffect(()=>{if(detail?.kind==="upload"&&!detailTask)setDetail(null)},[detail,detailTask]);
  const [downloadProxy,setDownloadProxy]=useState<DownloadProxyValue>(defaultDownloadProxy);
  const [proxyTask,setProxyTask]=useState<DownloadTask|null>(null);
  const [tab,setTab]=useState<"all"|"uploads"|"downloads">("all");const [moreFilters,setMoreFilters]=useState(false);const [paging,setPaging]=useState(false);const [runtime,setRuntime]=useState<{available:boolean;running:boolean}|null>(null);const [runtimeLoad,setRuntimeLoad]=useState<LoadStatus>(idleLoad());const [showAdd,setShowAdd]=useState(false);const [url,setUrl]=useState("");const [sourceId,setSourceId]=useState("");const [relativePath,setRelativePath]=useState("");const [busy,setBusy]=useState(false);const [error,setError]=useState("");const [queryDraft,setQueryDraft]=useState(filters.query);const [selected,setSelected]=useState<Set<string>>(new Set());const [selectMode,setSelectMode]=useState(false);const [rowMenu,setRowMenu]=useState<Set<string>>(new Set());const [taskBusy,setTaskBusy]=useState<Set<string>>(new Set());const [purgeOpen,setPurgeOpen]=useState(false);const [lastPurge,setLastPurge]=useState<{freed:number;removed:number}|null>(null);const torrentInput=useRef<HTMLInputElement>(null);
  const writable=useMemo(()=>sources.filter(source=>source.config.writable||source.config.driver==="alist"||source.config.storage_backend==="openlist_native"),[sources]);
  const loadDownloads=useCallback(async()=>{setRuntimeLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));try{const [items,state]=await Promise.all([api<DownloadTask[]>("/downloads"),api<{available:boolean;running:boolean}>("/downloads/runtime")]);onDownloads(items);setRuntime(state);setRuntimeLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setError(message);setRuntimeLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}},[onDownloads,setError,setRuntime,setRuntimeLoad]);
  useEffect(()=>{if(tab==="uploads")return;void loadDownloads();const refresh=()=>{if(!document.hidden)void loadDownloads()};const timer=window.setInterval(refresh,1000);document.addEventListener("visibilitychange",refresh);return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",refresh)}},[tab,loadDownloads]);
  useEffect(()=>{if(!sourceId&&writable[0])setSourceId(writable[0].id)},[sourceId,writable]);
  const labels: Record<string,string>={queued:"等待下载",downloading:"下载中",paused:"已暂停",completed:"下载完成",failed:"下载失败",cancelled:"已取消"};
  function openDownloadDialog(){setDownloadProxy(defaultDownloadProxy);setError("");setShowAdd(true)}
  async function createDownload(event:FormEvent){event.preventDefault();if(!url.trim()||!sourceId)return;setBusy(true);setError("");try{await api("/downloads",{method:"POST",body:JSON.stringify({url:url.trim(),source_id:sourceId,relative_path:relativePath,proxy:downloadProxy})});setUrl("");setShowAdd(false);await loadDownloads()}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
  async function createTorrent(file?:File){if(!file||!sourceId)return;setBusy(true);setError("");try{const form=new FormData();form.append("file",file);form.append("source_id",sourceId);form.append("relative_path",relativePath);form.append("proxy",JSON.stringify(downloadProxy));await api("/downloads/torrent",{method:"POST",body:form});setShowAdd(false);await loadDownloads()}catch(reason){setError((reason as Error).message)}finally{setBusy(false);if(torrentInput.current)torrentInput.current.value=""}}
  async function action(task:DownloadTask,name:"pause"|"resume"|"retry"){try{await api(`/downloads/${task.id}/${name}`,{method:"POST",body:"{}"});await loadDownloads()}catch(reason){setError((reason as Error).message)}}
  async function removeDownload(task:DownloadTask){if(!await appConfirm(`移除“${task.display_name}”`,"未完成的暂存文件会一并删除；已写入媒体库的文件不会受影响。",true))return;await api(`/downloads/${task.id}`,{method:"DELETE"});await loadDownloads()}
  async function refreshUploadView(afterAction=false){
    const result=await reload();
    if(result!==undefined)setError(current=>current.includes("列表刷新失败")?"":current);
    if(result===undefined)setError(current=>[current,afterAction?"操作已成功，列表刷新失败，请重新刷新。":"列表刷新失败，请重试。"].filter(Boolean).join(" "));
  }
  async function applyFilters(next:UploadFilters){setSelected(new Set());setPaging(true);try{await onPage(1,next)}catch(reason){setError((reason as Error).message)}finally{setPaging(false)}}
  function reconcileAction(ids:string[],action:"cancel"|"retry"|"discard"){
    onUpdate(ids,action);
    setSelected(current=>new Set([...current].filter(id=>!ids.includes(id))));
    setRowMenu(current=>new Set([...current].filter(id=>!ids.includes(id))));
    if(action==="discard")setDetail(current=>current?.kind==="upload"&&ids.includes(current.id)?null:current);
  }
  async function taskAction(task:UploadTask,action:"cancel"|"retry"|"discard"){
    if(taskBusy.has(task.id))return;
    const title=task.title?.trim()||cleanMediaTitle(task.filename);
    if(action==="cancel"&&!await appConfirm(`取消“${title}”`,"任务会停止，但恢复副本会保留，之后仍可重试。",true))return;
    if(action==="discard"&&!await appConfirm(`删除“${title}”及恢复副本`,"这会永久删除上传暂存和任务记录，无法撤销。",true))return;
    setTaskBusy(current=>new Set(current).add(task.id));setError("");
    try{await api(action==="discard"?`/uploads/${task.id}/recovery`:action==="retry"?`/uploads/${task.id}/retry`:`/uploads/${task.id}`,{method:action==="retry"?"POST":"DELETE",body:action==="retry"?"{}":undefined});reconcileAction([task.id],action);await refreshUploadView(true)}catch(reason){setError((reason as Error).message)}finally{setTaskBusy(current=>{const next=new Set(current);next.delete(task.id);return next})}
  }
  async function bulkAction(action:"cancel"|"retry"|"discard"){
    const ids=[...selected].filter(id=>{const task=visibleUploads.find(item=>item.id===id);return action==="cancel"?task?.can_cancel:action==="retry"?task?.can_retry:task?.can_discard});
    if(!ids.length)return;
    if(action==="cancel"&&!await appConfirm(`取消 ${ids.length} 个上传任务`,"任务会停止，所有可恢复副本都会保留。",true))return;
    if(action==="discard"&&!await appConfirm(`删除所选 ${ids.length} 条记录及恢复副本`,"这会永久删除上传暂存和任务记录，无法撤销；已写入媒体库的文件不受影响。",true))return;
    setBusy(true);setError("");try{const response=await api<{results:Array<{id:string;ok:boolean;error?:string}>}>("/uploads/bulk-actions",{method:"POST",body:JSON.stringify({upload_ids:ids,action})});const failures=response.results.filter(item=>!item.ok);if(failures.length)setError(`${response.results.length-failures.length} 条成功，${failures.length} 条失败：${failures[0].error||"状态不允许"}`);else toast(action==="discard"?`已删除 ${response.results.length} 条上传记录`:`已提交 ${response.results.length} 条${action==="cancel"?"取消":"重试"}`);reconcileAction(response.results.filter(item=>item.ok).map(item=>item.id),action);await refreshUploadView(true)}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function changePage(next:number){if(paging||next<1||next>visiblePage.pages||next===visiblePage.page)return;setPaging(true);try{await onPage(next);document.querySelector(".transfer-center")?.scrollIntoView({block:"start",behavior:window.matchMedia("(prefers-reduced-motion: reduce)").matches?"auto":"smooth"})}finally{setPaging(false)}}
  const attentionCount=visiblePage.active_count+visiblePage.failed_count+localRows.length;
  const historyCount=Math.max(0,visiblePage.total-attentionCount);
  // purgeable 来自分页载荷，和当前页无关；没有它就退回"清理"（不编数字）。
  const purgeable=uploadPage.purgeable;
  const purgeableCount=purgeable?purgeable.failed+purgeable.cancelled+purgeable.completed:0;
  const uploadStatusSelect=<label className="task-status-select"><span className="sr-only">上传状态</span><Select aria-label="上传状态" value={filters.status} onChange={event=>void applyFilters({...filters,status:event.target.value as UploadFilters["status"]})}><option value="all">全部任务</option><option value="active">{UPLOAD_STATUS_TEXT.receiving}</option><option value="failed">{UPLOAD_STATUS_TEXT.failed}</option><option value="completed">{UPLOAD_STATUS_TEXT.completed}</option><option value="cancelled">{UPLOAD_STATUS_TEXT.cancelled}</option></Select></label>;
  const uploadControls=<form className="upload-task-filters" onSubmit={event=>{event.preventDefault();void applyFilters({...filters,query:queryDraft.trim()})}}><label><span>媒体库</span><Select value={filters.source_id} onChange={event=>void applyFilters({...filters,source_id:event.target.value})}><option value="">全部媒体库</option>{sources.map(source=><option key={source.id} value={source.id}>{source.name}</option>)}</Select></label><label className="upload-task-search"><span>搜索任务</span><input value={queryDraft} onChange={event=>setQueryDraft(event.target.value)} placeholder="文件名或标题"/><button className="secondary" disabled={paging}><Search/>搜索</button></label>{purgeable&&purgeableCount>0&&<span className="subtle-label">{purgeableCount} 条符合自动清理策略</span>}</form>;
  const uploadSelectionBar=selected.size>0?<div className="upload-selection-bar" role="status"><strong>已选择 {selected.size} 条</strong><span/><button className="secondary" disabled={busy||![...selected].some(id=>visibleUploads.find(item=>item.id===id)?.can_retry)} onClick={()=>void bulkAction("retry")}><RefreshCw/>批量重试</button><button className="danger-text" disabled={busy||![...selected].some(id=>visibleUploads.find(item=>item.id===id)?.can_cancel)} onClick={()=>void bulkAction("cancel")}>批量取消</button><button className="danger-text upload-bulk-discard" disabled={busy||![...selected].some(id=>visibleUploads.find(item=>item.id===id)?.can_discard)} onClick={()=>void bulkAction("discard")}><Trash2/>删除所选</button><button className="icon-button" aria-label="清除选择" onClick={()=>setSelected(new Set())}><X/></button></div>:null;
  // 原型 taskPage(true)：工具栏一行（类型分段 + 状态下拉），上传与下载共用同一张任务表。
  const showUploads=tab!=="downloads";const showDownloads=tab!=="uploads";
  const downloadsReady=runtimeLoad.phase==="ready"&&Boolean(runtime?.available);
  const downloadRows=showDownloads&&downloadsReady?downloads:[];
  const rowCount=(showUploads?visibleUploads.length+localRows.length:0)+downloadRows.length;

  function toggleRowMenu(id:string){setRowMenu(current=>{const next=new Set(current);if(next.has(id))next.delete(id);else next.add(id);return next})}
  // 状态只出现在状态列：行本身不带状态着色类，前导占位块对所有状态一视同仁。
  function uploadTone(status:string){return status==="failed"?"failed":status==="cancelled"?"cancelled":status==="completed"?"ended":["queued","paused"].includes(status)?"waiting":"active"}
  function uploadStageGlyph(task:UploadTask){
    const stages=task.stages||[];const active=stages.findIndex(step=>step.state==="active");
    const index=active>=0?active:(stages.length?stages.length-1:0);
    return ["①","②","③","④"][Math.max(0,Math.min(3,index))]||"①";
  }
  // 副行只说"这一行还需要知道的额外信息"，不重复状态、不重复名字：
  // (a) 失败原因 → (b) 进行中的已传输量 → (c) 仅当显示名是用户自定标题时才补文件名。
  function uploadSubLine(task:UploadTask){
    const terminal = ['completed','cancelled','failed'].includes(task.status);
    const done = task.status === 'completed' ? task.size_bytes : task.transfer_done_bytes ?? (task.status === 'receiving' ? task.bytes_received : 0);
    const bytes = !['completed','failed','cancelled'].includes(task.status) && (task.transfer_phase === 'external_copying' || task.transfer_phase === 'external_verifying' || task.stage === 'external_copying' || task.stage === 'external_verifying')
      ? '云端转存 · 字节数未知' : transferBytes(done, task.status === 'completed' ? task.size_bytes : task.transfer_total_bytes ?? task.size_bytes);
    return `${bytes}${terminal ? '' : ` · ${transferSpeed(task.transfer_speed,done,['receiving','transferring'].includes(task.status)?task.transfer_total_bytes??task.size_bytes:null)}`}${task.error ? ` · ${task.error}` : ''}`;
  }
  function uploadPercent(task:UploadTask){
    if(["completed","cancelled","failed"].includes(task.status))return null;
    const known=task.progress>0||["receiving","transferring","encrypting"].includes(task.status);
    return known?Math.round(Math.max(0,Math.min(1,task.progress||0))*100):null;
  }
  function renderUploadTask(task:UploadTask){
    const target=sources.find(source=>source.id===task.source_id);const autoRetry=task.status==="queued"&&!!task.retry_count;
    const title=task.title?.trim()||cleanMediaTitle(task.filename);
    const checked=selected.has(task.id);const operating=taskBusy.has(task.id);const menuOpen=rowMenu.has(task.id);
    const tone=uploadTone(task.status);const percent=uploadPercent(task);
    const terminal=["completed","cancelled","failed"].includes(task.status);
    const primary=task.can_retry?{key:"retry" as const,label:"重试",name:"重新入库"}:task.can_cancel?{key:"cancel" as const,label:"取消",name:"取消上传"}:task.can_discard?{key:"discard" as const,label:"删除",name:"删除任务与副本"}:null;
    const extras=([task.can_cancel&&primary?.key!=="cancel"?{key:"cancel" as const,label:"取消",name:"取消上传"}:null,task.can_discard&&primary?.key!=="discard"?{key:"discard" as const,label:"删除",name:"删除任务与副本"}:null,task.can_retry&&primary?.key!=="retry"?{key:"retry" as const,label:"重试",name:"重新上传"}:null] as Array<{key:"cancel"|"retry"|"discard";label:string;name:string}|null>).filter(Boolean) as Array<{key:"cancel"|"retry"|"discard";label:string;name:string}>;
    const badge=task.deduplicated?"SHA-256 安全秒传":task.resume_mode==="offset"?"断点续传":task.recovery_state==="available"?"恢复副本已保留":autoRetry?"自动重试中":"";
    return <article className={`transfer-row${checked?" selected":""}`} key={task.id} onClick={event=>{if((event.target as HTMLElement).closest("button,input,label,a,select"))return;if(selectMode){setSelected(current=>{const next=new Set(current);if(next.has(task.id))next.delete(task.id);else next.add(task.id);return next});return}openDetail("upload",task.id,task)}}>
      <span className={`cell-thumb${task.thumbnail_url?" has-cover":""}`}>
        <UploadThumb task={task} ordinal={uploadStageGlyph(task)}/>
        {selectMode&&<label className="row-select"><input type="checkbox" aria-label={`选择 ${title}`} checked={checked} onChange={()=>setSelected(current=>{const next=new Set(current);if(next.has(task.id))next.delete(task.id);else next.add(task.id);return next})}/></label>}
      </span>
      <span className="cell-name"><strong>{title}</strong><span className="transfer-metrics">{uploadSubLine(task)}</span></span>
      <span className={`cell-status ${tone}`}>
        <span className={`chip ${tone}`} title={badge||undefined} aria-label={`${title}：${uploadStatusText(task.status)}${badge?`，${badge}`:""}`}>{task.status==="failed"?<AlertCircle/>:task.status==="completed"?<CheckCircle2/>:task.status==="cancelled"?<X/>:<Upload/>}{uploadStatusText(task.status)}</span>
        {!terminal&&(percent===null?<i className="cell-bar indeterminate" role="progressbar" aria-label={`${title}，百分比未知`}><b/></i>:<i className="cell-bar" role="progressbar" aria-label={`${title} 进度`} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{width:`${percent}%`}}/></i>)}
        {!terminal&&percent!==null&&<em className="cell-percent">{percent}%</em>}
      </span>
      <span className="cell-target"><Folder/><span>{target?.name||"—"}</span></span>
      <span className="cell-time">{relativeTime(task.created_at)}</span>
      <span className="cell-actions">
        {primary&&<button type="button" className="primary" disabled={operating} onClick={()=>void taskAction(task,primary.key)} aria-label={`${primary.name} ${title}`}>{operating?<RefreshCw className="spin"/>:primary.key==="cancel"?<X/>:primary.key==="discard"?<Trash2/>:<RefreshCw/>}{primary.label}</button>}
        {!!extras.length&&<span className="row-menu-wrap">
          <button type="button" className="icon-button" aria-expanded={menuOpen} aria-haspopup="menu" aria-label={`${title} 的更多操作`} onClick={()=>toggleRowMenu(task.id)}><MoreVertical/></button>
          {menuOpen&&<span className="row-more" role="menu">{extras.map(item=><button key={item.key} type="button" role="menuitem" className={item.key==="retry"?"":"danger-text"} disabled={operating} aria-label={`${item.name} ${title}`} onClick={()=>{toggleRowMenu(task.id);void taskAction(task,item.key)}}>{item.label}</button>)}</span>}
        </span>}
      </span>
    </article>;
  }

  function queueTone(status:string){return status==="failed"?"failed":["waiting","paused","offline","needs-file"].includes(status)?"waiting":"active"}
  async function cancelQueueEntry(entry:QueueEntry){
    const title=entry.title?.trim()||cleanMediaTitle(entry.name);
    if(!await appConfirm(`取消“${title}”`,"上传会停止，已上传到服务器的暂存数据会被清理；已取消的任务记录会保留，再次上传需要重新选择文件。",true))return;
    onQueueCancel(entry.id);
  }
  // 本地队列行：还没有服务端会话的等待／暂停／需要重新选择文件的条目。它和上传、下载
  // 共用同一张六列表，主操作只保留一个（暂停／继续／重试／重新选择），取消移进「更多」。
  function renderQueueTask(entry:QueueEntry){
    const target=sources.find(source=>source.id===entry.sourceId);
    const title=entry.title?.trim()||cleanMediaTitle(entry.name);
    const tone=queueTone(entry.status);
    const percent=entry.status==="uploading"&&entry.size>0?Math.round(Math.max(0,Math.min(1,entry.progress))*100):null;
    const menuOpen=rowMenu.has(entry.id);
    const primary=entry.status==="paused"?{key:"resume" as const,label:"继续",name:"继续上传"}
      :entry.status==="needs-file"?{key:"attach" as const,label:"重新选择",name:"重新选择原文件"}
      :entry.status==="failed"?{key:"retry" as const,label:"重试",name:"重试上传"}
      :entry.status==="offline"?null
      :{key:"pause" as const,label:"暂停",name:"暂停上传"};
    return <article className="transfer-row lane-upload queue-row" key={entry.id} onClick={event=>{if((event.target as HTMLElement).closest("button,input,label,a,select"))return;openDetail("upload",entry.id,queueToTask(entry))}}>
      <span className="cell-thumb"><b className="thumb-glyph" aria-hidden="true">待</b></span>
      <span className="cell-name"><strong>{title}</strong><span>{(entry.stage==="hashing"&&entry.status==="uploading"?`正在检查重复文件 ${Math.round((entry.hashProgress||0)*100)}%`:entry.error?`${entry.sourcePath||entry.name} · ${entry.error}`:null)||(entry.status==="needs-file"?"刷新后需要重新选择原文件，已确认的分块会保留":`${entry.sourcePath||entry.name} · ${formatSize(entry.size)}`)}</span><span className="transfer-metrics">{transferBytes(entry.liveBytesSent ?? entry.bytesSent, entry.size)}{entry.status === 'uploading' && entry.stage === 'sending' ? ` · ${transferSpeed(entry.bytesPerSecond,entry.liveBytesSent??entry.bytesSent,entry.size)}` : ''}</span></span>
      <span className={`cell-status ${tone}`}>
        <span className={`chip ${tone}`}>{entry.status==="failed"?<AlertCircle/>:entry.status==="paused"?<Pause/>:<Upload/>}{QUEUE_STATUS_TEXT[entry.status]||"待上传"}</span>
        {entry.status==="uploading"&&(percent===null?<i className="cell-bar indeterminate" role="progressbar" aria-label={`${title}，百分比未知`}><b/></i>:<i className="cell-bar" role="progressbar" aria-label={`${title} 进度`} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{width:`${percent}%`}}/></i>)}
        {entry.status==="uploading"&&percent!==null&&<em className="cell-percent">{percent}%</em>}
      </span>
      <span className="cell-target"><Folder/><span>{target?.name||"—"}</span></span>
      <span className="cell-time">{relativeTime(new Date(entry.createdAt).toISOString())}</span>
      <span className="cell-actions">
        {primary&&<button type="button" className="primary" aria-label={`${primary.name} ${title}`} onClick={()=>{if(primary.key==="pause")onQueuePause(entry.id);else if(primary.key==="resume")onQueueResume(entry.id);else if(primary.key==="retry")onQueueRetry(entry.id);else{attachTarget.current=entry.id;attachInput.current?.click()}}}>{primary.key==="pause"?<Pause/>:primary.key==="resume"?<Play/>:primary.key==="attach"?<Folder/>:<RefreshCw/>}{primary.label}</button>}
        <span className="row-menu-wrap">
          <button type="button" className="icon-button" aria-expanded={menuOpen} aria-haspopup="menu" aria-label={`${title} 的更多操作`} onClick={()=>toggleRowMenu(entry.id)}><MoreVertical/></button>
          {menuOpen&&<span className="row-more" role="menu"><button type="button" role="menuitem" className="danger-text" onClick={()=>{toggleRowMenu(entry.id);void cancelQueueEntry(entry)}}>取消并清理暂存</button></span>}
        </span>
      </span>
    </article>;
  }

  // 后台下载行：与上传行共用原型 .task-row 的六列骨架（前导块 + 名称 / 状态·进度 /
  // 来源·目标 / 时间 / 操作），因此「全部」标签下两类任务可以排在**同一张表**里。
  function renderDownloadTask(task:DownloadTask){
    const target=sources.find(source=>source.id===task.source_id);const tone=task.status==="failed"?"failed":task.status==="completed"?"ended":["queued","paused"].includes(task.status)?"waiting":"active";
    const title=task.display_name;const menuOpen=rowMenu.has(task.id);const terminal=["completed","failed","cancelled"].includes(task.status);
    const percent=terminal?null:["downloading","paused"].includes(task.status)||task.progress>0?Math.round(Math.max(0,Math.min(1,task.progress||0))*100):null;
    const primary=task.status==="downloading"?{key:"pause" as const,label:"暂停",name:"暂停下载"}:task.status==="paused"?{key:"resume" as const,label:"继续",name:"继续下载"}:task.status==="failed"?{key:"retry" as const,label:"重试",name:"重试下载"}:null;
    return <article className={`transfer-row lane-download ${tone}`} key={task.id} onClick={event=>{if((event.target as HTMLElement).closest("button,input,label,a,select"))return;openDetail("download",task.id,task)}}>
      <span className="cell-thumb kind kind-download"><b className="thumb-glyph" aria-hidden="true">{({url:"HTTP",magnet:"磁力",torrent:"种子"} as Record<string,string>)[task.kind]||"下载"}</b></span>
      <span className="cell-name"><strong>{title}</strong><span className="transfer-metrics">{[task.error||labels[task.status]||task.status,transferBytes(task.transfer_done_bytes ?? task.completed_bytes, task.transfer_total_bytes ?? task.total_bytes), !terminal?transferSpeed(task.transfer_speed ?? task.download_speed,task.transfer_done_bytes??task.completed_bytes,['downloading','transferring'].includes(task.status)?task.transfer_total_bytes??task.total_bytes:null):'',(task.files||[]).length?`${(task.files||[]).length} 个文件`:""].filter(Boolean).join(" · ")}</span></span>
      <span className={`cell-status ${tone}`}>
        <span className={`chip ${tone}`}>{task.status==="completed"?<CheckCircle2/>:task.status==="failed"?<AlertCircle/>:<Download/>}{labels[task.status]||task.status}</span>
        {!terminal&&(percent===null?<i className="cell-bar indeterminate" role="progressbar" aria-label={`${title}，百分比未知`}><b/></i>:<i className="cell-bar" role="progressbar" aria-label={`${title} 进度`} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{width:`${percent}%`}}/></i>)}
        {percent!==null&&<em className="cell-percent">{percent}%</em>}
      </span>
      <span className="cell-target"><Folder/><span>{target?[target.name,task.relative_path].filter(Boolean).join("/"):"—"}</span></span>
      <span className="cell-time">{relativeTime(task.created_at)}</span>
      <span className="cell-actions"><button className="icon-button" aria-label="设置任务代理" title="设置任务代理（请先暂停）" disabled={!['paused','queued','failed'].includes(task.status)} onClick={()=>{setError("");setProxyTask(task);setDownloadProxy(task.proxy||defaultDownloadProxy)}}><Settings/></button>
        {primary&&<button type="button" className="primary" onClick={()=>void action(task,primary.key)} aria-label={`${primary.name} ${title}`}>{primary.key==="pause"?<Pause/>:primary.key==="resume"?<Play/>:<RefreshCw/>}{primary.label}</button>}
        <span className="row-menu-wrap"><button type="button" className="icon-button" aria-expanded={menuOpen} aria-haspopup="menu" aria-label={`${title} 的更多操作`} onClick={()=>toggleRowMenu(task.id)}><MoreVertical/></button>{menuOpen&&<span className="row-more" role="menu"><button type="button" role="menuitem" className="danger-text" onClick={()=>{toggleRowMenu(task.id);void removeDownload(task)}}>取消并移除下载</button>{terminal&&<button type="button" role="menuitem" onClick={()=>{toggleRowMenu(task.id);void api(`/downloads/${task.id}/clear-history`,{method:'POST'}).then(loadDownloads).catch(reason=>setError((reason as Error).message))}}>清理记录（保留文件）</button>}</span>}</span>
      </span>
    </article>;
  }

  return <div className="page transfer-center">{isMobile&&<button className="primary mobile-create-download" onClick={openDownloadDialog}><Download/>新建后台下载</button>}<PageHead title={PAGE_HEAD.uploads.title} subtitle={PAGE_HEAD.uploads.subtitle} back actions={<><button className="secondary" onClick={openDownloadDialog}><Download/>{PAGE_ACTIONS.newDownload}</button>{showUploads&&<button className="primary continue-upload" onClick={onUpload}><Upload/>{PAGE_ACTIONS.uploadVideo}</button>}</>}/>
    <ServerUploadBatches/>
    {purgeOpen&&<UploadPurgeDialog onClose={()=>setPurgeOpen(false)} onDone={async(freed,removed)=>{setLastPurge({freed,removed});setSelected(new Set());toast(`已删除 ${removed} 条记录，释放 ${formatSize(freed)}`);setRowMenu(new Set());setDetail(null);await refreshUploadView(true)}}/>}
    {lastPurge&&<p className="status-line purge-result" role="status"><CheckCircle2/>上次清理删除 {lastPurge.removed} 条，实际释放 {formatSize(lastPurge.freed)}<button type="button" className="link-button" onClick={()=>setLastPurge(null)}>知道了</button></p>}
    {error&&<div className="error banner"><AlertCircle/>{error}</div>}
    <div className="toolbar task-toolbar">
      <nav className="tabs transfer-tabs" role="group" aria-label="传输任务">
        {([["all",TASK_TABLE.uploadTypes[0]],["uploads",TASK_TABLE.uploadTypes[1]],["downloads",TASK_TABLE.uploadTypes[2]]] as Array<["all"|"uploads"|"downloads",string]>).map(([key,label])=><button key={key} type="button" aria-pressed={tab===key} className={`tab ${tab===key?"active":""}`} onClick={()=>setTab(key)}>{label}{key==="uploads"&&attentionCount>0&&<b aria-label={`${attentionCount} 条需要关注`}>{attentionCount}</b>}{key==="downloads"&&downloads.length>0&&<b>{downloads.length}</b>}</button>)}
      </nav>
      <button type="button" className={`icon-button upload-more-filters${moreFilters?" active":""}`} aria-expanded={moreFilters} aria-label="更多筛选与传输工具" onClick={()=>setMoreFilters(value=>!value)}><SlidersHorizontal/></button>
      {/* 「选择」模式：默认不显示缩略图上的多选框，进入后才出现；此时点卡片是选择，
          离开选择模式后点卡片是打开详情，两种操作互不干扰。 */}
      {showUploads&&<button type="button" className={`icon-button upload-select-toggle${selectMode?" active":""}`} aria-pressed={selectMode} aria-label="选择" title={selectMode?"退出选择":"选择"} onClick={()=>{setSelectMode(current=>!current);setSelected(new Set())}}><CheckCircle2/></button>}
      <button type="button" className="icon-button upload-purge-open" aria-label={`清理上传记录${purgeable&&purgeableCount?` · ${purgeableCount} 条符合自动清理策略`:""}`} title={purgeable&&purgeableCount?`自动清理策略：${purgeableCount} 条`:"清理上传记录"} disabled={busy} onClick={()=>setPurgeOpen(true)}><Trash2/></button>
      <button type="button" className="icon-button" aria-label="刷新传输列表" disabled={showUploads?paging:runtimeLoad.refreshing} onClick={()=>{if(showUploads)void refreshUploadView();else void loadDownloads()}}><RefreshCw className={(showUploads?paging:runtimeLoad.refreshing)?"spin":""}/></button>
      <span className="push"/>
      {showUploads?uploadStatusSelect:null}
    </div>
    {moreFilters&&<div className="task-more-panel">{showUploads&&uploadControls}{showDownloads&&<p className="subtle-label">{runtimeLoad.phase==="ready"?(runtime?.available?`aria2 ${runtime.running?"运行中":"已就绪"}`:"系统未安装 aria2c"):"正在检查 aria2…"}</p>}</div>}
    {!isMobile&&uploadSelectionBar}{mobilePanel&&<Sheet title="筛选与更多" onClose={()=>setMobilePanel(false)}><div className="panel-controls">{uploadStatusSelect}{uploadControls}<button className="secondary" onClick={()=>{setMobilePanel(false);setTab("downloads");openDownloadDialog()}}><Download/>新建下载</button><button className="secondary" onClick={()=>{setMobilePanel(false);onTasks()}}>AI 与扫描任务</button></div></Sheet>}
    {/* 原型 taskPage 的任务表：表头常驻，行只有「名称 / 状态·进度 / 来源·目标 / 时间 / 操作」。 */}
    <div className="data-table transfer-table">
      <div className="row-head-line" aria-hidden="true"><span className="cell-thumb-spacer"/><span className="cell-name">{TASK_TABLE.uploadHeaders[0]}</span><span className="cell-status">{TASK_TABLE.uploadHeaders[1]}</span><span className="cell-target">{TASK_TABLE.uploadHeaders[2]}</span><span className="cell-time">{TASK_TABLE.uploadHeaders[3]}</span><span className="cell-actions">{TASK_TABLE.uploadHeaders[4]}</span></div>
      <div className="transfer-list">
        {showUploads&&localRows.filter(entry=>(filters.status!=="failed"||["failed","needs-file"].includes(entry.status))&&(filters.status!=="completed"&&filters.status!=="cancelled")&&(!filters.source_id||entry.sourceId===filters.source_id)&&(!filters.query||`${entry.name} ${entry.sourcePath||""} ${entry.title}`.toLowerCase().includes(filters.query.toLowerCase()))).map(renderQueueTask)}
        {showUploads&&visibleUploads.map(renderUploadTask)}
        {downloadRows.map(renderDownloadTask)}
        {!rowCount&&<div className="empty">{showUploads?<Upload/>:<Download/>}<h3>{showUploads?"没有符合条件的上传记录":"还没有后台下载"}</h3><p>{showUploads?"调整筛选条件，或点击顶栏的“上传视频”导入新视频。":"支持 HTTP/HTTPS/FTP、磁力链接和 Torrent。"}</p></div>}
      </div>
      <div className="table-end"><span>本页 {rowCount} 条{showUploads&&showDownloads&&visibleUploads.length?` · 上传 ${visibleUploads.length}`:""}{showUploads&&showDownloads&&downloadRows.length?` · 下载 ${downloadRows.length}`:""}</span><span>{showUploads?`历史 ${historyCount} 条`:""}</span></div>
    </div>
    {showUploads&&visiblePage.pages>1&&<nav className="transfer-pagination" aria-label="上传任务分页"><button className="secondary" disabled={paging||visiblePage.page<=1} onClick={()=>void changePage(visiblePage.page-1)}>上一页</button><span>第 {visiblePage.page} / {visiblePage.pages} 页<small>共 {visiblePage.total} 条</small></span><button className="secondary" disabled={paging||visiblePage.page>=visiblePage.pages} onClick={()=>void changePage(visiblePage.page+1)}>下一页</button></nav>}
    <p className="note"><Activity/><button type="button" className="link-button" onClick={onTasks}>AI 识别与来源扫描的进度在任务中心</button></p>
    {detail&&detailTask&&<TransferDetail kind={detail.kind} task={detailTask} target={sources.find(source=>source.id===detailTask.source_id)} statusText={detail.kind==="upload"?uploadStatusText(detailTask.status):(labels[detailTask.status]||detailTask.status)} onClose={()=>setDetail(null)} onPlay={onPlay} onTasks={onTasks}/>}
    {/* 重新选择原文件：核对文件名、大小与内容指纹后从服务端已确认分块继续。 */}
    <div className="storage-location-actions"><button className="secondary" onClick={()=>void uploadQueue.retryFailed()}>重试本地失败任务</button><button className="secondary" onClick={()=>{attachTarget.current="";attachInput.current?.click()}}>批量重新选择失败文件</button><button className="secondary" onClick={()=>void navigator.clipboard.writeText([...queue.filter(e=>["failed","needs-file"].includes(e.status)).map(e=>`${e.sourcePath||e.name}\t${e.size} 字节\t${e.stage||"读取文件"}\t${e.error||"需要重新选择原文件"}`),...visibleUploads.filter(t=>t.status==="failed").map(t=>`${t.filename}\t${t.size_bytes} 字节\t${t.failure_stage||"转存"}\t${t.error||"上传失败"}`)].join("\n")).catch(reason=>setError((reason as Error).message))}>复制失败清单</button></div><input ref={attachInput} hidden multiple type="file" accept={MEDIA_UPLOAD_ACCEPT} onChange={async event=>{const files=Array.from(event.target.files||[]);const file=files[0];const id=attachTarget.current;event.currentTarget.value="";attachTarget.current="";if(!file)return;if(!id){const result=await uploadQueue.attachFiles(files);setError(result.errors.join("；"));return}const result=await onQueueAttach(id,file);if(!result.ok)setError(result.error||"无法继续该任务")}}/>
    {proxyTask&&<Sheet title="任务下载代理" onClose={()=>setProxyTask(null)}><DownloadProxyFields value={downloadProxy} onChange={setDownloadProxy}/>{error&&<p role="alert">{error}</p>}<button className="primary" disabled={busy} onClick={async()=>{setBusy(true);try{await api(`/downloads/${proxyTask.id}/proxy`,{method:"PATCH",body:JSON.stringify(downloadProxy)});setProxyTask(null);await loadDownloads()}catch(e){setError((e as Error).message)}finally{setBusy(false)}}}>保存任务代理</button></Sheet>}{showAdd&&<ModalBackdrop className="modal-backdrop"><form className="dialog download-dialog" onSubmit={createDownload}><header><div><p className="eyebrow">后台下载</p><h2>新建后台下载</h2></div><button type="button" className="icon-button" onClick={()=>setShowAdd(false)}><X/></button></header><label>下载地址<input autoFocus value={url} onChange={event=>setUrl(event.target.value)} placeholder="https://…、ftp://… 或 magnet:?…"/></label><label>目标媒体库<Select value={sourceId} onChange={event=>setSourceId(event.target.value)}>{writable.map(source=><option key={source.id} value={source.id}>{source.name}</option>)}</Select></label><label>保存目录<input value={relativePath} onChange={event=>setRelativePath(event.target.value)} placeholder="可留空，Torrent 会保留安全目录结构"/></label><DownloadProxyFields value={downloadProxy} onChange={setDownloadProxy}/><button type="button" className="secondary wide" onClick={()=>torrentInput.current?.click()}><Folder/>选择 .torrent 文件</button><input ref={torrentInput} hidden type="file" accept=".torrent,application/x-bittorrent" onChange={event=>createTorrent(event.target.files?.[0])}/>{runtimeLoad.phase==="error"?<div className="error"><AlertCircle/>无法检查下载服务，请重试。<button type="button" className="link-button" onClick={()=>void loadDownloads()}>重试</button></div>:runtimeLoad.phase!=="ready"?<AsyncNotice compact label="正在检查 aria2…"/>:!runtime?.available&&<div className="error"><AlertCircle/>系统未安装 aria2c</div>}<footer><button type="button" className="secondary" onClick={()=>setShowAdd(false)}>取消</button><button className="primary" disabled={busy||runtimeLoad.phase!=="ready"||!runtime?.available||!url.trim()||!sourceId}>{busy?<RefreshCw className="spin"/>:<Download/>}开始下载</button></footer></form></ModalBackdrop>}
  </div>;
}

function PersonDetail({person,onBack,onRename,onPlay}:{person:Person;onBack:()=>void;onRename:()=>void;onPlay:(video:Video)=>void}){
  const {items,next,busy,error,more}=useDirectoryPage<Video>(`/people/${person.id}/videos/page`);
  return <section className="person-detail"><button className="text-link" onClick={onBack}><ArrowLeft/>返回人物</button><header className="profile-head"><span className="person-detail-avatar"><UserCircle2/></span><div className="grow"><h1>{person.name}</h1><p>已加载 {items.length} 部相关视频</p></div><button className="secondary" onClick={onRename}><Pencil/>管理人物</button></header><div className="video-grid">{items.map(video=><VideoCard key={video.id} video={video} onPlay={onPlay} hidden={false}/>)}</div><AutoLoadMore hasMore={Boolean(next)} busy={busy} error={error} onLoad={more}/>{!busy&&!error&&!items.length&&<div className="empty"><Users/><h3>暂时没有关联影片</h3></div>}</section>;
}

function ActorsPage({reload,onTasks,onPlay}:{reload:()=>void;onTasks:()=>void;onPlay:(video:Video)=>void}){
  const [revision,setRevision]=useState(0),[actorEdit,setActorEdit]=useState<Actor|"new"|null>(null),[personEdit,setPersonEdit]=useState<Person|null>(null);
  const listOffset=useRef(0),wasDetail=useRef(false);
  const persons=useDirectoryPage<Person>('/people/page',revision),actors=useDirectoryPage<Actor>('/actors/page',revision);
  const [personId,setPersonId]=useState<string|null>(()=>window.history.state?.imagefindPersonDetail||null),[detail,setDetail]=useState<Person|null>(null),[detailError,setDetailError]=useState('');
  useEffect(()=>{const restore=(event:PopStateEvent)=>setPersonId(event.state?.imagefindPersonDetail||null);window.addEventListener('popstate',restore);return()=>window.removeEventListener('popstate',restore)},[]);
  useEffect(()=>{setDetail(null);setDetailError('');if(!personId)return;const controller=new AbortController();void api<Person>(`/people/${personId}`,{signal:controller.signal}).then(setDetail).catch(e=>{if(!controller.signal.aborted)setDetailError((e as Error).message)});return()=>controller.abort()},[personId,revision]);
  useLayoutEffect(()=>{if(!personId&&wasDetail.current)scrollInstant(listOffset.current);wasDetail.current=Boolean(personId)},[personId]);
  const refreshed=()=>{setRevision(value=>value+1);reload()};
  const saved=(id?:string)=>{setPersonEdit(null);if(id&&personId){setPersonId(id);window.history.replaceState({...window.history.state,imagefindPersonDetail:id},'')}refreshed()};
  const visible=persons.items.filter(person=>!person.hidden);
  const rows=[...visible.map(value=>({kind:'person' as const,value})),...actors.items.map(value=>({kind:'actor' as const,value}))];
  const openPerson=(person:Person)=>{listOffset.current=scrollPosition();window.history.pushState({...window.history.state,imagefindPersonDetail:person.id},'');setPersonId(person.id);scrollInstant()};
  return <div className="page actors-page">{personId?<>{detail?<PersonDetail key={detail.id+revision} person={detail} onBack={()=>window.history.back()} onRename={()=>setPersonEdit(detail)} onPlay={onPlay}/>:detailError?<div role="alert">{detailError}<button onClick={()=>setRevision(v=>v+1)}>重试</button></div>:<AsyncNotice label="正在读取人物…"/>}</>:<><PageHead title={PAGE_HEAD.people.title} subtitle={PAGE_HEAD.people.subtitle} back actions={<><button className="secondary" onClick={()=>visible[0]&&setPersonEdit(visible[0])} disabled={!visible.length}><Pencil/>管理人物</button><button className="primary" onClick={()=>setActorEdit('new')}><Plus/>添加演员</button></>}/><p className="note people-note"><ShieldCheck/>{PEOPLE_NOTE}</p>
    <WindowedPeople items={rows} render={row=><article role="button" tabIndex={0} aria-label={`${row.kind==='person'?'查看':'管理'} ${row.value.name}`} key={row.kind+row.value.id} onClick={()=>row.kind==='person'?openPerson(row.value):setActorEdit(row.value)} onKeyDown={event=>{if(event.key==='Enter'||event.key===' '){event.preventDefault();if(row.kind==='person')openPerson(row.value);else setActorEdit(row.value)}}}><span>{row.value.thumbnail_url?<img loading="lazy" decoding="async" src={appMediaUrl(row.value.thumbnail_url)} alt={row.value.name}/>:<UserCircle2/>}</span><h3>{row.value.name}</h3><p>{row.kind==='person'?`${row.value.face_count||0} 张已识别人脸`:`${row.value.video_count||0} 部相关视频`}</p></article>}/>
    {(persons.busy||actors.busy)&&<AsyncNotice compact label="正在加载人物…"/>}<AutoLoadMore hasMore={Boolean(persons.next)} busy={persons.busy} showLoading={false} error={persons.error} onLoad={persons.more} showEnd={false}/><AutoLoadMore hasMore={Boolean(actors.next)} busy={actors.busy} showLoading={false} error={actors.error} onLoad={actors.more} showEnd={false}/>{!rows.length&&!persons.busy&&!actors.busy&&!persons.error&&!actors.error&&<div className="empty"><Users/><h3>尚未识别到人物</h3></div>}<button type="button" className="text-link" onClick={onTasks}>查看识别任务 <ChevronRight/></button></>}
    {actorEdit&&<ActorEditor value={actorEdit==='new'?undefined:actorEdit} actors={actors.items} people={persons.items} onClose={()=>setActorEdit(null)} onSaved={()=>{setActorEdit(null);refreshed()}}/>}{personEdit&&<PersonEditor value={personEdit} people={persons.items} onClose={()=>setPersonEdit(null)} onSaved={saved}/>}
  </div>;
}
function ActorEditor({value,actors,people,onClose,onSaved}:{value?:Actor;actors:Actor[];people:Person[];onClose:()=>void;onSaved:()=>void}){
  const [name,setName]=useState(value?.name||"");const [aliases,setAliases]=useState(value?.aliases?.join("，")||"");const [personId,setPersonId]=useState(value?.person_id||"");const [mergeTarget,setMergeTarget]=useState("");const [error,setError]=useState("");
  async function save(event:FormEvent){event.preventDefault();try{await api(value?`/actors/${value.id}`:"/actors",{method:value?"PATCH":"POST",body:JSON.stringify({name,aliases:aliases.split(/[,，]/).map(item=>item.trim()).filter(Boolean),person_id:personId||null})});onSaved()}catch(reason){setError((reason as Error).message)}}
  async function merge(){if(!value||!mergeTarget)return;await api(`/actors/${mergeTarget}/merge`,{method:"POST",body:JSON.stringify({source_ids:[value.id]})});onSaved()}
  async function remove(){if(!value||!await appConfirm(`删除演员“${value.name}”`,"只会删除演员资料，影片文件不会删除。",true))return;await api(`/actors/${value.id}`,{method:"DELETE"});onSaved()}
  return <ModalBackdrop className="modal-backdrop"><form className="dialog" onSubmit={save}><header><div><p className="eyebrow">演员资料</p><h2>{value?"管理演员":"添加演员"}</h2></div><button type="button" className="icon-button" onClick={onClose}><X/></button></header><label>演员名称<input required value={name} onChange={event=>setName(event.target.value)}/></label><label>别名（逗号分隔）<input value={aliases} onChange={event=>setAliases(event.target.value)}/></label><PagedIdentitySelect kind="people" label="关联 AI 人物" value={personId} onChange={setPersonId} seed={people}/>{value&&<div className="management-row"><PagedIdentitySelect kind="actors" label="合并目标" value={mergeTarget} onChange={setMergeTarget} exclude={value.id} seed={actors}/><button type="button" onClick={merge}>合并</button><button type="button" className="danger-text" onClick={remove}>删除演员</button></div>}{error&&<div className="error"><AlertCircle/>{error}</div>}<footer><button type="button" className="secondary" onClick={onClose}>取消</button><button className="primary"><Pencil/>保存</button></footer></form></ModalBackdrop>;
}

function PersonEditor({value,onClose,onSaved}:{value:Person;people:Person[];onClose:()=>void;onSaved:(id?:string)=>void}){
  return <PersonManagement person={value} onClose={onClose} onSaved={onSaved}/>;
}

function ProfilePage({profile,preferences,onPreferences,onProfile,onLogout,onPlay,onBrowse,masked,accessMode}:{profile:Profile|null;preferences:Preferences;onPreferences:(value:Partial<Preferences>)=>void;onProfile:(value:Profile)=>void;onLogout:()=>void;onPlay:ListPlay;onBrowse:()=>void;masked:boolean;accessMode:AccessMode}){
  type ProfileTab="favorites"|"likes"|"history"|"account";
  const [tab,setTabState]=useState<ProfileTab>(()=>{const value=window.history.state?.profileTab||sessionStorage.getItem("imagefind:profile-tab");return ["favorites","likes","history","account"].includes(value)?value:"favorites"});
  const setTab=(value:ProfileTab)=>{setTabState(value);sessionStorage.setItem("imagefind:profile-tab",value);window.history.replaceState({...window.history.state,profileTab:value},"")};
  useEffect(()=>{const sync=()=>{const value=window.history.state?.profileTab||sessionStorage.getItem("imagefind:profile-tab");if(["favorites","likes","history","account"].includes(value))setTabState(value)};window.addEventListener("imagefind-profile-tab",sync);window.addEventListener("popstate",sync);return()=>{window.removeEventListener("imagefind-profile-tab",sync);window.removeEventListener("popstate",sync)}},[]);const [items,setItems]=useState<Video[]>([]);const [busy,setBusy]=useState(true);const [error,setError]=useState("");const [managing,setManaging]=useState(false);const [selected,setSelected]=useState<string[]>([]);
  const [editing,setEditing]=useState(false);
  const [nickname,setNickname]=useState(profile?.nickname||"");const [passwords,setPasswords]=useState({current_password:"",new_password:"",confirm:""});
  useEffect(()=>setNickname(profile?.nickname||""),[profile?.nickname]);
  const loadItems=useCallback(async()=>{if(tab==="account")return;const query={favorites:"?favorite=true&sort=favorited&limit=200",likes:"?liked=true&limit=200",history:"?played_only=true&sort=last_played&limit=200"}[tab];setBusy(true);try{setItems(await api<Video[]>(`/media${query}`));setError("")}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}},[tab]);
  useEffect(()=>{setManaging(false);setSelected([]);void loadItems()},[loadItems]);
  async function saveNickname(event:FormEvent){event.preventDefault();setError("");try{const value=await api<Profile>("/profile",{method:"PATCH",body:JSON.stringify({nickname})});onProfile(value);toast("昵称已更新")}catch(reason){setError((reason as Error).message)}}
  async function changePassword(event:FormEvent){event.preventDefault();setError("");if(passwords.new_password!==passwords.confirm)return setError("两次输入的新密码不一致");setBusy(true);try{await api("/profile/password",{method:"PATCH",body:JSON.stringify({current_password:passwords.current_password,new_password:passwords.new_password})});setCsrf("");onLogout()}catch(reason){setError((reason as Error).message)}finally{setBusy(false);setPasswords({current_password:"",new_password:"",confirm:""})}}
  async function cleanSelected(){if(!selected.length||!["favorites","likes","history"].includes(tab))return;const action=tab==="favorites"?"unfavorite":tab==="likes"?"unlike":"clear_history";const label=tab==="favorites"?"取消收藏":tab==="likes"?"取消喜欢":"清除观看记录";if(!await appConfirm(`${label} ${selected.length} 部影片`,tab==="history"?"会清除播放进度和最后观看时间，不会删除影片。":"影片文件和其他状态不会改变。",tab==="history"))return;setBusy(true);try{await api("/videos/state/bulk",{method:"PATCH",body:JSON.stringify({video_ids:selected,action})});setItems(current=>current.filter(item=>!selected.includes(item.id)));setSelected([]);setManaging(false);onProfile(await api<Profile>("/profile"));toast(`已${label}`)}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
  // 分段按原型（app.js L114）：收藏 / 喜欢 / 观看记录 —— 只有这三个。
  // 「概览」（统计 + 继续观看）与「个人资料」（账户表单）是正式版承载真实能力的额外视图，
  // 原型没有位置，因此不作为分段呈现：概览内容并入页头下方，「个人资料」由页头的
  // 「编辑资料」按钮进入（原型页头本身就有这个按钮）。
  // 分段严格按原型（app.js L114 profilePage）：收藏 / 喜欢 / 观看记录 —— 只有这三个。
  // 「个人资料」（昵称 + 密码 + 播放与隐私）是正式版承载的真实能力，原型没有对应结构，
  // 由页头那颗「编辑资料」按钮进入，不再占一个可见分段。
  const tabs:Array<[ProfileTab,string]>=[["favorites",PROFILE_TABS[0]],["likes",PROFILE_TABS[1]],["history",PROFILE_TABS[2]]];
  return <div className="page profile-page">
    {/* 页头按原型 profilePage：头像 + 昵称作为 h1 + 副标题 + 右侧「编辑资料」按钮。
        注意 h1 是**昵称**而不是"个人中心"（原型用 state.user）。 */}
    <header className="profile-head">
      <AvatarMark profile={profile} className="profile-avatar"/>
      <div className="grow">
        <h1>{profile?.nickname||"管理员"}</h1>

      </div>
      <button className="secondary" onClick={()=>setEditing(true)}><Pencil/>编辑资料</button>
    </header>
    {/* 原型 profilePage 的工具栏：左侧三个分段，右侧 muted 的「N 部视频」。 */}
    <div className="toolbar profile-toolbar">
      <nav className="tabs" aria-label="个人中心分段">{tabs.map(([key,label])=><button type="button" className={`tab ${tab===key?"active":""}`} aria-pressed={tab===key} key={key} onClick={()=>setTab(key)}>{label}</button>)}</nav>
      <span className="push muted profile-toolbar-count">{items.length} 部视频</span>
    </div>
    {error&&<div className="error banner"><AlertCircle/>{error}</div>}
    {["favorites","likes","history"].includes(tab)&&<section className="section profile-videos">{managing&&<div className="profile-selection-bar"><button className="secondary" onClick={()=>setSelected(selected.length===items.length?[]:items.map(item=>item.id))}>{selected.length===items.length?"取消全选":"全选"}</button><span>已选择 {selected.length} 部</span><button className="primary destructive" disabled={!selected.length||busy} onClick={cleanSelected}>{tab==="favorites"?"取消收藏":tab==="likes"?"取消喜欢":"清除记录"}</button><button className="secondary" onClick={()=>{setManaging(false);setSelected([])}}>完成</button></div>}{busy?<div className="loading"><RefreshCw className="spin"/></div>:items.length?<><div className="toolbar profile-manage-toolbar" hidden={managing}><button aria-label={managing?"完成":"批量管理"} className={managing?"secondary active":"secondary"} onClick={()=>{setManaging(!managing);setSelected([])}}>{managing?"完成":"批量管理"}</button></div><div className="video-grid">{items.map(video=><VideoCard key={video.id} video={video} onPlay={video=>onPlay(video,undefined,items)} hidden={masked} selecting={managing} selected={selected.includes(video.id)} onSelect={item=>setSelected(current=>current.includes(item.id)?current.filter(id=>id!==item.id):[...current,item.id])}/>)}</div></>:<div className="empty compact"><Film/><h3>{tab==="favorites"?"把喜欢的影像留在这里":"这里暂时没有影片"}</h3><button className="primary" onClick={onBrowse}><Film/>去浏览</button></div>}</section>}
    {(editing||tab==="account")&&<Sheet title="编辑个人资料" className="form-sheet profile-edit-sheet" onClose={()=>{setEditing(false);if(tab==="account")setTab("favorites")}}><div className="profile-forms"><form className="panel" onSubmit={saveNickname}><h2><UserCircle2/>个人资料</h2><label>昵称<input minLength={1} maxLength={60} value={nickname} onChange={event=>setNickname(event.target.value)}/></label><button className="primary">保存昵称</button></form><section className="panel"><h2><Play/>播放与隐私</h2><div className="preference-list"><PreferenceSwitch title="自动播放下一部" description="影片结束后继续推荐列表" checked={preferences.autoplay} onChange={value=>onPreferences({autoplay:value})}/><PreferenceSwitch title="默认遮罩封面" description="登录后在当前管理员偏好中生效" checked={preferences.mask_covers} onChange={value=>onPreferences({mask_covers:value})}/><ThemeSelector value={preferences.theme} onChange={value=>onPreferences({theme:value})}/></div></section><form className="panel password-panel" onSubmit={changePassword}><h2><KeyRound/>{accessMode==="gateway"?"修改 ImageFind 回退密码":"修改管理员密码"}</h2><label>{accessMode==="gateway"?"当前回退密码":"当前密码"}<input type="password" value={passwords.current_password} onChange={event=>setPasswords({...passwords,current_password:event.target.value})}/></label><label>新密码<input type="password" minLength={10} value={passwords.new_password} onChange={event=>setPasswords({...passwords,new_password:event.target.value})}/></label><label>确认新密码<input type="password" minLength={10} value={passwords.confirm} onChange={event=>setPasswords({...passwords,confirm:event.target.value})}/></label><p className="muted">{accessMode==="gateway"?"此密码用于直接 Web/API 入口，不会修改飞牛密码。修改后会撤销全部 ImageFind 会话。":"修改后会撤销所有设备上的登录会话，并要求重新登录。"}</p><button className="primary" disabled={busy}><KeyRound/>修改并重新登录</button></form></div></Sheet>}
  </div>
}

function collectionGroups(items:CollectionTreeItem[],depth=0):Array<{item:CollectionTreeItem;depth:number}>{
  const result:Array<{item:CollectionTreeItem;depth:number}>=[];
  for(const item of items){if(item.kind!=="group")continue;result.push({item,depth});result.push(...collectionGroups(item.children||[],depth+1))}
  return result;
}
function collectionItemById(items:CollectionTreeItem[],id:string):CollectionTreeItem|undefined{
  for(const item of items){if(item.id===id)return item;const child=collectionItemById(item.children||[],id);if(child)return child}
}
function collectionSiblings(items:CollectionTreeItem[],parentId:string|null):CollectionTreeItem[]{
  if(parentId===null)return items;const parent=collectionItemById(items,parentId);return parent?.children||[];
}

function CollectionsPage({collections,allVideos,groups,reload,onPlay,route,onRoute}:{collections:CollectionItem[];allVideos:Video[];groups:TagGroup[];reload:()=>Promise<void>;onPlay:ListPlay;route:CollectionRoute;onRoute:(route:CollectionRoute,replace?:boolean)=>void}){
  const active=route.id||"";const managing=route.mode==="manage";
  const [detail,setDetail]=useState<CollectionDetail|null>(null);
  const [selected,setSelected]=useState<string[]>([]);
  const [adding,setAdding]=useState(false);
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState("");
  const [rulesOpen,setRulesOpen]=useState(false);const [ruleTagIds,setRuleTagIds]=useState<string[]>([]);const [rulesLoading,setRulesLoading]=useState(false);
  const [collapsed,setCollapsed]=useState<string[]>([]);const [addParent,setAddParent]=useState("");const [moving,setMoving]=useState<CollectionTreeItem|null>(null);
  const dragged=useRef("");
  const loadDetail=useCallback(async(id=active)=>{
    if(!id){setDetail(null);return}
    setDetail(null);
    try{setDetail(normalizeCollectionDetail(await api<CollectionDetail>(`/collections/${id}?media_type=all`)));setError("")}
    catch(reason){setError((reason as Error).message);setDetail(null)}
  },[active]);
  useEffect(()=>{void loadDetail()},[loadDetail]);
  useEffect(()=>{if(route.mode==="detail"&&!active)onRoute({mode:"index"},true)},[active,onRoute,route.mode]);
  useEffect(()=>{if(!managing||!active){setRuleTagIds([]);setRulesOpen(false);return}setRulesLoading(true);api<TagItem[]>(`/collections/${active}/tags`).then(rows=>setRuleTagIds(rows.map(row=>row.id))).catch(reason=>setError((reason as Error).message)).finally(()=>setRulesLoading(false))},[active,managing]);
  useEffect(()=>{if(active&&!collections.some(item=>item.id===active)){onRoute({mode:managing?"manage":"index"},true);setDetail(null)}},[active,collections,managing,onRoute]);

  const [newCollection,setNewCollection]=useState(false);
  const [collectionDraft,setCollectionDraft]=useState({name:"",description:""});
  function create(){setCollectionDraft({name:"",description:""});setNewCollection(true)}
  async function submitCollection(event:FormEvent){
    event.preventDefault();if(!collectionDraft.name.trim()||busy)return;setBusy(true);
    try{const value=await api<CollectionItem>("/collections",{method:"POST",body:JSON.stringify({name:collectionDraft.name.trim(),description:collectionDraft.description.trim()})});setNewCollection(false);await reload();onRoute({mode:"manage",id:value.id},true);toast("合集已创建")}
    catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  const createDialog=newCollection&&<Sheet title="新建合集" className="form-sheet collection-create-sheet" onClose={()=>setNewCollection(false)}><form onSubmit={submitCollection}><label>合集名称<input autoFocus required maxLength={120} value={collectionDraft.name} onChange={event=>setCollectionDraft({...collectionDraft,name:event.target.value})} placeholder="给这段影像一个名字"/></label><label>简介<textarea rows={3} maxLength={2000} value={collectionDraft.description} onChange={event=>setCollectionDraft({...collectionDraft,description:event.target.value})} placeholder="写一句话，记录这个合集"/></label>{error&&<p className="error" role="alert">{error}</p>}<footer className="sheet-actions"><button type="button" className="secondary" onClick={()=>setNewCollection(false)}>取消</button><button className="primary" disabled={busy||!collectionDraft.name.trim()}>创建合集</button></footer></form></Sheet>;
  async function rename(){
    if(!detail)return;const name=await appPrompt("重命名合集",detail.name);if(!name?.trim()||name.trim()===detail.name)return;
    try{await api(`/collections/${detail.id}`,{method:"PATCH",body:JSON.stringify({name:name.trim()})});await reload();await loadDetail(detail.id);toast("合集已重命名")}
    catch(reason){setError((reason as Error).message)}
  }
  async function editDescription(){
    if(!detail)return;const description=await appPrompt("编辑合集简介",detail.description||"","可以留空");if(description===null)return;
    try{await api(`/collections/${detail.id}`,{method:"PATCH",body:JSON.stringify({description})});await reload();await loadDetail(detail.id);toast("合集简介已更新")}
    catch(reason){setError((reason as Error).message)}
  }
  async function dissolve(){
    if(!detail||!await appConfirm(`解散“${detail.name}”`,`${detail.video_count} 项媒体会移出合集，但不会删除影片文件。`,true))return;
    try{await api(`/collections/${detail.id}`,{method:"DELETE"});setDetail(null);await reload();onRoute({mode:"manage"},true);toast("合集已解散")}
    catch(reason){setError((reason as Error).message)}
  }
  async function addSelected(){
    if(!detail||!selected.length)return;setBusy(true);
    try{await api(`/collections/${detail.id}/videos`,{method:"POST",body:JSON.stringify({video_ids:selected,parent_id:addParent||null})});setSelected([]);setAdding(false);await reload();await loadDetail(detail.id);toast(`已加入 ${selected.length} 项媒体`)}
    catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  async function remove(video:Video){
    if(!detail)return;
    try{await api(`/collections/${detail.id}/videos/${video.id}`,{method:"DELETE"});await reload();await loadDetail(detail.id);toast("已移出合集")}
    catch(reason){setError((reason as Error).message)}
  }
  async function setCover(video:Video){
    if(!detail)return;
    try{await api(`/collections/${detail.id}`,{method:"PATCH",body:JSON.stringify({cover_video_id:video.id})});await reload();await loadDetail(detail.id);toast("已设为合集封面")}
    catch(reason){setError((reason as Error).message)}
  }
  function toggleRule(group:TagGroup,tagId:string){setRuleTagIds(current=>{if(current.includes(tagId))return current.filter(id=>id!==tagId);const retained=group.selection_mode==="single"?current.filter(id=>!group.tags.some(tag=>tag.id===id)):current;return [...retained,tagId]})}
  async function saveRules(){if(!detail)return;setBusy(true);try{const value=await api<{applied:number}>(`/collections/${detail.id}/tags`,{method:"PUT",body:JSON.stringify({tag_ids:ruleTagIds})});setRulesOpen(false);await reload();await loadDetail(detail.id);toast(`默认分类已应用到 ${value.applied} 项媒体`)}catch(reason){setError((reason as Error).message)}finally{setBusy(false)}}
  async function addGroup(parentId:string|null=null){
    if(!detail)return;const name=await appPrompt(parentId?"新建子分组":"新建分组","","可以使用章节、小节或任何适合内容的名称");if(!name?.trim())return;
    try{await api(`/collections/${detail.id}/groups`,{method:"POST",body:JSON.stringify({name:name.trim(),parent_id:parentId})});await loadDetail(detail.id);toast("分组已创建")}
    catch(reason){setError((reason as Error).message)}
  }
  async function renameGroup(item:CollectionTreeItem){
    if(!detail)return;const name=await appPrompt("重命名分组",item.name||"");if(!name?.trim()||name.trim()===item.name)return;
    try{await api(`/collections/${detail.id}/groups/${item.id}`,{method:"PATCH",body:JSON.stringify({name:name.trim()})});await loadDetail(detail.id);toast("分组已重命名")}
    catch(reason){setError((reason as Error).message)}
  }
  async function removeGroup(item:CollectionTreeItem){
    if(!detail||!await appConfirm(`删除“${item.name}”`,"其中的媒体和子分组会提升到上一级，不会删除任何媒体。",true))return;
    try{await api(`/collections/${detail.id}/groups/${item.id}`,{method:"DELETE"});await loadDetail(detail.id);toast("分组已删除，内容已提升")}
    catch(reason){setError((reason as Error).message)}
  }
  async function moveItem(item:CollectionTreeItem,parentId:string|null,position:number){
    if(!detail)return;
    try{await api(`/collections/${detail.id}/items/${item.id}/move`,{method:"PATCH",body:JSON.stringify({parent_id:parentId,position})});setMoving(null);await loadDetail(detail.id)}
    catch(reason){setError((reason as Error).message)}
  }
  function shiftItem(item:CollectionTreeItem,direction:-1|1){if(!detail)return;const parent=item.parent_id||null;const siblings=collectionSiblings(detail.items,parent);const index=siblings.findIndex(value=>value.id===item.id);const target=index+direction;if(index<0||target<0||target>=siblings.length)return;void moveItem(item,parent,target)}
  function dropItem(event:ReactDragEvent<HTMLElement>,target:CollectionTreeItem,inside=false){event.preventDefault();if(!detail||!dragged.current||dragged.current===target.id)return;const source=collectionItemById(detail.items,dragged.current);if(!source)return;const parent=inside&&target.kind==="group"?target.id:target.parent_id||null;const siblings=collectionSiblings(detail.items,parent);const position=inside&&target.kind==="group"?siblings.length:Math.max(0,siblings.findIndex(item=>item.id===target.id));dragged.current="";void moveItem(source,parent,position)}
  const candidates=allVideos.filter(video=>!detail?.videos.some(item=>item.id===video.id));
  function renderManageNodes(nodes:CollectionTreeItem[],depth=0):ReactNode{
    if(!detail)return null;
    return nodes.map((item,index)=>{
      const indent={"--collection-depth":depth} as CSSProperties;
      if(item.kind==="group"){
        const closed=collapsed.includes(item.id);
        return <div className="collection-tree-branch" key={item.id}><article className="collection-group-row" style={indent} draggable onDragStart={()=>{dragged.current=item.id}} onDragOver={event=>event.preventDefault()} onDrop={event=>dropItem(event,item,true)}><button className="collection-group-toggle" aria-expanded={!closed} onClick={()=>setCollapsed(current=>current.includes(item.id)?current.filter(id=>id!==item.id):[...current,item.id])}><ChevronRight/><Folder/><span><strong>{item.name}</strong><small>{item.video_count||0} 部 · {formatTime(item.duration_ms)}</small></span></button><div className="collection-row-actions"><button aria-label="上移分组" disabled={index===0} onClick={()=>shiftItem(item,-1)}><ArrowUp/></button><button aria-label="下移分组" disabled={index===nodes.length-1} onClick={()=>shiftItem(item,1)}><ArrowDown/></button><button onClick={()=>addGroup(item.id)}><FolderPlus/>子分组</button><button onClick={()=>setMoving(item)}>移动</button><button onClick={()=>renameGroup(item)}><Pencil/>重命名</button><button className="danger-text" onClick={()=>removeGroup(item)}><Trash2/>删除</button></div></article>{!closed&&<div className="collection-tree-children">{renderManageNodes(item.children||[],depth+1)}{!(item.children||[]).length&&<button className="collection-tree-empty" onClick={()=>addGroup(item.id)}><Plus/>在“{item.name}”中新建子分组</button>}</div>}</div>;
      }
      const video=item.video||allVideos.find(value=>value.id===item.video_id);if(!video)return null;const title=mediaTitle(video);
      return <article className="collection-video-row" style={indent} draggable key={item.id} onDragStart={()=>{dragged.current=item.id}} onDragOver={event=>event.preventDefault()} onDrop={event=>dropItem(event,item)}><span className="collection-drag"><GripVertical/><b>{index+1}</b></span><button className="collection-video-cover" onClick={()=>onPlay(video)}><Thumb src={video.thumbnail_url||video.preview_url} title={title}/><i>{isImageMedia(video)?"图片":formatTime(video.duration_ms)}</i></button><div><strong>{title}</strong><small>{item.path.length?item.path.join(" / "):"未分组"}</small>{detail.cover_video_id===video.id&&<b>合集封面</b>}</div><div className="collection-row-actions"><button aria-label="上移" disabled={index===0} onClick={()=>shiftItem(item,-1)}><ArrowUp/></button><button aria-label="下移" disabled={index===nodes.length-1} onClick={()=>shiftItem(item,1)}><ArrowDown/></button><button onClick={()=>setMoving(item)}>移动</button><button onClick={()=>setCover(video)}>设为封面</button><button className="danger-text" onClick={()=>remove(video)}>移出</button></div></article>;
    });
  }
  function renderPreviewNodes(nodes:CollectionTreeItem[],depth=0):ReactNode{
    return nodes.map((item,index)=>{
      const indent={"--collection-depth":depth} as CSSProperties;
      if(item.kind==="group"){
        const closed=collapsed.includes(item.id);
        return <section className="collection-preview-branch" key={item.id}><button className="collection-preview-group" style={indent} aria-expanded={!closed} onClick={()=>setCollapsed(current=>current.includes(item.id)?current.filter(id=>id!==item.id):[...current,item.id])}><ChevronRight/><Folder/><span><strong>{item.name}</strong><small>{item.video_count||0} 项媒体 · {formatTime(item.duration_ms)}</small></span></button>{!closed&&<div className="collection-preview-children">{renderPreviewNodes(item.children||[],depth+1)}</div>}</section>;
      }
      const video=item.video||allVideos.find(value=>value.id===item.video_id);if(!video)return null;const title=mediaTitle(video);
      return <button className="collection-preview-video" style={indent} key={item.id} onClick={()=>onPlay(video,undefined,detail?.videos)} aria-label={`${isImageMedia(video)?"查看图片":"播放"} ${title}`}><span className="collection-preview-index">{index+1}</span><span className="collection-preview-cover"><Thumb src={video.thumbnail_url||video.preview_url} title={title}/><i>{isImageMedia(video)?"图片":formatTime(video.duration_ms)}</i></span><span className="collection-preview-copy"><strong>{title}</strong><small>{item.path.length?item.path.join(" / "):"合集根级"}</small></span>{isImageMedia(video)?<ImageIcon className="collection-preview-play"/>:<Play className="collection-preview-play"/>}</button>;
    });
  }
  function orderedVideos(nodes:CollectionTreeItem[]):Video[]{
    const result:Video[]=[];
    for(const item of nodes){if(item.kind==="group")result.push(...orderedVideos(item.children||[]));else{const video=item.video||allVideos.find(value=>value.id===item.video_id);if(video?.available)result.push(video)}}
    return result;
  }
  const playableVideos=detail?orderedVideos(detail.items):[];
  const firstPlayable=playableVideos[0]||detail?.videos.find(video=>video.available);
  if(route.mode==="index")return <div className="page series-page collections-page collections-browser">{createDialog}
    <PageHead title={PAGE_HEAD.collections.title} subtitle={PAGE_HEAD.collections.subtitle} actions={<><button className="secondary collection-manage-entry" onClick={()=>onRoute({mode:"manage"})}><Settings/>管理合集</button><button className="primary" onClick={()=>void create()}><Plus/>{PAGE_ACTIONS.newCollection}</button></>}/>
    {/* 原型（app.js L108）：`.collection-grid` 里每张卡是**封面铺满 + 底部渐变**，
        名称与「N 项媒体 · 一句话介绍」压在左下、箭头压右下 —— 不是「封面在上、
        信息在下的普通卡片」。 */}
    <div className="collection-grid">{collections.map(item=><button className="collection" key={item.id} onClick={()=>onRoute({mode:"detail",id:item.id})}><Thumb src={item.thumbnail_url} title={item.name}/><div><h3>{item.name}</h3><p>{item.video_count} 项媒体{item.description?` · ${item.description}`:""}</p><ChevronRight/></div></button>)}</div>
    {!collections.length&&<div className="empty"><Boxes/><h3>还没有合集</h3><button className="primary" onClick={()=>void create()}><Plus/>{PAGE_ACTIONS.newCollection}</button></div>}
    {/* 最近收录：原型（app.js L108）在合集总览之后还有一个「最近收录」区块，
        右侧链到资料库。正式版用真实的最近影片，没有影片时整个区块不渲染。 */}
    {allVideos.length>0&&<section className="section collection-recent">
      <div className="section-head"><h2>{SECTIONS.recentlyAdded.title}</h2><button className="text-link" onClick={()=>onRoute({mode:"manage"})}>{PAGE_ACTIONS.browseLibrary}<ChevronRight/></button></div>
      <div className="video-grid">{allVideos.slice(0,4).map(video=><VideoCard key={video.id} video={video} onPlay={video=>onPlay(video,undefined,detail?.videos||allVideos)} hidden={false}/>)}</div>
    </section>}
  </div>;
  if(route.mode==="detail")return <div className="page series-page collections-page collection-preview-page">
    <header className="collection-preview-nav"><button className="icon-button" aria-label="返回合集列表" onClick={()=>window.history.back()}><ArrowLeft/></button><span>合集详情</span><button className="secondary" onClick={()=>onRoute({mode:"manage",id:active})}><Settings/>管理合集</button></header>
    {error&&<div className="error banner"><AlertCircle/>{error}</div>}
    {detail?<><section className="collection-preview-hero"><span><Thumb src={detail.thumbnail_url} title={detail.name} loading="eager"/></span><div><h1>{detail.name}</h1><p>{detail.description||"这个合集还没有简介。"}</p><small>{detail.video_count} 项媒体 · 总时长 {detail.duration_ms?formatTime(detail.duration_ms):"待识别"}</small></div><button className="primary" disabled={!firstPlayable} onClick={()=>firstPlayable&&onPlay(firstPlayable,undefined,playableVideos.length?playableVideos:detail.videos)}><Play fill="currentColor"/>浏览合集</button></section><section className="collection-preview-directory"><header><div><h2>合集内容</h2><p>按章节顺序浏览媒体</p></div><span>{detail.video_count} 部</span></header><div>{detail.items.some(item=>item.kind==="group")?renderPreviewNodes(detail.items):<div className="video-grid">{detail.videos.map(video=><VideoCard key={video.id} video={video} onPlay={video=>onPlay(video,undefined,detail?.videos||allVideos)} hidden={false}/>)}</div>}{!detail.items.length&&<div className="empty compact"><Boxes/><h3>合集还是空的</h3><p>进入管理模式添加媒体。</p></div>}</div></section></>:error?<div className="empty compact collection-preview-error"><AlertCircle/><h3>合集读取失败</h3><p>{error}</p><button className="secondary" onClick={()=>void loadDetail()}><RefreshCw/>重新加载</button></div>:<div className="loading"><RefreshCw className="spin"/><p>正在读取合集…</p></div>}
  </div>;
  return <div className="page series-page collections-page collections-manager">{createDialog}
    <PageHead title="管理合集" subtitle="编辑合集资料、默认分类、章节层级和播放顺序。" back actions={<><button className="primary" onClick={create}><Plus/>{PAGE_ACTIONS.newCollection}</button><button className="secondary" onClick={()=>window.history.back()}><CheckCircle2/>完成</button></>}/>
    {error&&<div className="error banner"><AlertCircle/>{error}</div>}
    <div className="series-layout collection-layout"><aside className="series-list collection-list"><button className={!active?"active":""} onClick={()=>{onRoute({mode:"manage"},true);setAdding(false);setSelected([])}}><Boxes/><span><strong>全部合集</strong><small>{collections.length} 个合集</small></span></button>{collections.map(item=><button className={active===item.id?"active":""} key={item.id} onClick={()=>{onRoute({mode:"manage",id:item.id},true);setAdding(false);setSelected([])}}><span className="series-thumb"><Thumb src={item.thumbnail_url} title={item.name}/></span><span><strong>{item.name}</strong><small>{item.video_count} 部 · {formatTime(item.duration_ms)}</small></span></button>)}</aside>
      <section className="series-content collection-content">{active?detail?<>
        <header className="collection-hero"><span><Thumb src={detail.thumbnail_url} title={detail.name} loading="eager"/></span><div><p className="eyebrow">合集详情</p><h2>{detail.name}</h2><p>{detail.description||"这个合集还没有简介。"}</p><small>{detail.video_count} 项媒体 · 总时长 {formatTime(detail.duration_ms)}</small></div><div><button className={`secondary ${rulesOpen?"active":""}`} onClick={()=>setRulesOpen(!rulesOpen)}><Tags/>默认分类</button><button className="secondary" onClick={rename}><Pencil/>重命名</button><button className="secondary" onClick={editDescription}><Share2/>简介</button><button className="danger-text" onClick={dissolve}><Trash2/>解散</button></div></header>
        {rulesOpen&&<section className="collection-tag-rules"><header><div><strong>合集默认分类</strong><small>立即补充现有视频，之后加入的视频也会自动继承；取消规则不会删除视频已有分类。</small></div></header>{rulesLoading?<AsyncNotice compact label="正在读取默认分类…"/>:<div>{groups.filter(group=>group.tags.length).map(group=><fieldset key={group.id}><legend>{group.name}<small>{group.selection_mode==="single"?"单选":"多选"}</small></legend><div>{group.tags.map(tag=><button type="button" className={ruleTagIds.includes(tag.id)?"active":""} aria-pressed={ruleTagIds.includes(tag.id)} key={tag.id} onClick={()=>toggleRule(group,tag.id)}>{ruleTagIds.includes(tag.id)&&<CheckCircle2/>}{tag.name}</button>)}</div></fieldset>)}</div>}<footer><span>已选择 {ruleTagIds.length} 个分类</span><button className="primary" disabled={busy||rulesLoading} onClick={saveRules}>{busy?<RefreshCw className="spin"/>:<CheckCircle2/>}保存并应用</button></footer></section>}
        <div className="collection-toolbar"><div><strong>合集目录</strong><span>按目录顺序浏览</span></div><div><button className="secondary" onClick={()=>addGroup(null)}><FolderPlus/>新建分组</button><button className={adding?"secondary active":"primary"} onClick={()=>{setAdding(!adding);setSelected([])}}>{adding?<X/>:<ListPlus/>}{adding?"关闭选择":"添加媒体"}</button></div></div>
        {adding&&<section className="collection-add-panel"><header><strong>选择要加入的影片</strong><span>从其他合集选择时会自动移动到当前合集</span><label>加入到<Select value={addParent} onChange={event=>setAddParent(event.target.value)}><option value="">合集根级（未分组）</option>{collectionGroups(detail.items).map(({item,depth})=><option key={item.id} value={item.id}>{"　".repeat(depth)}{item.name}</option>)}</Select></label></header><div className="collection-candidates">{candidates.map(video=><label key={video.id}><input type="checkbox" aria-label={`选择 ${video.title}`} checked={selected.includes(video.id)} onChange={event=>setSelected(current=>event.target.checked?[...current,video.id]:current.filter(id=>id!==video.id))}/><span><Thumb src={video.thumbnail_url||video.preview_url} title={video.title}/></span><div><strong>{video.title}</strong><small>{video.collection_name?`当前在“${video.collection_name}”`:`${video.catalog_code||"未加入合集"}`}</small></div></label>)}</div><footer><span>已选择 {selected.length} 部</span><button className="primary" disabled={!selected.length||busy} onClick={addSelected}>{busy?<RefreshCw className="spin"/>:<Plus/>}加入当前层级</button></footer></section>}
        <div className="collection-video-list collection-tree">{renderManageNodes(detail.items)}{!detail.items.length&&<div className="empty compact"><Boxes/><h3>合集还是空的</h3><button className="primary" onClick={()=>setAdding(true)}><Plus/>添加媒体</button></div>}</div>
      </>:<div className="loading"><RefreshCw className="spin"/><p>正在读取合集…</p></div>:<div className="collection-overview">{collections.map(item=><button className="collection-overview-card" key={item.id} onClick={()=>onRoute({mode:"manage",id:item.id},true)}><span><Thumb src={item.thumbnail_url} title={item.name}/><i>{item.video_count} 部</i></span><h2>{item.name}</h2><p>{item.description||"暂无简介"}</p><small>总时长 {formatTime(item.duration_ms)}</small></button>)}{!collections.length&&<div className="empty"><Boxes/><h3>还没有合集</h3><button className="primary" onClick={create}><Plus/>创建第一个合集</button></div>}</div>}</section>
    </div>{moving&&detail&&<ModalBackdrop className="modal-backdrop collection-move-backdrop" onMouseDown={event=>{if(event.target===event.currentTarget)setMoving(null)}}><section className="dialog collection-move-dialog" role="dialog" aria-modal="true"><header><div><p className="eyebrow">移动项目</p><h2>移动“{moving.name||moving.video?.title||"视频"}”</h2></div><button className="icon-button" onClick={()=>setMoving(null)}><X/></button></header><div className="collection-move-list"><button onClick={()=>moveItem(moving,null,detail.items.length)}><Folder/><span><strong>{detail.name}</strong><small>合集根级（未分组）</small></span></button>{collectionGroups(detail.items).map(({item,depth})=>{const disabled=item.id===moving.id||(moving.kind==="group"&&Boolean(collectionItemById(moving.children||[],item.id)));return <button disabled={disabled} style={{paddingLeft:14+depth*18}} key={item.id} onClick={()=>moveItem(moving,item.id,(item.children||[]).length)}><Folder/><span><strong>{item.name}</strong><small>{item.video_count||0} 项媒体</small></span></button>})}</div></section></ModalBackdrop>}
  </div>
}

function BackupPanel(){
  const [detailsOpen,setDetailsOpen]=useState(false);
  const [status,setStatus]=useState<BackupStatus|null>(null);const [statusError,setStatusError]=useState("");
  const [scope,setScope]=useState<"keys"|"full">("full");const [exportPassword,setExportPassword]=useState("");const [exportConfirm,setExportConfirm]=useState("");
  const [exportBusy,setExportBusy]=useState(false);const [exportError,setExportError]=useState("");const [exports,setExports]=useState<BackupExport[]|null>(null);const [downloading,setDownloading]=useState("");
  const [restoreFile,setRestoreFile]=useState<File|null>(null);const [restorePassword,setRestorePassword]=useState("");const [restoreConfirmed,setRestoreConfirmed]=useState(false);
  const [restoreBusy,setRestoreBusy]=useState(false);const [restoreError,setRestoreError]=useState("");const [restoreResult,setRestoreResult]=useState<BackupResult|null>(null);const restoreInput=useRef<HTMLInputElement>(null);
  // 形状校验：/backups/status 若不是对象（例如返回数组），
  // 后续 Object.entries(status.blockers) 会抛错并连带整个设置页白屏。
  const loadStatus=useCallback(()=>api<BackupStatus>("/backups/status").then(value=>{
    if(!value||typeof value!=="object"||Array.isArray(value))throw new Error("备份状态响应格式不正确");
    setStatus({...value,blockers:value.blockers&&typeof value.blockers==="object"?value.blockers:{},business_counts:value.business_counts&&typeof value.business_counts==="object"?value.business_counts:{}});
    setStatusError("");
  }).catch(reason=>setStatusError((reason as Error).message)),[]);
  const loadExports=useCallback(()=>api<BackupExport[]>("/backups").then(setExports).catch(reason=>setExportError((reason as Error).message)),[]);
  useEffect(()=>{loadStatus();loadExports()},[loadStatus,loadExports]);
  useEffect(()=>{
    if(!exports?.some(item=>item.status==="queued"||item.status==="running"))return;
    const timer=window.setInterval(loadExports,2000);return()=>window.clearInterval(timer);
  },[exports,loadExports]);
  async function exportFile(event:FormEvent){
    event.preventDefault();setExportError("");
    if(exportPassword!==exportConfirm){setExportError("两次输入的备份密码不一致");return}
    if(exportPassword.length<10){setExportError("备份密码至少需要 10 个字符");return}
    setExportBusy(true);
    try{const value=await api<BackupExport>("/backups",{method:"POST",body:JSON.stringify({scope,password:exportPassword})});setExports(current=>[value,...(current||[])]);toast("备份任务已提交，可离开此页面后台生成")}
    catch(reason){setExportError((reason as Error).message)}
    finally{setExportBusy(false);setExportPassword("");setExportConfirm("")}
  }
  async function downloadExport(item:BackupExport){
    setDownloading(item.id);setExportError("");
    try{await downloadGeneratedBackup(item.id)}catch(reason){setExportError((reason as Error).message)}finally{setDownloading("")}
  }
  async function restoreFileNow(event:FormEvent){
    event.preventDefault();setRestoreError("");setRestoreResult(null);
    if(!restoreFile)return setRestoreError("请选择 .ifbackup 备份文件");
    if(!status?.can_restore)return setRestoreError("当前系统不是空系统，无法恢复备份");
    if(!restoreConfirmed)return setRestoreError("请先勾选恢复确认");
    setRestoreBusy(true);
    try{const value=await restoreBackup<BackupResult>(restoreFile,restorePassword,true);setRestoreResult(value);setRestoreFile(null);setRestoreConfirmed(false);if(restoreInput.current)restoreInput.current.value="";await loadStatus()}
    catch(reason){setRestoreError((reason as Error).message)}
    finally{setRestoreBusy(false);setRestorePassword("")}
  }
  const blockerNames:Record<string,string>={sources:"来源",videos:"影片",people:"AI 人物",actors:"演员",tags:"标签"};
  const countNames:Record<string,string>={sources:"来源",videos:"影片",tag_groups:"分类组",tags:"标签",actors:"演员",video_metadata:"影片资料",video_actors:"影片演员关系",video_tags:"影片标签关系",video_state:"收藏与进度",settings:"偏好与镜像配置"};
  return <section className="panel backup-panel"><h2><ShieldCheck/>系统备份与恢复</h2><button className="secondary backup-detail-entry" onClick={()=>setDetailsOpen(true)}>查看备份详情</button>{detailsOpen&&<Sheet title="备份详情" className="form-sheet" onClose={()=>setDetailsOpen(false)}><p className="sheet-intro">备份包含媒体资料、分类与标签、合集、收藏和观看进度、来源配置；媒体文件与 AI 模型保留在原位置。</p><dl className="detail-fields">{Object.entries(status?.business_counts||{}).map(([key,value])=><div key={key}><dt>{countNames[key]||key}</dt><dd>{String(value)}</dd></div>)}</dl><p className="muted">备份使用独立密码加密。恢复入口与完整的安全检查位于当前备份设置页。</p><footer className="sheet-actions"><button className="primary" onClick={()=>setDetailsOpen(false)}>知道了</button></footer></Sheet>}<p className="muted">生成单一加密文件。备份密码独立于管理员密码，忘记后无法解密；不会包含管理员、会话、API Token、媒体文件、模型或 AI 索引。</p>
    <div className={`backup-readiness ${status?.can_restore?"ready":"blocked"}`}>{statusError?<><AlertCircle/>{statusError}</>:!status?<><RefreshCw className="spin"/>正在检查恢复条件…</>:status.can_restore?<><CheckCircle2/><span><strong>当前是空系统，可以恢复</strong><small>现有管理员和 API Token 会保留，不会被备份覆盖。</small></span></>:<><AlertCircle/><span><strong>当前系统已有业务数据，不能恢复</strong><small>{Object.entries(status.blockers&&typeof status.blockers==="object"?status.blockers:{}).map(([key,value])=>`${blockerNames[key]||key} ${value}`).join(" · ")}</small></span></>}</div>
    <div className="backup-columns"><form className="backup-action" onSubmit={exportFile}><header><Download/><span><strong>导出加密备份</strong><small>所有备份都包含来源登录凭据与 rclone crypt 密钥。</small></span></header>
      <fieldset className="backup-scope"><legend>备份范围</legend><label><input type="radio" name="backup-scope" checked={scope==="full"} onChange={()=>setScope("full")}/><span><strong>完整备份</strong><small>密钥、来源、影片身份和全部用户元数据</small></span></label><label><input type="radio" name="backup-scope" checked={scope==="keys"} onChange={()=>setScope("keys")}/><span><strong>仅密钥与来源</strong><small>适合只迁移本地、WebDAV 与 AList 连接配置</small></span></label></fieldset>
      <label>独立备份密码<input type="password" autoComplete="new-password" minLength={10} maxLength={256} value={exportPassword} onChange={event=>setExportPassword(event.target.value)} placeholder="10–256 个字符"/></label><label>确认备份密码<input type="password" autoComplete="new-password" minLength={10} maxLength={256} value={exportConfirm} onChange={event=>setExportConfirm(event.target.value)}/></label>
      <button className="primary backup-submit" disabled={exportBusy}>{exportBusy?<RefreshCw className="spin"/>:<Download/>}{exportBusy?"正在提交…":"后台生成备份"}</button>
      <div className="backup-history"><header><strong>最近生成记录</strong><button type="button" className="icon-button" aria-label="刷新备份记录" onClick={loadExports}><RefreshCw/></button></header>{exports===null?<AsyncNotice compact label="正在读取备份记录…"/>:exports.length?exports.map(item=><article className={item.status} key={item.id}><span className="backup-state-icon">{item.status==="completed"?<CheckCircle2/>:item.status==="failed"?<AlertCircle/>:<RefreshCw className="spin"/>}</span><div><strong>{item.filename||`${item.scope==="full"?"完整":"密钥与来源"}备份`}</strong><small>{item.status==="queued"?"等待后台任务开始":item.status==="running"?"正在加密并生成":item.status==="failed"?item.error||"生成失败":`${formatSize(item.size_bytes||0)} · 7 天内可下载`}</small></div>{item.status==="completed"&&<button type="button" className="secondary" disabled={downloading===item.id} onClick={()=>downloadExport(item)}>{downloading===item.id?<RefreshCw className="spin"/>:<Download/>}{downloading===item.id?"准备中":"下载"}</button>}</article>):<p className="muted">还没有后台备份记录。</p>}</div>{exportError&&<div className="error"><AlertCircle/>{exportError}</div>}
    </form><form className="backup-action" onSubmit={restoreFileNow}><header><Upload/><span><strong>恢复到这台设备</strong><small>只允许恢复到没有来源、影片、人物、演员或用户标签的系统。</small></span></header>
      <label className="backup-file-picker"><Upload/><span><strong>{restoreFile?.name||"选择 .ifbackup 文件"}</strong><small>{restoreFile?formatSize(restoreFile.size):`最大 ${formatSize(status?.max_upload_bytes||2*1024**3)}`}</small></span><input ref={restoreInput} type="file" accept=".ifbackup,application/vnd.imagefind.backup" onChange={event=>{const file=event.target.files?.[0]||null;setRestoreFile(file);setRestoreError("");setRestoreResult(null)}}/></label>
      <label>备份密码<input type="password" autoComplete="current-password" minLength={10} maxLength={256} value={restorePassword} onChange={event=>setRestorePassword(event.target.value)} placeholder="创建备份时使用的密码"/></label><label className="backup-confirm"><input type="checkbox" aria-label="我确认恢复到空系统" checked={restoreConfirmed} onChange={event=>setRestoreConfirmed(event.target.checked)}/><span><strong>我确认恢复到空系统</strong><small>保留当前管理员和 Token；恢复后将为启用的来源自动创建扫描任务。</small></span></label>
      <button className="primary backup-submit" disabled={restoreBusy||!status?.can_restore||!restoreFile||restorePassword.length<10||!restoreConfirmed}>{restoreBusy?<RefreshCw className="spin"/>:<Upload/>}{restoreBusy?"正在校验并恢复…":"确认恢复"}</button>{restoreResult&&<div className="backup-restore-result"><div className="backup-result"><CheckCircle2/><span><strong>恢复完成 · {restoreResult.scope==="full"?"完整备份":"仅密钥与来源"}</strong><small>{Object.entries(restoreResult.counts&&typeof restoreResult.counts==="object"?restoreResult.counts:{}).filter(([,value])=>value).map(([key,value])=>`${countNames[key]||key} ${value}`).join(" · ")||"备份中没有业务记录"}</small></span></div><p>已创建 {restoreResult.scan_jobs.length} 个来源扫描任务</p>{restoreResult.warnings.map((warning,index)=><p className="backup-warning" key={index}><AlertCircle/>{warning}</p>)}</div>}{restoreError&&<div className="error"><AlertCircle/>{restoreError}</div>}
    </form></div>
  </section>
}

// 设置分区按原型（app.js L118 的 settingsTab：外观／AI 识别／网络）重组。
// 原型没有位置承载的正式版能力（磁盘统计、来源容量、备份恢复、REST API Token、WebDAV）
// 归入「网络」；这是**有意偏离原型**，已在 docs/redesign/verification.md 记录。
// 「播放与隐私」并入「外观」——它们都是同一类个人偏好。
type SettingsSection = "appearance"|"ai"|"network"|"storage"|"backup"|"resources"|"account";
// 设置分区是模块级常量：Hash 子路由（#/settings/<key>）与分区导航共享同一份顺序，
// 避免组件每次渲染重建数组导致 hook 依赖不稳定。
const SETTINGS_SECTIONS:Array<[SettingsSection,string]>=([["appearance",SETTINGS_SECTION_COPY[0].label],["ai",SETTINGS_SECTION_COPY[1].label],["network",SETTINGS_SECTION_COPY[2].label],["storage",SETTINGS_SECTION_COPY[3].label],["backup",SETTINGS_SECTION_COPY[4].label],["account","账户"],["resources",SETTINGS_SECTION_COPY[5].label]] as Array<[SettingsSection,string]>);
// 手机分类列表的图标：与桌面分区导航使用同一套语义。
const SETTINGS_SECTION_ICONS:Record<SettingsSection,ReactNode>={
  account:<UserCircle2/>, appearance:<Sun/>, ai:<Boxes/>, network:<Wifi/>, storage:<HardDrive/>, backup:<ShieldCheck/>, resources:<Activity/>,
};
const automationScopeLabels:Record<string,string>={
  "search:run":"提交和读取搜索",
  "media:download":"下载视频原件",
  "catalog:read":"读取资料库","catalog:write":"编辑资料库",
  "collections:read":"读取合集","collections:write":"编辑合集",
  "tags:read":"读取标签","tags:write":"编辑标签",
  "people:read":"读取人物","people:write":"编辑人物",
  "state:write":"更新收藏和观看状态",
  "uploads:read":"读取入库任务和目录","uploads:write":"上传和整理文件",
  "jobs:read":"读取处理任务","jobs:write":"管理扫描、索引和任务",
  "trash:read":"读取回收站","trash:write":"移入或恢复回收站内容","trash:purge":"永久清理回收站",
};

function AutomationTokenForm({onCreate}:{onCreate:(token:string)=>void}){
  const [available,setAvailable]=useState<string[]>([]);
  const [scopes,setScopes]=useState<string[]>([]);
  const [name,setName]=useState("");
  const [busy,setBusy]=useState(false);
  const [error,setError]=useState("");
  useEffect(()=>{
    let disposed=false;
    api<Record<string,string[]>>("/tokens/automation-scopes").then(value=>{
      if(!disposed)setAvailable(Object.keys(value));
    }).catch(reason=>{if(!disposed)setError((reason as Error).message)});
    return()=>{disposed=true};
  },[]);
  async function create(event:React.FormEvent<HTMLFormElement>){
    event.preventDefault();
    setBusy(true);setError("");
    try{
      const value=await api<{token:string}>("/tokens",{method:"POST",body:JSON.stringify({name:name.trim()||"自动化 Token",scopes})});
      setName("");setScopes([]);onCreate(value.token);
    }catch(reason){setError((reason as Error).message)}finally{setBusy(false)}
  }
  return <form className="automation-token-form" onSubmit={create}>
    <h3>自动化 Token</h3>
    <label>名称 <input value={name} maxLength={100} onChange={event=>setName(event.target.value)}/></label>
    <fieldset disabled={busy}>
      <legend>选择允许的操作</legend>
      {available.map(scope=><div key={scope}><label>
        <input type="checkbox" checked={scopes.includes(scope)} onChange={event=>{
          const checked=event.target.checked;
          setScopes(current=>checked?[...current,scope]:current.filter(value=>value!==scope));
        }}/>
        {automationScopeLabels[scope]??scope}
      </label></div>)}
    </fieldset>
    {error&&<p role="alert">{error}</p>}
    <button className="secondary" disabled={busy||!scopes.length} type="submit">创建自动化 Token</button>
  </form>;
}

function SettingsPage({ preferences, sources, onPreferences, reduceMotion, onReduceMotion, onSources, onTasks, onDuplicatePlay, onDuplicateChanged }: {onDuplicatePlay:(id:string,start:number)=>void;onDuplicateChanged:()=>void;onSources:()=>void;onTasks:()=>void;preferences:Preferences;sources:Source[];onPreferences:(value:Partial<Preferences>)=>void;reduceMotion:boolean;onReduceMotion:(value:boolean)=>void }) {  const [section,setSection]=useState<SettingsSection>(()=>{const key=window.location.hash.replace(/^#\/?/,"").split("/")[1];return SETTINGS_SECTIONS.some(([value])=>value===key)?key as SettingsSection:"appearance"});
  const [settingsHash,setSettingsHash]=useState(()=>window.location.hash);
  const [models,setModels]=useState<Record<string,any>>({}); const [tokens,setTokens]=useState<any[]>([]); const [created,setCreated]=useState("");
  const [modelOverview,setModelOverview]=useState(false);const [modelAdvanced,setModelAdvanced]=useState(false);const [networkDialog,setNetworkDialog]=useState<"tokens"|"webdav"|null>(null);const [recognitionBusy,setRecognitionBusy]=useState(false);const [recognitionError,setRecognitionError]=useState("");
  async function saveRecognition(key:string,value:boolean){setRecognitionBusy(true);setRecognitionError("");try{await api("/models/config",{method:"PATCH",body:JSON.stringify({recognition_enabled:{[key]:value}})});setModels(current=>({...current,recognition_enabled:{visual:true,ocr:true,faces:true,...current.recognition_enabled,[key]:value}}));}catch(reason){setRecognitionError((reason as Error).message)}finally{setRecognitionBusy(false)}}
  const [modelJob,setModelJob]=useState(""); const [modelBusy,setModelBusy]=useState(false);
  const [modelMessage,setModelMessage]=useState(""); const [modelError,setModelError]=useState("");
  const [hfEndpoint,setHfEndpoint]=useState("https://hf-mirror.com");
  const [pipSources,setPipSources]=useState({indexUrl:"https://pypi.tuna.tsinghua.edu.cn/simple",pytorchIndexUrl:"https://download.pytorch.org/whl/cpu"});
  const [proxy,setProxy]=useState({enabled:false,url:"",username:"",password:""});const [storage,setStorage]=useState<StorageUsage|null>(null);const [proxyTest,setProxyTest]=useState<Record<string,{ok:boolean;latency_ms:number;error?:string}>|null>(null);const [resources,setResources]=useState<ResourceStatus|null>(null);
  const [capacities,setCapacities]=useState<Record<string,SourceCapacity>>({});const [capacityLoading,setCapacityLoading]=useState(false);
  const [capacityEdit,setCapacityEdit]=useState<{sourceId:string;totalTib:string;availableTib:string;busy:boolean;error?:string}|null>(null);
  const [uploadInfo,setUploadInfo]=useState<{filename:string;size_bytes:number;sha256:string}|null>(null);
  const [modelsLoad,setModelsLoad]=useState<LoadStatus>(idleLoad());const [tokensLoad,setTokensLoad]=useState<LoadStatus>(idleLoad());const [storageLoad,setStorageLoad]=useState<LoadStatus>(idleLoad());const [resourcesLoad,setResourcesLoad]=useState<LoadStatus>(idleLoad());
  const [resourceBusy,setResourceBusy]=useState(false);const [rcloneBusy,setRcloneBusy]=useState(false);
  // 存储页的三个"清理"动作各自独立：恢复副本走 /uploads/purge，预览缓存走 /system/resources/cache/cleanup。
  const [recoveryPreview,setRecoveryPreview]=useState<PurgeResult|null>(null);const [recoveryBusy,setRecoveryBusy]=useState(false);
  const [cacheBusy,setCacheBusy]=useState(false);const [storageNotice,setStorageNotice]=useState<{kind:"ok"|"warn";text:string}|null>(null);
  const [recoveryNotice,setRecoveryNotice]=useState<{kind:"ok"|"warn";text:string}|null>(null);
  const [webdav,setWebdav]=useState<WebDavServerConfig|null>(null);const [webdavLoad,setWebdavLoad]=useState<LoadStatus>(idleLoad());const [webdavBusy,setWebdavBusy]=useState(false);const [webdavError,setWebdavError]=useState("");const [webdavToken,setWebdavToken]=useState("");
  const publicWebdavUrl=useMemo(()=>{if(!webdav)return "";const hostname=window.location.hostname;const host=hostname.includes(":")?`[${hostname}]`:hostname;return `http://${host}:${webdav.direct_port}/webdav/`},[webdav]);
  const modelInput=useRef<HTMLInputElement>(null);
  const loadModels=useCallback(async(quiet=false)=>{if(!quiet)setModelsLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));try{const m=await api<Record<string,any>>("/models?summary=true");setModels(m);setHfEndpoint(m.hf_endpoint||"https://hf-mirror.com");setPipSources({indexUrl:m.pip?.index_url||"https://pypi.tuna.tsinghua.edu.cn/simple",pytorchIndexUrl:m.pip?.pytorch_index_url||""});setProxy(current=>({enabled:Boolean(m.proxy?.enabled),url:m.proxy?.url||"",username:m.proxy?.username||"",password:current.password}));setModelsLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setModelsLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}},[]);
  const loadTokens=useCallback(async()=>{setTokensLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));try{setTokens(await api<any[]>("/tokens"));setTokensLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setTokensLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}},[]);
  const loadStorage=useCallback(async(force=false)=>{setStorageLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));try{const value=await api<StorageUsage>(`/storage/usage${force?"?refresh=true":""}`);if(!value?.disk)throw new Error("磁盘统计响应缺少 disk 字段");setStorage({...value,categories:value.categories&&typeof value.categories==="object"?value.categories:{}});setStorageLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setStorageLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}},[]);
  const loadCapacities=useCallback(async(force=false)=>{setCapacityLoading(true);try{const rows=await Promise.all(sources.map(async source=>{try{return await api<SourceCapacity>(`/sources/${source.id}/capacity${force?"?refresh=true":""}`)}catch(reason){return {source_id:source.id,scope:source.kind==="local"?"local":"remote",status:"unreachable",total_bytes:0,used_bytes:0,available_bytes:0,provider:source.kind==="local"?"local":"webdav",collected_at:new Date().toISOString(),cached_seconds:30,reason:(reason as Error).message} as SourceCapacity}}));setCapacities(Object.fromEntries(rows.map(value=>[value.source_id,value])))}finally{setCapacityLoading(false)}},[sources]);
  function beginCapacityEdit(source:Source){const current=capacities[source.id];const configuredTotal=source.config.capacity_override_total_bytes;const configuredAvailable=source.config.capacity_override_available_bytes;const manual=configuredTotal!==undefined&&configuredAvailable!==undefined||current?.provider==="manual";const total=Number(configuredTotal??(current?.provider==="manual"?current.total_bytes:0));const available=Number(configuredAvailable??(current?.provider==="manual"?current.available_bytes:0));setCapacityEdit({sourceId:source.id,totalTib:manual&&total>0?(total/1024**4).toFixed(2):"",availableTib:manual?(available/1024**4).toFixed(2):"",busy:false})}
  async function saveCapacityOverride(event:FormEvent){event.preventDefault();if(!capacityEdit)return;const total=Number(capacityEdit.totalTib);const available=Number(capacityEdit.availableTib);if(!Number.isFinite(total)||total<=0||!Number.isFinite(available)||available<0||available>total){setCapacityEdit({...capacityEdit,error:"可用容量必须大于等于 0，且不能超过总容量。"});return}setCapacityEdit({...capacityEdit,busy:true,error:undefined});try{const value=await api<SourceCapacity>(`/sources/${capacityEdit.sourceId}/capacity`,{method:"PATCH",body:JSON.stringify({total_bytes:Math.round(total*1024**4),available_bytes:Math.round(available*1024**4)})});setCapacities(current=>({...current,[value.source_id]:value}));setCapacityEdit(null);toast("云盘容量已按手工值显示") }catch(reason){setCapacityEdit(current=>current?{...current,busy:false,error:(reason as Error).message}:null)}}
  async function clearCapacityOverride(){if(!capacityEdit)return;setCapacityEdit({...capacityEdit,busy:true,error:undefined});try{const value=await api<SourceCapacity>(`/sources/${capacityEdit.sourceId}/capacity`,{method:"PATCH",body:JSON.stringify({total_bytes:null,available_bytes:null})});setCapacities(current=>({...current,[value.source_id]:value}));setCapacityEdit(null);toast("已恢复自动读取云盘配额")}catch(reason){setCapacityEdit(current=>current?{...current,busy:false,error:(reason as Error).message}:null)}}
  const loadWebdav=useCallback(async()=>{setWebdavLoad({phase:"loading",refreshing:false});try{setWebdav(await api<WebDavServerConfig>("/webdav/config"));setWebdavLoad({phase:"ready",refreshing:false})}catch(reason){setWebdavLoad({phase:"error",refreshing:false,error:(reason as Error).message})}},[]);
  const load=useCallback(()=>Promise.all([loadModels(),loadTokens(),loadStorage(),loadWebdav()]),[loadModels,loadStorage,loadTokens,loadWebdav]);
  useEffect(()=>{void load()},[load]);
  // 媒体来源容量只渲染在「存储」分区里，就只在那个分区加载 —— 早先把分区从「网络」拆出来时
  // 漏改了这里，导致容量卡永远停在「等待容量数据读取中」。
  useEffect(()=>{if(section==="storage")void loadCapacities()},[loadCapacities,section]);
  const activeInstallation=Object.values(models.installations||{}).some(value=>{
    const state=value as ModelInstallation;return state.status==="queued"||state.status==="running";
  });
  useEffect(()=>{
    // 任务列表不再属于设置页；模型面板只跟随模型自身的安装状态刷新。
    if(section!=="ai"||!activeInstallation)return;
    const refresh=()=>{if(!document.hidden)void loadModels(true)};
    const timer=window.setInterval(refresh,activeInstallation?1500:3500);document.addEventListener("visibilitychange",refresh);
    return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",refresh)};
  },[activeInstallation,loadModels,section]);
  useEffect(()=>{if(section!=="appearance"&&section!=="resources")return;const refresh=async()=>{if(document.hidden)return;setResourcesLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));try{setResources(await api<ResourceStatus>("/system/resources"));setResourcesLoad({phase:"ready",refreshing:false})}catch(reason){const message=(reason as Error).message;setResourcesLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}};void refresh();const timer=window.setInterval(()=>void refresh(),3000);return()=>window.clearInterval(timer)},[section]);
  useEffect(()=>{
    if(!modelJob)return;
    // 任务列表属于任务中心；设置页只按 id 取回刚上传的模型安装任务，用来显示进度。
    const refresh=async()=>{try{const data=await api<JobPage>("/jobs?page=1&page_size=50&lanes=ai,scan");const job=data.items.find(item=>item.id===modelJob);if(!job)return;setModelMessage(job.message||`模型安装 ${Math.round(job.progress*100)}%`);if(job.status==="completed"){setModelJob("");setModelMessage(job.message||"模型安装完成，首次检索时才会加载到内存");load();}if(job.status==="failed"){setModelJob("");setModelError((job.error||"模型安装失败").split("\n")[0]);}}catch{/* 安装任务查询失败不打断设置页 */}};
    void refresh();const timer=window.setInterval(()=>void refresh(),2500);return()=>window.clearInterval(timer);
  },[modelJob,load]);
  async function installOnline(component:ModelComponent|"all"="all"){
    setModelBusy(true);setModelError("");setModelMessage(component==="all"?"正在排队全部缺失模型…":"正在创建模型下载任务…");
    try{const value=await api<{job_id:string|null;job_ids:Record<string,string>}>("/models/install",{method:"POST",body:JSON.stringify({component})});setModelMessage(Object.keys(value.job_ids).length?"已排队所选模型安装任务":"所选模型均已安装");await loadModels(true);}
    catch(reason){setModelError((reason as Error).message);setModelMessage("");}finally{setModelBusy(false);}
  }
  async function uploadModels(file?:File){
    if(!file)return;
    if(!file.name.toLowerCase().endsWith(".tar.gz")&&!file.name.toLowerCase().endsWith(".tgz")){setModelError("请选择 .tar.gz 或 .tgz 模型包");return;}
    setModelBusy(true);setModelError("");setModelMessage(`正在上传 ${file.name}，请勿关闭页面…`);
    try{const value=await api<{job_id:string;filename:string;size_bytes:number;sha256:string}>("/models/upload",{method:"POST",body:file,headers:{"Content-Type":"application/octet-stream","X-Model-Filename":file.name}});setUploadInfo(value);setModelJob(value.job_id);setModelMessage("模型包已上传，正在校验文件清单并原子启用");}
    catch(reason){setModelError((reason as Error).message);setModelMessage("");}finally{setModelBusy(false);if(modelInput.current)modelInput.current.value="";}
  }
  async function saveDownloadSources(){setModelBusy(true);setModelError("");try{const value=await api<{hf_endpoint:string;pip:{index_url:string;pytorch_index_url:string}}>("/models/config",{method:"PATCH",body:JSON.stringify({hf_endpoint:hfEndpoint,pip_index_url:pipSources.indexUrl,pytorch_index_url:pipSources.pytorchIndexUrl})});setHfEndpoint(value.hf_endpoint);setPipSources({indexUrl:value.pip.index_url,pytorchIndexUrl:value.pip.pytorch_index_url});setModelMessage("AI 下载源已保存，后续运行环境任务将使用新地址");await load()}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function saveProxy(){setModelBusy(true);setModelError("");try{await api("/models/config",{method:"PATCH",body:JSON.stringify({proxy_enabled:proxy.enabled,proxy_url:proxy.url,proxy_username:proxy.username,...(proxy.password?{proxy_password:proxy.password}:{})})});setProxy({...proxy,password:""});setModelMessage(proxy.enabled?"AI 下载代理已启用并加密保存":"AI 下载代理已关闭，保存的地址和凭据仍会保留");await load()}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function testProxy(){setModelBusy(true);setProxyTest(null);setModelError("");try{setProxyTest(await api("/models/proxy/test",{method:"POST",body:"{}"}))}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function removeModel(component:ModelComponent){if(!await appConfirm("删除模型组件",`将删除 ${component} 模型权重并保留既有 AI 索引。`,true))return;setModelBusy(true);try{const value=await api<{freed_bytes:number}>(`/models/${component}`,{method:"DELETE"});setModelMessage(`已释放 ${formatSize(value.freed_bytes)}`);await load()}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function cleanupVisual(){if(!await appConfirm("清理重复画面模型",`将删除已有 safetensors 对应的 PyTorch/TensorFlow 重复权重，预计释放 ${formatSize(models.visual_cleanup?.reclaimable_bytes||0)}。OpenVINO 模型与配置不会删除。`,true))return;setModelBusy(true);try{const value=await api<{freed_bytes:number;removed:number}>("/models/visual/cleanup",{method:"POST",body:"{}"});setModelMessage(`已清理 ${value.removed} 个重复权重，释放 ${formatSize(value.freed_bytes)}`);await load()}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function reconcile(){setModelBusy(true);setModelError("");try{const value=await api<{queued:number}>("/index/reconcile",{method:"POST",body:"{}"});setModelMessage(value.queued?`已排队补齐 ${value.queued} 部影片`:`没有需要补齐的影片`);await load()}catch(reason){setModelError((reason as Error).message)}finally{setModelBusy(false)}}
  async function toggleBackgroundTasks(){if(!resources)return;setResources(await api<ResourceStatus>("/system/resources",{method:"PATCH",body:JSON.stringify({manual_pause:!resources.manual_pause})}))}
  async function setResourceProfile(profile:ResourceProfile){if(!resources||profile===resources.profile)return;setResourceBusy(true);try{setResources(await api<ResourceStatus>("/system/resources",{method:"PATCH",body:JSON.stringify({profile})}));toast(`资源保护已切换为${({quiet:"安静",balanced:"平衡",turbo:"极速"} as const)[profile]}档`)}catch(reason){toast(`切换失败：${(reason as Error).message}`)}finally{setResourceBusy(false)}}
  async function setAiGpuDevice(device:string){
    setResourceBusy(true);
    try{setResources(await api<ResourceStatus>("/system/resources",{method:"PATCH",body:JSON.stringify({ai_gpu_device:device})}));await loadModels(true);toast("AI 推理显卡已更新")}
    catch(reason){toast(`切换失败：${(reason as Error).message}`)}finally{setResourceBusy(false)}
  }
  async function setAiGpuMode(mode:AiGpuMode){if(!resources||mode===resources.ai_gpu_mode)return;setResourceBusy(true);try{setResources(await api<ResourceStatus>("/system/resources",{method:"PATCH",body:JSON.stringify({ai_gpu_mode:mode})}));toast(`AI GPU 推理已切换为${({low:"低占用",balanced:"平衡",throughput:"吞吐"} as const)[mode]}档`)}catch(reason){toast(`切换失败：${(reason as Error).message}`)}finally{setResourceBusy(false)}}
  async function cleanupCache(targets:Array<"remote_media"|"rclone_vfs"|"compile_cache">,title:string,message:string){if(!await appConfirm(title,message))return;setResourceBusy(true);try{const result=await api<{freed_bytes:number;removed:number;skipped_active:number}>("/system/resources/cache/cleanup",{method:"POST",body:JSON.stringify({targets})});toast(`已释放 ${formatSize(result.freed_bytes)}，跳过 ${result.skipped_active} 个活动项`);setResources(await api<ResourceStatus>("/system/resources"));await loadStorage(true)}catch(reason){toast(`清理失败：${(reason as Error).message}`,"error")}finally{setResourceBusy(false)}}
  async function cleanupRemoteCache(){return cleanupCache(["remote_media","rclone_vfs"],"清理可回收远程缓存","只会删除未被任务使用的 AI 远程媒体缓存和旧 rclone VFS 缓存，不影响视频、模型、索引或正在进行的任务。")}
  async function cleanupStorageTarget(target:"remote_media"|"rclone_vfs"){return cleanupCache([target],target==="remote_media"?"清理 AI 远程媒体":"清理旧 rclone VFS 缓存",target==="remote_media"?"只删除未被 AI 任务使用的完整媒体缓存。":"只删除已确认没有活动连接的旧 rclone 缓存；当前正在播放或扫描的实例会被跳过。")}
  async function reconcileRclone(){setRcloneBusy(true);try{const result=await api<{reaped:number;verifying:number;unresolved:number;status:ResourceStatus["rclone"]}>("/system/resources/rclone/reconcile",{method:"POST",body:"{}"});setResources(current=>current&&result.status?{...current,rclone:result.status}:current);toast(result.reaped?`已安全回收 ${result.reaped} 个旧 rclone 实例`:result.verifying?`${result.verifying} 个实例仍在安全观察期`:result.unresolved?`${result.unresolved} 个实例身份不匹配，未执行终止`:"没有需要回收的旧实例")}catch(reason){toast(`核验失败：${(reason as Error).message}`,"error")}finally{setRcloneBusy(false)}}
  async function previewRecoveryPurge(){
    setRecoveryBusy(true);setRecoveryNotice(null);
    try{setRecoveryPreview(await api<PurgeResult>("/uploads/recovery/cleanup",{method:"POST",body:JSON.stringify({dry_run:true})}))}
    catch(reason){setRecoveryNotice({kind:"warn",text:`试算失败：${(reason as Error).message}`});setRecoveryPreview(null)}
    finally{setRecoveryBusy(false)}
  }
  async function confirmRecoveryPurge(){
    const matched=recoveryPreview?.matched??0;
    if(!matched){setRecoveryPreview(null);setRecoveryNotice({kind:"ok",text:"没有需要清理的恢复副本"});return}
    const estimate=recoveryPreview?.will_free_bytes??0;
    if(!await appConfirm(`清理 ${matched} 个已结束任务的恢复副本`,`预计释放 ${formatSize(estimate)}。保留任务记录、进行中的上传和媒体库文件。清理后需要原文件才能重新上传。`,true))return;
    setRecoveryBusy(true);
    try{
      const result=await api<PurgeResult>("/uploads/recovery/cleanup",{method:"POST",body:JSON.stringify({dry_run:false})});
      setRecoveryPreview(null);
      const issues=result.errors?.length||0;
      setRecoveryNotice({kind:issues||result.skipped_active?"warn":"ok",text:`已清理 ${result.removed} 个任务的副本，释放 ${formatSize(result.freed_bytes)}；保留 ${result.skipped_active} 项正在使用的副本${issues?`，${issues} 项清理失败：${result.errors?.[0]?.error}`:""}`});
      await Promise.all([loadStorage(true),loadCapacities(true)]);
    }catch(reason){setRecoveryNotice({kind:"warn",text:`清理失败：${(reason as Error).message}`})}
    finally{setRecoveryBusy(false)}
  }
  // 预览缓存清理：POST /v1/system/resources/cache/cleanup {targets:["preview_cache"]}。
  // 若服务端一个字节都放不出来，而 /storage/usage 同时声称有 1.08 GB，就把这个矛盾说出来，
  // 而不是安静地什么都不做。
  async function cleanupPreviewCache(){
    setCacheBusy(true);setStorageNotice(null);
    const entry=storage?.categories?.preview_cache;
    const claimed=entry&&entry.available!==false?entry.bytes||0:0;
    const reclaimableClaim=entry?.reclaimable_bytes||0;
    try{
      const result=await api<{freed_bytes:number;removed:number;skipped_active:number;targets?:string[]}>("/system/resources/cache/cleanup",{method:"POST",body:JSON.stringify({targets:["preview_cache"]})});
      const freed=result.freed_bytes||0;
      const unsupported=Array.isArray(result.targets)&&!result.targets.includes("preview_cache");
      if(freed>0)setStorageNotice({kind:"ok",text:`预览缓存已释放 ${formatSize(freed)}，移除 ${result.removed} 个文件，跳过 ${result.skipped_active} 个活动项`});
      else if(unsupported)setStorageNotice({kind:"warn",text:`服务端不接受 preview_cache 这个清理目标，所以一个字节也没有释放；但磁盘统计仍显示预览缓存 ${formatSize(claimed)}。这是后端契约缺口，需要它把预览缓存纳入可清理目标。`});
      else setStorageNotice({kind:"warn",text:`清理没有释放任何空间（reclaimable_bytes=${formatSize(reclaimableClaim)}），而磁盘统计显示预览缓存 ${formatSize(claimed)}。要么这部分不是可回收垃圾，要么 /v1/storage/usage 的 reclaimable_bytes 统计错了 —— 两者不可能同时成立。`});
      await Promise.all([loadStorage(true),loadCapacities(true)]);
    }catch(reason){setStorageNotice({kind:"warn",text:`清理失败：${(reason as Error).message}`})}
    finally{setCacheBusy(false)}
  }
  async function saveWebdav(){if(!webdav)return;setWebdavBusy(true);setWebdavError("");try{setWebdav(await api<WebDavServerConfig>("/webdav/config",{method:"PATCH",body:JSON.stringify({enabled:webdav.enabled,source_id:webdav.source_id,relative_path:webdav.relative_path})}));toast(webdav.enabled?"WebDAV 上传入口已启用":"WebDAV 上传入口已关闭")}catch(reason){setWebdavError((reason as Error).message)}finally{setWebdavBusy(false)}}
  async function createWebdavToken(){setWebdavBusy(true);setWebdavError("");try{const value=await api<{token:string}>("/tokens",{method:"POST",body:JSON.stringify({name:`WebDAV 专用 Token ${tokens.filter(token=>String(token.name).startsWith("WebDAV 专用 Token")).length+1}`,scopes:["webdav"]})});setWebdavToken(value.token);await loadTokens();toast("WebDAV 专用 Token 已创建，请立即保存")}catch(reason){setWebdavError((reason as Error).message)}finally{setWebdavBusy(false)}}
  const copy=(value:string)=>{void navigator.clipboard?.writeText(value);setModelMessage("下载地址已复制")};
  const sourceLinks:Array<[string,string]>=[
    ["画面语义模型",models.sources?.visual_image],
    ["多语言文本模型",models.sources?.visual_text],
    ["RapidOCR 权重",models.sources?.ocr],
    ["人脸检测 XML",models.sources?.faces?.detector_xml],
    ["人脸检测 BIN",models.sources?.faces?.detector_bin],
    ["人物重识别 XML",models.sources?.faces?.reidentification_xml],
    ["人物重识别 BIN",models.sources?.faces?.reidentification_bin],
  ].filter((item):item is [string,string]=>Boolean(item[1]));
  const installing=modelBusy||Boolean(modelJob)||activeInstallation;
  const componentRows:Array<[ModelComponent,string,boolean]>=[["visual","画面语义",Boolean(models.visual_ready)],["ocr","OCR 文字",Boolean(models.ocr_ready)],["faces","人物识别",Boolean(models.faces_ready)]];
  const accelerator=models.accelerator||{};const acceleratorComponents=accelerator.components||{};
  const acceleratorLabels:Record<string,string>={visual:"画面语义",ocr:"OCR 文字",faces:"人物识别"};
  const acceleratorStageLabels:Record<string,string>={image_encoder_compile:"图像编码器编译",text_encoder_compile:"文本编码器编译",encoder_compile:"编码器编译",inference:"推理",empty_result:"空结果复核",low_quality_result:"低质量结果复核",inference_stall:"GPU 推理停滞",job_fallback:"当前视频 CPU 兜底"};
  const gpuId=accelerator.effective_device?.startsWith("GPU")?accelerator.effective_device:accelerator.effective_device?undefined:(accelerator.devices||[]).find((device:string)=>device.startsWith("GPU"));
  const gpuName=gpuId?accelerator.device_names?.[gpuId]||gpuId:"未检测到 Intel GPU";
  const componentDevice=(component:any)=>{const actual=component?.actual_device||component?.device;const devices=component?.execution_devices||[];const usedGpu=devices.some((device:string)=>device.startsWith("GPU"))||actual?.startsWith("GPU");if(component?.state==="not_loaded")return component?.last_verified_at&&actual?`上次：${usedGpu?"Intel GPU":actual}`:"首次任务时加载";if(component?.state==="verifying_cpu"||component?.state==="job_fallback")return "当前视频 CPU 复核";if(component?.state==="probing_gpu")return "GPU 恢复探测";if(component?.state==="fallback")return component?.circuit_state==="open"?"CPU 暂时回退":"CPU 回退";if(component?.state==="unavailable")return "不可用";if(usedGpu)return "Intel GPU";return actual||"不可用"};
  const settingsSections:Array<[typeof section,string]>=SETTINGS_SECTIONS;
  // 设置分区使用 Hash 子路由（#/settings/<key>）：刷新、浏览器前进后退和直接分享链接
  // 都能回到同一个分区。Hash 由本组件独占维护，不影响 App 的 history.state 路由。
  const settingsKeys=useMemo(()=>SETTINGS_SECTIONS.map(([key])=>key),[]);
  // `#/settings` 本身是「分类列表」，`#/settings/<key>` 才是某个分区的配置页。
  // 两者都合法：桌面宽度直接落在第一个分区，手机宽度先看分类列表。
  const readSettingsSection=useCallback((fallback:boolean):typeof section|""=>{
    const raw=window.location.hash.replace(/^#\/?/,"").split("/");
    if(raw[0]!=="settings")return fallback?settingsKeys[0]:"";
    const candidate=decodeURIComponent(raw[1]||"");
    if((settingsKeys as string[]).includes(candidate))return candidate as typeof section;
    return fallback?settingsKeys[0]:"";
  },[settingsKeys]);
  const applySettingsSection=useCallback((key:typeof section,replace=false)=>{
    const next=`#/settings/${key}`;
    setSettingsHash(next);
    if(window.location.hash===next)return;
    if(replace)window.history.replaceState(window.history.state,"",next);
    else window.history.pushState(window.history.state,"",next);
  },[]);
  // 手机宽度下 `#/settings` 是分类列表（不选中任何分区）；桌面宽度必须有分区，
  // 因此解析时按窗口宽度决定回退行为。
  const isMobileForSettings=useIsMobile();
  useEffect(()=>{
    if(!isMobileForSettings&&!window.location.hash.replace(/^#\/?/,"").split("/")[1]){
      // 桌面直接落到第一个分区，避免出现空页面。
      applySettingsSection(settingsKeys[0],true);
    }
  },[applySettingsSection,isMobileForSettings,settingsKeys]);
  useEffect(()=>{
    // 挂载时对齐一次 hash：手机进入设置应先看到分类列表（`#/settings`），
    // 桌面必须落到一个具体分区。若 hash 里残留着上一次的分区，这里会被纠正。
    const raw=window.location.hash.replace(/^#\/?/,"").split("/");
    const candidate=raw[0]==="settings"?decodeURIComponent(raw[1]||""):"";
    const valid=(settingsKeys as string[]).includes(candidate);
    if(!valid)window.history.replaceState(window.history.state,"",isMobileForSettings?"#/settings":`#/settings/${settingsKeys[0]}`);
    setSection(readSettingsSection(!isMobileForSettings)||settingsKeys[0]);
  },[isMobileForSettings,readSettingsSection,settingsKeys]);
  useEffect(()=>{
    const sync=()=>{setSettingsHash(window.location.hash);setSection(current=>{const next=readSettingsSection(!isMobileForSettings);return next===""||next===current?current:next})};
    sync();
    window.addEventListener("hashchange",sync);
    window.addEventListener("popstate",sync);
    return()=>{window.removeEventListener("hashchange",sync);window.removeEventListener("popstate",sync)};
  },[isMobileForSettings,readSettingsSection]);
  const selectSettingsSection=useCallback((key:typeof section)=>{setSection(key);applySettingsSection(key)},[applySettingsSection]);
  useEffect(()=>{
    if(!isMobileForSettings)return;
    const nav=document.querySelector<HTMLElement>('.settings-segments');
    const selected=nav?.querySelector<HTMLElement>('button.active');
    if(nav&&selected){
      const left=selected.offsetLeft-nav.offsetLeft;
      if(left<nav.scrollLeft||left+selected.offsetWidth>nav.scrollLeft+nav.clientWidth)
        nav.scrollTo({left:Math.max(0,left-(nav.clientWidth-selected.offsetWidth)/2),behavior:'instant'});
    }
  },[section,isMobileForSettings,settingsHash]);
  // 手机分类列表：`#/settings` 且没有任何分区子路径。
  const settingsIndex=isMobileForSettings&&!(settingsKeys as readonly string[]).includes(settingsHash.replace(/^#\/?/,"").split("/")[1]||"");
  const renderModelComponent=([key,label,ready]:[ModelComponent,string,boolean])=>{
    const state=models.installations?.[key] as ModelInstallation|undefined;
    const runtime=models.runtime_dependencies?.[key];
    const health=models.component_health?.[key];
    const runtimeReady=runtime?.state==="ready"||runtime?.state==="external"||runtime?.source==="bundled";
    const operational=models.operational_components?.[key]??(ready&&runtimeReady&&health?.state!=="damaged");
    const active=state?.status==="queued"||state?.status==="running";
    const failed=state?.status==="failed"&&!operational;
    const progress=Math.round(Math.max(0,Math.min(1,state?.progress||0))*100);
    const runtimeDetail=runtime?.source==="bundled"?" · 内置运行环境":runtime?.state==="ready"?" · 运行环境已就绪":runtime?.state==="installing"?" · 正在安装运行环境":runtime?.state==="error"?` · 运行环境失败：${runtime.error||"请重试"}`:runtime?.state==="missing"?" · 首次下载会安装运行环境":"";
    const detail=state?.status==="queued"?"等待处理，前面的 AI 任务完成后自动开始":state?.status==="running"?(state.message||"正在准备模型与运行环境"):failed?(state?.error||"模型或运行环境修复失败").split("\n")[0]:health?.state&&health.state!=="ready"?(health.error||"模型文件需要修复"):ready?`${models.component_versions?.[key]||models.manifest?.version||"已安装"} · ${formatSize(models.component_sizes?.[key]||0)}${runtimeDetail}`:`未安装，新影片会跳过此项分析${runtimeDetail}`;
    return <article className={`model-component ${active?"running":operational?"ready":failed?"failed":"idle"}`} key={key}><span className={active?"installing":operational?"ready":"missing"}>{active?<RefreshCw className={state?.status==="running"?"spin":""}/>:operational?<CheckCircle2/>:<AlertCircle/>}</span><div><strong>{label}</strong><small>{detail}</small></div>{active?<div className="model-install-progress" aria-label={`${label}${state?.status==="queued"?"等待处理":`安装进度 ${progress}%`}`}><b>{state?.status==="queued"?"等待":`${progress}%`}</b><i><span style={{width:`${state?.status==="queued"?4:progress}%`}}/></i></div>:ready&&!operational?<button className="secondary model-retry" disabled={modelBusy||Boolean(modelJob)} onClick={()=>installOnline(key)}><RefreshCw/>修复</button>:failed?<button className="secondary model-retry" disabled={modelBusy||Boolean(modelJob)} onClick={()=>installOnline(key)}><RefreshCw/>重试</button>:ready?<button className="danger-text" disabled={installing} onClick={()=>removeModel(key)}><Trash2/>删除</button>:<button className="secondary model-download" disabled={modelBusy||Boolean(modelJob)} onClick={()=>installOnline(key)}><Download/>下载</button>}</article>;
  };
  // 手机：`#/settings` 是分类列表，进入某个分类才渲染配置。
  if(settingsIndex)return <div className="page settings-page settings-index-page"><PageHead title={PAGE_HEAD.settings.title} subtitle={PAGE_HEAD.settings.subtitle} back/>
    <nav className="mobile-settings-list" aria-label="设置分类">
      {settingsSections.filter(([key])=>key!=="resources").map(([key,label])=><button type="button" key={key} onClick={()=>selectSettingsSection(key)}><span className="mobile-settings-icon">{SETTINGS_SECTION_ICONS[key]}</span><span className="mobile-settings-label">{label}</span><ChevronRight/></button>)}<details className="settings-advanced"><summary>高级设置</summary><button type="button" onClick={()=>selectSettingsSection("resources")}><span className="mobile-settings-icon"><Activity/></span><span className="mobile-settings-label">资源</span><ChevronRight/></button></details>
    </nav>
  </div>;
  return <div className="page settings-page"><PageHead title={PAGE_HEAD.settings.title} subtitle={PAGE_HEAD.settings.subtitle} back/><div className="settings-workspace"><nav className="segment-nav settings-segments" aria-label="设置分区">{settingsSections.filter(([key])=>key!=="resources").map(([key,label])=><button className={section===key?"active":""} aria-current={section===key?"page":undefined} key={key} onClick={()=>selectSettingsSection(key)}><span className="settings-section-icon">{SETTINGS_SECTION_ICONS[key]}</span><strong>{label}</strong></button>)}<button className={`settings-mobile-resources ${section==="resources"?"active":""}`} onClick={()=>selectSettingsSection("resources")}><span className="settings-section-icon"><Activity/></span><strong>资源</strong></button><details className="settings-advanced" open={section==="resources"}><summary>高级设置</summary><button className={section==="resources"?"active":""} onClick={()=>selectSettingsSection("resources")}><span className="settings-section-icon"><Activity/></span><strong>资源</strong></button></details></nav><div className="settings-grid">
    {/* 外观：原型 app.js L118 的「外观」tab。标题与说明照搬原型。
        主题、舒适浏览、自动播放、遮罩封面走服务端偏好；「减少动态效果」是纯前端表现，
        与原型一样记在本地（localStorage）并只切 html.reduce-motion，不需要新接口。 */}
    <section className={`panel settings-section appearance-section ${section!=="appearance"?"hidden":""}`}>
      <h2><Sun/>{SETTINGS_ROWS.appearance.heading}</h2>
      <p className="muted">{SETTINGS_ROWS.appearance.hint}</p>
      <div className="preference-list">
        <ThemeSelector value={preferences.theme} onChange={value=>onPreferences({theme:value})}/>
        <PreferenceSwitch title={SETTINGS_ROWS.comfortable.title} description={SETTINGS_ROWS.comfortable.desc} checked={preferences.home_video_columns===2} onChange={value=>onPreferences({home_video_columns:value?2:1})}/>
        <PreferenceSwitch title={SETTINGS_ROWS.reduceMotion.title} description={SETTINGS_ROWS.reduceMotion.desc} checked={reduceMotion} onChange={onReduceMotion}/>
        <details className="page-advanced appearance-advanced"><summary><Settings/>播放与隐私</summary><PreferenceSwitch title="自动播放下一部" description="当前影片结束后播放推荐列表第一项" checked={preferences.autoplay} onChange={value=>onPreferences({autoplay:value})}/>
        <PreferenceSwitch title="默认遮罩封面" description="登录后在所有设备使用同一隐私偏好" checked={preferences.mask_covers} onChange={value=>onPreferences({mask_covers:value})}/></details>
      </div>
    </section>
    {/* 「AI 识别」分区：标题与说明按原型（app.js L118）的 AI 识别页；下面承载的是正式版
        真实的模型与运行环境，三个识别开关使用持久化配置，高级操作进入模型管理。 */}
    <section className={`panel model-panel settings-section ${section!=="ai"?"hidden":""}`}><h2><Boxes/>{SETTINGS_ROWS.ai.heading}</h2><p className="muted">{SETTINGS_ROWS.ai.hint}</p><div className="recognition-preferences">{([["visual","画面语义识别","为视频片段生成可搜索的场景信息。"],["ocr","字幕与画面文字","提取字幕并识别画面文字。"],["faces","人物识别","将相似面孔整理到人物页面，由你确认。"]] as const).map(([key,title,description])=><PreferenceSwitch key={key} title={title} description={modelsLoad.phase!=="ready"?"正在读取识别配置…":description+(!models.operational_components?.[key]?" 模型未就绪，可在查看模型中安装或修复。":"")} checked={models.recognition_enabled?.[key]!==false} disabled={modelsLoad.phase!=="ready"||recognitionBusy} onChange={value=>void saveRecognition(key,value)}/>)}</div>{recognitionError&&<p className="error" role="alert">{recognitionError}</p>}<div className="preference-item"><span><strong>本地模型</strong><small>{modelsLoad.phase!=="ready"?"正在读取模型状态…":Object.values(models.operational_components||{}).some(Boolean)?"已就绪的模型仅在启用识别时运行":"模型尚未就绪"}</small></span><button className="secondary model-overview-entry" onClick={()=>setModelOverview(true)}>查看模型</button></div><button className="text-button" onClick={onTasks}>查看 AI 识别任务<ChevronRight/></button>{modelOverview&&<Sheet title="本地 AI 模型" className="form-sheet model-overview-sheet" onClose={()=>setModelOverview(false)}>{modelsLoad.phase==="error"?<div className="empty compact async-error"><AlertCircle/><h3>模型状态加载失败</h3><p>{modelsLoad.error}</p><button className="secondary" onClick={()=>void loadModels()}><RefreshCw/>重新加载</button></div>:modelsLoad.phase!=="ready"?<><div className="model-components">{componentRows.map(([key,label])=><article className="model-component idle" key={key}><span className="missing"><RefreshCw className="spin"/></span><div><strong>{label}</strong><small>正在读取模型、运行环境与推理设备…</small></div></article>)}</div><SkeletonRows count={2} label="正在读取模型与运行环境…"/></>:<>{(modelsLoad.refreshing||modelsLoad.error)&&<div className={`async-update inline ${modelsLoad.error?"failed":""}`}>{modelsLoad.error?<AlertCircle/>:<RefreshCw className="spin"/>}<span>{modelsLoad.error||"正在更新 AI 状态…"}</span>{modelsLoad.error&&<button onClick={()=>void loadModels()}>重试</button>}</div>}<div className="model-components">{componentRows.map(renderModelComponent)}</div><button className="secondary" onClick={()=>setModelAdvanced(true)}><Settings/>下载与高级配置</button>{modelAdvanced&&<Sheet title="AI 高级配置" className="form-sheet ai-advanced-sheet" onClose={()=>setModelAdvanced(false)}><div className="shared-runtime"><span><Activity/></span><div><strong>共享 AI 运行环境</strong><small>{models.runtime_environment?.source==="bundled"?`已内置于安装包 · ${(models.runtime_environment.components||[]).length} 个组件`:models.runtime_environment?.state==="ready"?`${formatSize(models.runtime_environment.size_bytes||0)} · ${(models.runtime_environment.components||[]).length} 个组件已就绪`:models.runtime_environment?.state==="installing"?"正在按组件下载并校验依赖":models.runtime_environment?.state==="external"?"使用系统提供的运行环境":"首次安装模型时按需准备"}</small></div><b>{models.runtime_environment?.source==="bundled"?"已内置":models.runtime_environment?.state==="ready"?"已就绪":models.runtime_environment?.state==="installing"?"安装中":models.runtime_environment?.state==="external"?"系统提供":"未安装"}</b></div><section className={`accelerator-card ${gpuId?"gpu-ready":"cpu-only"}`}><header><span><Activity/></span><div><strong>推理加速</strong><small>{gpuName}</small></div><b>{gpuId?"GPU 优先":"CPU 回退"}</b></header><div className="accelerator-components">{Object.keys(acceleratorLabels).map(key=>{const component=acceleratorComponents[key]||{state:"not_loaded"};const stage=acceleratorStageLabels[component.failure_stage]||component.failure_stage;const failure=[stage,component.fallback_reason].filter(Boolean).join(" · ");return <article className={component.state} key={key}><span>{acceleratorLabels[key]}</span><strong>{componentDevice(component)}</strong>{failure&&<small>{failure}</small>}</article>})}</div>{accelerator.unavailable_reason&&<p><AlertCircle/>{accelerator.unavailable_reason}</p>}<footer>CPU 回退最多使用 {accelerator.cpu_threads||2} 个推理线程</footer></section><div className="metric-list"><div><span>待补齐影片</span><b>{models.pending_videos||0} 部</b></div><div><span>推理设备</span><b>{accelerator.selected||"自动"}</b></div></div><p className="muted">删除权重不会删除既有 AI 索引；重新安装后可以补齐新影片或更新索引。</p>
      <div className="download-source-config"><h3>AI 下载源</h3><div><label>Hugging Face 国内镜像<input type="url" value={hfEndpoint} onChange={event=>setHfEndpoint(event.target.value)} placeholder="https://hf-mirror.com"/></label><label>PyPI 主镜像<input type="url" value={pipSources.indexUrl} onChange={event=>setPipSources({...pipSources,indexUrl:event.target.value})} placeholder="https://pypi.tuna.tsinghua.edu.cn/simple"/></label><label>PyTorch CPU 轮子源（可留空）<input type="url" value={pipSources.pytorchIndexUrl} onChange={event=>setPipSources({...pipSources,pytorchIndexUrl:event.target.value})} placeholder="https://download.pytorch.org/whl/cpu"/></label></div><button className="secondary" disabled={installing} onClick={saveDownloadSources}>保存下载源</button></div>
      <div className="proxy-config"><header><div><h3>HTTP/HTTPS 下载代理</h3><small>{proxy.enabled?"已启用：用于 OpenVINO 等非国内镜像来源":"已关闭：AI 下载直接连接目标站点"}</small></div><PreferenceSwitch title="使用下载代理" description="国内 Hugging Face 镜像始终直连；关闭时保留凭据" checked={proxy.enabled} onChange={enabled=>setProxy({...proxy,enabled})}/></header><div className="form-row"><label>代理地址<input type="url" value={proxy.url} onChange={event=>setProxy({...proxy,url:event.target.value})} placeholder="http://proxy.example:8080"/></label><label>用户名（可选）<input value={proxy.username} onChange={event=>setProxy({...proxy,username:event.target.value})}/></label></div><label>密码（可选）<input type="password" value={proxy.password} onChange={event=>setProxy({...proxy,password:event.target.value})} placeholder={models.proxy?.has_password?"已加密保存；留空保持不变":"可留空"}/></label><div><button className="secondary" disabled={installing} onClick={saveProxy}>保存代理设置</button><button className="secondary" disabled={installing} onClick={testProxy}><Wifi/>测试当前连接</button></div>{proxyTest&&<div className="proxy-results">{Object.entries(proxyTest).map(([name,result])=><span className={result.ok?"ok":"failed"} key={name}>{result.ok?<CheckCircle2/>:<AlertCircle/>}{name==="huggingface"?"Hugging Face 国内镜像":"OpenVINO"} · {result.ok?`${result.latency_ms} ms`:result.error}</span>)}</div>}</div>
      <details className="model-sources"><summary>全部模型下载地址</summary>{sourceLinks.map(([label,url])=><div key={label}><span><strong>{label}</strong><a href={url} target="_blank" rel="noreferrer">{url}</a></span><button className="icon-button mini" title="复制地址" onClick={()=>copy(url)}><Copy/></button><a className="icon-button mini" title="打开地址" href={url} target="_blank" rel="noreferrer"><ExternalLink/></a></div>)}</details>
      <div className="model-actions"><button className="secondary install-missing" disabled={installing||componentRows.every(([key])=>Boolean(models.operational_components?.[key]))} onClick={()=>installOnline("all")}>{installing?<RefreshCw className="spin"/>:<Download/>}安装或修复缺失组件</button>{models.visual_cleanup?.available&&<button className="secondary" disabled={installing} onClick={cleanupVisual}><Trash2/>清理重复权重 · {formatSize(models.visual_cleanup.reclaimable_bytes)}</button>}<a className="secondary" href={appUrl("/api/v1/models/offline-helper")} download="prepare-imagefind-models.py"><Download/>下载离线准备脚本</a><button className="secondary" disabled={installing} onClick={()=>modelInput.current?.click()}><Upload/>上传完整模型包</button><button className="secondary" disabled={installing} onClick={reconcile}><RefreshCw/>补齐 AI 索引</button><input ref={modelInput} hidden type="file" accept=".tar.gz,.tgz,application/gzip" onChange={event=>uploadModels(event.target.files?.[0])}/></div>
      {uploadInfo&&<div className="model-upload-details"><span><b>文件</b>{uploadInfo.filename}</span><span><b>大小</b>{formatSize(uploadInfo.size_bytes)}</span><span><b>SHA-256</b><code>{uploadInfo.sha256}</code></span><span><b>阶段</b>{modelJob?"校验 / 解压 / 启用":"已完成"}</span></div>}{modelMessage&&<p className="status-line"><Activity/>{modelMessage}</p>}{modelError&&<><div className="error"><AlertCircle/>{modelError}</div><div className="model-error-actions"><a href={models.sources?.visual_image||"https://huggingface.co/sentence-transformers/clip-ViT-B-32"} target="_blank" rel="noreferrer">查看下载地址</a><a href={appUrl("/api/v1/models/offline-helper")} download>下载离线脚本</a><button onClick={()=>modelInput.current?.click()}>上传模型包</button></div></>}</Sheet>}</>}</Sheet>}</section>
    {/* 「网络」分区的分区标题按原型（app.js L118 的「网络与来源」）。
        原型此分区放媒体来源与连接设置；正式版把存储、备份、Token、WebDAV
        也归到这里，因为原型没有承载它们的位置。 */}
    <section className={`panel settings-section ${section!=="account"?"hidden":""}`}><h2><UserCircle2/>账户</h2><p className="muted">管理账户资料与统一登录。</p>{section==="account"&&<AccountSettings/>}</section>
    <section className={`panel settings-section ${section!=="network"?"hidden":""}`}>{section==="network"&&<GlobalDownloadProxy/>}

      <h2><Wifi/>{SETTINGS_ROWS.network.heading}</h2>
      <p className="muted">{SETTINGS_ROWS.network.hint}</p>
    <div className="preference-item"><span><strong>媒体来源</strong><small>{sources.length} 个来源 · 本地目录、WebDAV 与 AList</small></span><button className="secondary" onClick={onSources}>管理来源</button></div><div className="preference-item"><span><strong>WebDAV 上传</strong><small>{webdavLoad.phase!=="ready"?"正在读取配置…":webdav?.enabled?"已开启": "未开启"}</small></span><button className="secondary" onClick={()=>setNetworkDialog('webdav')}>配置 WebDAV</button></div><div className="preference-item"><span><strong>访问凭据</strong><small>管理 REST API 与 WebDAV 专用 Token</small></span><button className="secondary" onClick={()=>setNetworkDialog('tokens')}>管理 Token</button></div>{networkDialog&&<Sheet title={networkDialog==='tokens'?'访问凭据':'WebDAV 上传配置'} className="form-sheet network-config-sheet" onClose={()=>setNetworkDialog(null)}>{networkDialog==='tokens'?<><h2><KeyRound/>REST API Token</h2><p className="muted">Token 仅在创建时显示一次。为外部脚本按需授予业务权限。</p>{tokensLoad.phase==="loading"||tokensLoad.phase==="idle"?<AsyncNotice compact label="正在加载 Token…"/>:tokensLoad.phase==="error"?<div className="error"><AlertCircle/><span>{tokensLoad.error}</span><button onClick={()=>void loadTokens()}>重试</button></div>:<><AutomationTokenForm onCreate={token=>{setCreated(token);void loadTokens()}}/><button className="secondary" onClick={async()=>{const value=await api<{token:string}>("/tokens",{method:"POST",body:JSON.stringify({name:`Token ${tokens.length+1}`,scopes:["admin"]})});setCreated(value.token);void loadTokens();}}><Plus/>创建管理员 Token</button>{created&&<code className="token-value">{created}</code>}<div className="token-list">{tokens.map(token=><div key={token.id}><span>{token.name}</span><small>{token.revoked_at?"已撤销":`${token.last_used_at?"最近使用":"未使用"} · ${(token.scopes||["admin"]).map((scope:string)=>({admin:"管理员",webdav:"WebDAV",'media:read':"媒体只读"} as Record<string,string>)[scope]||automationScopeLabels[scope]||scope).join("、")}`}</small>{!token.revoked_at&&<button onClick={()=>api(`/tokens/${token.id}`,{method:"DELETE"}).then(()=>loadTokens())}><Trash2/></button>}</div>)}</div></>}</>:<>
      <h2><Cloud/>WebDAV 后台上传</h2>
      <p className="muted">让支持 WebDAV 的手机或电脑软件把文件直接上传到 ImageFind；第一层目录作为合集，后续目录自动映射为章节或小节。</p>
      {(webdavLoad.phase!=="ready"||!webdav)&&(webdavLoad.phase==="error"?<div className="error"><AlertCircle/>{webdavLoad.error}<button onClick={()=>void loadWebdav()}>重试</button></div>:<AsyncNotice compact label="正在读取 WebDAV 配置…"/>)}
      {webdavLoad.phase==="ready"&&webdav&&<>
        {!webdav.direct_access&&<div className="warning-callout"><AlertCircle/><span><strong>直接 Web/API 访问未开启</strong>WebDAV 不经过飞牛 5666 网关。请先在飞牛“应用中心 → ImageFind → 配置”中开启直接访问，然后使用下方直连端口。</span></div>}
        <PreferenceSwitch title="启用 WebDAV 入口" description={webdav.direct_access?"关闭时保留目标媒体库和目录设置":"请先在飞牛应用配置中开启直接 Web/API 访问"} checked={webdav.enabled} disabled={!webdav.direct_access} onChange={enabled=>setWebdav({...webdav,enabled})}/>
        <div className="form-row webdav-fields"><label>默认可写媒体库<Select value={webdav.source_id||""} onChange={event=>setWebdav({...webdav,source_id:event.target.value||null})}><option value="">请选择</option>{sources.filter(source=>source.config.writable||source.config.driver==="alist"||source.config.storage_backend==="openlist_native").map(source=><option key={source.id} value={source.id}>{source.name} · {sourceLabel(source)}</option>)}</Select></label><label>目标基础目录（可选）<input value={webdav.relative_path} onChange={event=>setWebdav({...webdav,relative_path:event.target.value})} placeholder="例如：WebDAV 上传"/></label></div>
        <div className="webdav-connection"><span><strong>服务器地址（直连）</strong><code>{publicWebdavUrl}</code></span><button className="secondary" onClick={()=>{void navigator.clipboard?.writeText(publicWebdavUrl);toast("WebDAV 地址已复制")}}><Copy/>复制</button><span><strong>用户名</strong><code>{webdav.username}</code></span><span><strong>密码</strong><code>使用专用 REST API Token</code></span><button className="secondary webdav-token-create" disabled={webdavBusy} onClick={()=>void createWebdavToken()}><KeyRound/>创建专用 WebDAV Token</button>{webdavToken&&<div className="webdav-token-once" role="status"><strong>仅显示一次，请立即复制</strong><code>{webdavToken}</code><button className="secondary" onClick={()=>{void navigator.clipboard?.writeText(webdavToken);toast("WebDAV Token 已复制")}}><Copy/>复制 Token</button></div>}<p>飞牛 5666 只用于网页统一网关，不支持标准 WebDAV。客户端请填写上面的 <b>{webdav.direct_port}</b> 端口；用户名固定为 <b>imagefind</b>，密码使用未撤销的专用 Token。支持浏览、读取和上传，但不能删除已入库视频。</p></div>
        <button className="primary" disabled={webdavBusy||!webdav.direct_access||Boolean(webdav.enabled&&!webdav.source_id)} onClick={saveWebdav}>{webdavBusy?<RefreshCw className="spin"/>:<CheckCircle2/>}保存 WebDAV 设置</button>
        {webdavError&&<div className="error"><AlertCircle/>{webdavError}</div>}
      </>}
    </>}</Sheet>}</section>
    <section className={`panel storage-panel settings-section ${section!=="storage"?"hidden":""}`}><h2><HardDrive/>磁盘占用</h2>{storageLoad.phase==="error"&&!storage?<div className="empty compact async-error"><AlertCircle/><h3>磁盘统计加载失败</h3><p>{storageLoad.error}</p><button className="secondary" onClick={()=>void loadStorage()}><RefreshCw/>重试</button></div>:!storage?<><div className="disk-summary"><strong>正在统计…</strong><span>磁盘与分类占用</span><i><b style={{width:"100%"}}/></i></div><SkeletonRows count={7} label="正在统计磁盘占用…"/></>:<>{(storageLoad.refreshing||storageLoad.error)&&<div className={`async-update inline ${storageLoad.error?"failed":""}`}>{storageLoad.error?<AlertCircle/>:<RefreshCw className="spin"/>}<span>{storageLoad.error||"正在重新统计…"}</span></div>}<div className="disk-summary"><strong>{formatSize(storage.disk.used_bytes)} / {formatSize(storage.disk.total_bytes)}</strong><span>可用 {formatSize(storage.disk.available_bytes)} · ImageFind {formatSize(storage.app_bytes)}</span><i><b style={{width:`${Math.min(100,storage.disk.used_bytes/storage.disk.total_bytes*100)}%`}}/></i></div><div className="storage-categories">{Object.entries(storage.categories).map(([key,value])=><div key={key}><span>{storageLabel(key)}<small>{key==="ai_index"&&value.mode==="external"?"外部 Qdrant 无法统计":""}</small></span><b>{value.available?formatSize(value.bytes||0):"无法统计"}</b></div>)}</div><button className="secondary" disabled={storageLoad.refreshing} onClick={()=>void loadStorage(true)}><RefreshCw className={storageLoad.refreshing?"spin":""}/>重新统计</button></>}</section>
    <section className={`panel storage-panel-v2 settings-section ${section!=="storage"?"hidden":""}`}>{section==="storage"&&<StorageLocationsPanel onPlay={onDuplicatePlay} confirm={appConfirm} onChanged={onDuplicateChanged}/>}<header className="storage-heading"><div><h2><HardDrive/>存储空间</h2></div><button className="icon-button" disabled={storageLoad.refreshing||capacityLoading} aria-label="重新统计存储空间" onClick={()=>void Promise.all([loadStorage(true),loadCapacities(true)])}><RefreshCw className={storageLoad.refreshing||capacityLoading?"spin":""}/></button></header>{storageLoad.phase==="error"&&!storage?<div className="empty compact async-error"><AlertCircle/><h3>磁盘统计加载失败</h3><p>{storageLoad.error}</p><button className="secondary" onClick={()=>void loadStorage()}><RefreshCw/>重试</button></div>:!storage?<><div className="disk-summary"><strong>NAS 本地暂存 / 缓存</strong><span>NAS 暂存 · 正在读取磁盘与 ImageFind 占用</span><i><b style={{width:"100%"}}/></i></div><section className="source-capacities" aria-label="媒体来源容量"><header><strong>媒体来源容量</strong><small>正在刷新远端配额…</small></header></section><SkeletonRows count={7} label="正在统计存储空间…"/></>:<>{(storageLoad.refreshing||storageLoad.error)&&<div className={`async-update inline ${storageLoad.error?"failed":""}`}>{storageLoad.error?<AlertCircle/>:<RefreshCw className="spin"/>}<span>{storageLoad.error||"正在重新统计…"}</span></div>}<div className="disk-summary"><strong>NAS 本地暂存 / 缓存</strong><span>可用 {formatSize(storage.disk.available_bytes)} · 已用 {formatSize(storage.disk.used_bytes)} / {formatSize(storage.disk.total_bytes)} · ImageFind {formatSize(storage.app_bytes)}</span><i><b style={{width:`${Math.min(100,storage.disk.total_bytes?storage.disk.used_bytes/storage.disk.total_bytes*100:0)}%`}}/></i></div><section className="source-capacities" aria-label="媒体来源容量"><header><strong>媒体来源容量</strong><small>{capacityLoading?"正在刷新远端配额…":"容量查询不会扫描媒体文件"}</small></header>{sources.map(source=>{const value=capacities[source.id];const editing=capacityEdit?.sourceId===source.id;return <article className={editing?"editing":""} key={source.id}><span className="source-capacity-icon">{source.kind==="local"?<HardDrive/>:<Cloud/>}</span><div className="source-capacity-copy"><strong>{source.name}</strong><small>{!value?"等待容量数据":value.status==="available"?(value.provider==="manual"?"手工设置 · 不会自动同步云盘":`${value.scope==="remote"?"云盘":"本地来源"} · ${value.provider}`):value.reason||"此来源未提供配额"}</small>{value?.status==="available"&&<i><b style={{transform:`scaleX(${value.total_bytes?value.used_bytes/value.total_bytes:0})`}}/></i>}</div><div className="source-capacity-actions"><b>{!value||capacityLoading?"读取中":value.status==="available"?`可用 ${formatSize(value.available_bytes)}`:value.status==="unsupported"?"未提供配额":"暂时不可达"}</b>{source.kind!=="local"&&<button className="secondary" type="button" aria-expanded={editing} onClick={()=>editing?setCapacityEdit(null):beginCapacityEdit(source)}>{editing?"收起":value?.provider==="manual"?"修改":"设置容量"}</button>}</div>{editing&&capacityEdit&&<form className="capacity-override-form" onSubmit={saveCapacityOverride}><p>OpenList 没有提供可靠配额时，可手工填写云盘页面显示的数值。这里只影响容量展示，不会限制上传。</p><div className="form-row"><label>总容量（TiB）<input required inputMode="decimal" type="number" min="0.01" max="10240" step="0.01" value={capacityEdit.totalTib} onChange={event=>setCapacityEdit({...capacityEdit,totalTib:event.target.value,error:undefined})}/></label><label>可用容量（TiB）<input required inputMode="decimal" type="number" min="0" max="10240" step="0.01" value={capacityEdit.availableTib} onChange={event=>setCapacityEdit({...capacityEdit,availableTib:event.target.value,error:undefined})}/></label></div>{capacityEdit.error&&<div className="error" role="alert"><AlertCircle/>{capacityEdit.error}</div>}<footer>{value?.provider==="manual"&&<button type="button" className="danger-text" disabled={capacityEdit.busy} onClick={()=>void clearCapacityOverride()}>恢复自动读取</button>}<span/><button type="button" className="secondary" disabled={capacityEdit.busy} onClick={()=>setCapacityEdit(null)}>取消</button><button className="primary" disabled={capacityEdit.busy}>{capacityEdit.busy?<RefreshCw className="spin"/>:<CheckCircle2/>}保存容量</button></footer></form>}</article>})}</section><div className="storage-categories">{Object.entries(storage.categories).map(([key,value])=><article className="storage-category" key={key}><div className="storage-category-main"><span><strong>{storageLabel(key)}</strong>{storageEntryNote(value)&&<small>{storageEntryNote(value)}</small>}{key==="ai_index"&&value.mode==="external"&&<small>外部 Qdrant 无法统计</small>}</span><b>{value.available?formatSize(value.bytes||0):"无法统计"}</b></div>{value.children&&<StorageBreakdown>{value.children}</StorageBreakdown>}{key==="remote_cache"&&<div className="storage-category-actions"><button className="secondary" disabled={resourceBusy||!(value.children?.remote_media_cache?.reclaimable_bytes)} onClick={()=>void cleanupStorageTarget("remote_media")}><Trash2/>清理 AI 远程媒体</button><button className="secondary" disabled={resourceBusy||!(value.children?.rclone_vfs_cache?.reclaimable_bytes)} onClick={()=>void cleanupStorageTarget("rclone_vfs")}><Trash2/>清理旧 rclone 缓存</button></div>}{key==="preview_cache"&&<div className="storage-category-actions"><button className="secondary preview-cache-cleanup" disabled={cacheBusy} onClick={()=>void cleanupPreviewCache()}>{cacheBusy?<RefreshCw className="spin"/>:<Trash2/>}清理预览缓存{value.reclaimable_bytes?` · ${formatSize(value.reclaimable_bytes)}`:""}</button></div>}{key==="upload_recovery"&&<div className="storage-category-actions"><button className="secondary recovery-purge" disabled={recoveryBusy} onClick={()=>recoveryPreview?void confirmRecoveryPurge():void previewRecoveryPurge()}>{recoveryBusy?<RefreshCw className="spin"/>:<Trash2/>}{recoveryPreview?`删除 ${recoveryPreview.matched} 条恢复副本`:"清理全部恢复副本"}</button>{recoveryPreview&&!recoveryBusy&&<button className="secondary" onClick={()=>setRecoveryPreview(null)}>取消</button>}</div>}</article>)}</div>
      <div className={`storage-reconcile${Math.abs((storage.app_bytes||0)-storageCategorySum(storage.categories))>1024*1024?" unreconciled":""}`} role="status"><span>分类合计</span><b>{formatSize(storageCategorySum(storage.categories))} / {formatSize(storage.app_bytes||0)}</b><small>{Math.abs((storage.app_bytes||0)-storageCategorySum(storage.categories))>1024*1024?`相差 ${formatSize(Math.abs((storage.app_bytes||0)-storageCategorySum(storage.categories)))}（未归入任何分类）`:"统计一致"}</small></div>
      {storageNotice&&<div className={`storage-notice ${storageNotice.kind}`} role="status">{storageNotice.kind==="ok"?<CheckCircle2/>:<AlertCircle/>}<span>{storageNotice.text}</span></div>}
      {recoveryNotice&&<div className={`storage-notice ${recoveryNotice.kind}`} role="status">{recoveryNotice.kind==="ok"?<CheckCircle2/>:<AlertCircle/>}<span>{recoveryNotice.text}</span></div>}
      {recoveryPreview&&<div className="storage-notice ok" role="status"><Trash2/><span>试算：将删除 {recoveryPreview.matched} 条 · 约 {formatSize(recoveryPreview.will_free_bytes??recoveryPreview.freed_bytes??0)} · 跳过 {recoveryPreview.skipped_active} 项正在使用的副本（保留任务记录）</span></div>}
      </>}</section>
    <div className={`settings-section backup-section ${section!=="backup"?"hidden":""}`}><BackupPanel/></div>



    <section className={`panel resource-panel settings-section ${section!=="resources"?"hidden":""}`}>
      <header><div><h2><Activity/>资源保护</h2></div><button className={resources?.manual_pause?"primary":"secondary"} disabled={!resources||resourceBusy} onClick={toggleBackgroundTasks}>{resources?.manual_pause?<Play/>:<Pause/>}{resources?.manual_pause?"继续 AI 与扫描":"暂停 AI 与扫描"}</button><button className="secondary" disabled={!resources||resourceBusy} onClick={async()=>{try{setResources(await api<ResourceStatus>("/system/resources",{method:"PATCH",body:JSON.stringify({manual_transfer_pause:!resources?.manual_transfer_pause})}))}catch(error){toast((error as Error).message,"error")}}}>{resources?.manual_transfer_pause?"继续传输任务":"暂停传输任务"}</button></header>
      {resourcesLoad.phase==="error"&&!resources?<div className="error"><AlertCircle/>{resourcesLoad.error}</div>:resources?<>
        {resourcesLoad.error&&<div className="async-update inline failed"><AlertCircle/><span>{resourcesLoad.error}</span></div>}
        <div className="resource-profile" role="group" aria-label="后台性能档位">{(["quiet","balanced","turbo"] as ResourceProfile[]).map(profile=><button className={resources.profile===profile?"active":""} disabled={resourceBusy} key={profile} onClick={()=>void setResourceProfile(profile)}><strong>{({quiet:"安静",balanced:"平衡",turbo:"极速"} as const)[profile]}</strong><small>{({quiet:"机械盘或多人使用",balanced:"推荐，兼顾速度与响应",turbo:"设备空闲时加速"} as const)[profile]}</small></button>)}</div>
        <section className="gpu-mode-panel" aria-labelledby="gpu-mode-title"><header><div><h3 id="gpu-mode-title">AI GPU 推理模式</h3></div><Activity/></header><label className="gpu-device-select">推理显卡<Select value={resources.ai_gpu_device||"auto"} disabled={resourceBusy} onChange={event=>void setAiGpuDevice(event.target.value)}><option value="auto">自动选择</option>{(resources.accelerator?.devices||[]).filter(device=>device.startsWith("GPU")).map(device=><option key={device} value={device}>{resources.accelerator?.device_names[device]||device} · {device}</option>)}{resources.ai_gpu_device&&resources.ai_gpu_device!=="auto"&&!resources.accelerator?.devices.includes(resources.ai_gpu_device)&&<option value={resources.ai_gpu_device}>{resources.ai_gpu_device}（不可用）</option>}</Select><small>当前设备：{resources.accelerator?.effective_device||"CPU"}{resources.accelerator?.unavailable_reason?` · ${resources.accelerator.unavailable_reason}`:""}</small></label><div className="resource-profile gpu-mode-options" role="group" aria-label="AI GPU 推理模式">{(["low","balanced","throughput"] as AiGpuMode[]).map(mode=><button className={(resources.ai_gpu_mode||"balanced")===mode?"active":""} disabled={resourceBusy} key={mode} onClick={()=>void setAiGpuMode(mode)}><strong>{({low:"低占用",balanced:"平衡",throughput:"吞吐"} as const)[mode]}</strong><small>{({low:"1 stream · batch 1",balanced:"2 streams · batch 2 · 推荐",throughput:"3 streams · batch 4"} as const)[mode]}</small></button>)}</div><p className="muted">当前有效配置：{resources.ai_gpu_profile?.streams||2} streams · batch {resources.ai_gpu_profile?.batch_size||2}{resources.ai_gpu_profile?.degraded?"（主机资源持续受压，已自动降档）":""}。</p>{resources.gpu&&<div className={`gpu-hardware ${resources.gpu.supported?"available":"unsupported"}`}><span><Activity/></span><div><strong>{resources.gpu.supported?`Intel GPU 硬件占用 ${resources.gpu.utilization_percent==null?"采样中":`${resources.gpu.utilization_percent}%`}`:"GPU 硬件占用不可采集"}</strong><small>{resources.gpu.memory_supported?`独立显存 ${formatSize(resources.gpu.memory_used_bytes||0)} / ${formatSize(resources.gpu.memory_total_bytes||0)}`:"共享系统内存，无独立显存指标"}{resources.gpu.reason?` · ${resources.gpu.reason}`:""}</small></div><b>{resources.gpu.collector||"unsupported"}</b></div>}</section>
        <div className={`io-overview ${resources.io?.state||"normal"}`}><span><HardDrive/></span><div><strong>{resources.io?.state==="emergency"?"应用数据卷压力紧急":resources.io?.state==="paused"?"应用数据卷繁忙，后台让行":"应用数据卷 I/O 正常"}</strong><small>{resourceIoSummary(resources.io)}</small></div><b>{resources.io?.state==="emergency"?"紧急":resources.io?.state==="paused"?"受压":"正常"}</b></div>
        <div className="resource-lanes">{(["ai","transfer","download","scan"] as JobLane[]).map(lane=>{const value=resources.lanes?.[lane]||{limit:1,running:0,queued:0,paused:0};const state=value.paused>0?"paused":value.running?"running":value.queued?"queued":"idle";return <article className={state} key={lane}><header><strong>{jobLaneLabels[lane]}</strong><b>{value.paused>0?"让行":value.running?"运行中":value.queued&&value.pressure_reason?"等待资源":value.queued?"等待":"空闲"}</b></header><p>运行 {value.running} · 排队 {value.queued} · 并发 {value.limit}</p>{value.pressure_reason&&<small>{value.pressure_reason}</small>}</article>})}</div>
        {resources.compile_cache&&<div className="resource-cache"><header><div><strong>AI 编译缓存</strong><small>{Object.entries(resources.compile_cache.usage??{}).map(([name,value])=>`${name}: ${formatSize(value.used_bytes)} / ${formatSize(value.limit_bytes)}`).join(" · ")||"等待统计"}</small>{resources.compile_cache.checked_at&&<small>上次检查释放 {formatSize(resources.compile_cache.freed_bytes??0)}</small>}</div><button className="secondary" disabled={resourceBusy} onClick={()=>void cleanupCache(["compile_cache"],"清理 AI 编译缓存","清理空闲编译缓存后，首次推理需要重新编译。")}><Trash2/>清理编译缓存</button></header></div>}
        {resources.remote_cache?<div className="resource-cache"><header><div><strong>远程媒体缓存</strong><small>{resources.remote_cache.entries} 个完整文件 · {resources.remote_cache.downloading?"正在顺序缓存":"当前无下载"}</small></div><button className="secondary" disabled={resourceBusy||!resources.remote_cache.evictable_bytes} onClick={()=>void cleanupRemoteCache()}><Trash2/>清理空闲缓存</button></header><i><b style={{width:`${Math.min(100,resources.remote_cache.limit_bytes?resources.remote_cache.used_bytes/resources.remote_cache.limit_bytes*100:0)}%`}}/></i><footer><span>{formatSize(resources.remote_cache.used_bytes)} / {formatSize(resources.remote_cache.limit_bytes)}</span><span>活动 {formatSize(resources.remote_cache.active_bytes)} · 可清理 {formatSize(resources.remote_cache.evictable_bytes)}</span></footer></div>:<AsyncNotice compact label="正在读取远程缓存状态…"/>}
        <div className="metric-list"><div><span>CPU</span><b>{resources.cpu_percent}%</b></div><div><span>可用内存</span><b>{formatSize(resources.memory_available_bytes)}</b></div><div><span>运行 / 让行</span><b>{resources.running_jobs} / {resources.paused_jobs}</b></div><div><span>rclone 实例</span><b>{resources.rclone?`${resources.rclone.managed} 正常${resources.rclone.verifying?` · ${resources.rclone.verifying} 核验中`:""}${resources.rclone.unresolved?` · ${resources.rclone.unresolved} 待处理`:""}`:"正在读取"}</b></div><div><span>数据库</span><b>{resources.database?.pool_waiters?`连接排队 ${resources.database.pool_waiters}`:resources.database?.lock_retry_count?`事务冲突已恢复 ${resources.database.lock_retry_count} 次`:"PostgreSQL 正常"}</b></div></div>
        {resources.database&&Boolean(resources.database.pool_waiters)&&<div className="warning-callout"><Activity/><span><strong>服务繁忙，请稍候</strong></span></div>}{resources.pressure_reason&&<div className="warning-callout"><ShieldCheck/><span><strong>{resources.paused_jobs>0?"后台任务已自动让出资源":"新任务正在等待资源"}</strong>{resources.pressure_reason}；资源恢复后会自动继续，不会标记失败。</span></div>}{resources.rclone&&<details className="resource-diagnostics"><summary>诊断信息</summary><div className={`rclone-reconcile ${resources.rclone.verifying||resources.rclone.unresolved?"attention":"ready"}`}><span>{resources.rclone.verifying||resources.rclone.unresolved?<AlertCircle/>:<CheckCircle2/>}</span><div><strong>{resources.rclone.verifying?`${resources.rclone.verifying} 个旧实例正在安全核验`:resources.rclone.unresolved?`${resources.rclone.unresolved} 个实例身份无法确认`:"rclone 进程状态正常"}</strong><small>{resources.rclone.verifying?"每 60 秒自动采样；连续 3 次无连接、无 I/O 且观察满 2 分钟后安全回收":resources.rclone.unresolved?"注册身份与进程不一致，系统不会终止；可重启应用或人工检查":"没有重复计数；仅管理 ImageFind 自己创建的 rclone 实例"}</small><small>最近核验：{resources.rclone.last_checked_at?new Date(resources.rclone.last_checked_at).toLocaleString():"尚未执行"}{resources.rclone.reclaimed?` · 本次运行已回收 ${resources.rclone.reclaimed} 个`:""}</small></div><button className="secondary" disabled={rcloneBusy} onClick={()=>void reconcileRclone()}>{rcloneBusy?<RefreshCw className="spin"/>:<ShieldCheck/>}立即安全核验</button></div></details>}
        <p className="muted">平衡档默认限制后台总带宽，并在 I/O、CPU、内存或剩余空间达到阈值时自动让行。播放和前台 API 不限速，紧急保护不可关闭。</p>
      </>:<AsyncNotice compact label="正在读取设备资源与磁盘压力…"/>}
    </section>
  </div></div></div>;
}

// ---------------------------------------------------------------------------
// 任务中心（独立页面）：只拥有**非传输类后台任务** —— AI 识别（ai）与来源扫描（scan）。
// 边界：上传中心拥有 transfer / download；本页取数一律带 lanes=ai,scan（外加状态集合），
// 所以计数、分页与"重试全部失败"都只覆盖这两条通道，页面上不会出现传输类任务。
// 列表是列式表格（复用系统既有的文件表范式）：表头行 + 固定列 + 细线分隔 + 缺失值渲染 —
// 状态只出现在状态列（胶囊 + 状态格内的进度条），行背景与前导占位块不随状态着色。
// 状态分段与服务端同源：每个分段的角标就是那个查询自己的 total（不在前端数数）。
// ---------------------------------------------------------------------------
const OWNED_JOB_LANES:Array<[JobLane,string]>=[["ai","AI 识别"],["scan","来源扫描"]];
const EXTERNAL_JOB_LANES:JobLane[]=["transfer","download"];
const JOB_GROUP_PRIORITY:Record<string,number>={failed:0,active:1,waiting:2,ended:3};
const JOB_STATUS_TEXT:Record<string,string>={queued:"等待",paused:"让行",running:"进行中",completed:"已完成",cancelled:"已取消",failed:"失败"};
const JOB_STATUS_SEGMENTS:Array<{key:string;label:string;query:string}>=([
  ["moving","活动","statuses=queued,running,failed"],
  ["running","进行中","status=running"],
  ["waiting","等待中","status=queued"],
  ["failed","失败","status=failed"]
] as Array<[string,string,string]>).map(([key,label,query])=>({key,label,query}));
function jobSegment(key:string){return JOB_STATUS_SEGMENTS.find(item=>item.key===key)||JOB_STATUS_SEGMENTS[0]}

function jobGroupOf(job:Job){if(job.status==="failed")return "failed";if(job.status==="queued"||job.status==="paused")return "waiting";if(job.status==="completed"||job.status==="cancelled")return "ended";return "active"}
function jobResourceWait(job:Job){return job.status==="queued"&&Boolean((job.pause_reason||job.message||"").includes("可用内存不足"))}
function jobStatusText(job:Job,stale=false){if(stale)return "状态待回收";return jobResourceWait(job)?"资源等待":JOB_STATUS_TEXT[job.status]||job.status}
function jobChipTone(job:Job){const group=jobGroupOf(job);return group==="ended"?(job.status==="completed"?"ended":"cancelled"):group}
function relativeTime(iso?:string){
  if(!iso)return "—";
  const then=new Date(iso).getTime();
  if(!Number.isFinite(then))return "—";
  const minutes=Math.round((Date.now()-then)/60000);
  if(minutes<1)return "刚刚";
  if(minutes<60)return `${minutes} 分钟前`;
  const hours=Math.round(minutes/60);
  if(hours<24)return `${hours} 小时前`;
  const days=Math.round(hours/24);
  return days<30?`${days} 天前`:new Date(iso).toLocaleDateString("zh-CN");
}
function jobTerminal(job:Job){return job.status==="completed"||job.status==="cancelled"}
function jobLaneGlyph(lane:JobLane){return lane==="scan"?<Folder/>:<Activity/>}
// 原型（app.js L111）的任务表有一列「来源 / 目标」（如「本地媒体库」「WebDAV」）。
// 后端的 JobOut 没有来源字段，也不允许改接口 —— 这里用通道推出它实际读写的位置：
// AI 识别读写的都是本地媒体库索引，来源扫描读的是各媒体来源，传输通道落在上传中心。
function jobTarget(job:Job){
  const lane=job.lane||jobLaneForKind(job.kind);
  if(lane==="ai")return "本地媒体库";
  if(lane==="scan")return "媒体来源";
  if(lane==="transfer")return "上传中心";
  return "本地媒体库";
}
// 行必须能自证"这是哪一份工作"：主行是视频标题（后端新增 video_title），没有就退回类型名；
// 次行永远带类型 + 短 id 序号，所以哪怕 139 条 payload 完全一样，两行也不会无法区分。
const JOB_SHORT_ID_LENGTH=6;
// "job-alpha" ⇒ "alpha"，"9c2f8b1e-…-4a7f" ⇒ "…4a7f"：去掉分隔符再取末段，序号读起来才像序号。
// 只剥"job-/upload-/task-"这类通用前缀；带含义的 id 原样保留（"alpha" 不该变成 "balpha"）。
function jobShortId(id:string){
  const trimmed=id.trim();
  const stripped=trimmed.replace(/^(?:job|upload|task)[-_]/i,"");
  const compact=stripped.replace(/[^0-9a-zA-Z]+/g,"");
  if(compact.length<=JOB_SHORT_ID_LENGTH)return compact||trimmed;
  return compact.slice(-JOB_SHORT_ID_LENGTH);
}
function jobPrimary(job:Job){return job.video_title?.trim()||job.video_id||jobLabel(job.kind)}
function jobSecondary(job:Job){
  const head=[`${jobLabel(job.kind)} #${jobShortId(job.id)}`,job.attempts>1?`尝试 ${job.attempts} 次`:""].filter(Boolean).join(" · ");
  const tail=job.error||job.pause_reason||job.message||"";
  return tail?`${head} · ${tail}`:head;
}
function jobSummaryLine(job:Job){
  return [job.video_title||jobLabel(job.kind),jobLabel(job.kind),jobLaneLabels[job.lane||jobLaneForKind(job.kind)],jobStatusText(job),relativeTime(job.created_at),`尝试 ${job.attempts} 次`,job.error||job.pause_reason||job.message||""].filter(Boolean).join(" · ");
}
// 同一 kind + 同一 error 的失败行折叠成一行摘要：live 上 10 条 refresh_path
// 「OpenList 最终对象不存在或长度不一致」本质是同一个问题，不该占 10 行。
function groupFailedJobs(rows:Job[]){
  const buckets=new Map<string,{key:string;kind:string;error:string;jobs:Job[]}>();
  rows.forEach(job=>{
    if(job.status!=="failed")return;
    const key=`${job.kind}::${job.error||""}`;
    const existing=buckets.get(key);
    if(existing){existing.jobs.push(job);return}
    buckets.set(key,{key,kind:job.kind,error:job.error||"",jobs:[job]});
  });
  // 只有真正重复的失败才折叠；单条失败仍然是普通行（重试/取消按钮的既有语义不变）。
  const collapsed=new Set<string>();
  buckets.forEach(bucket=>{if(bucket.jobs.length>1)bucket.jobs.forEach(job=>collapsed.add(job.id))});
  const items:Array<{kind:"job";job:Job}|{kind:"group";bucket:{key:string;kind:string;error:string;jobs:Job[]}}>=[];
  const emitted=new Set<string>();
  rows.forEach(job=>{
    if(collapsed.has(job.id)){const key=`${job.kind}::${job.error||""}`;if(emitted.has(key))return;emitted.add(key);items.push({kind:"group",bucket:buckets.get(key)!});return}
    items.push({kind:"job",job});
  });
  return items;
}

function TaskRow({job,retrying,cancelling,onRetry,onCancel,onCopy,selectable=false,selected=false,onSelect,stale=false,blockingReason}:{job:Job;retrying:boolean;cancelling:boolean;onRetry:()=>void;onCancel:()=>void;onCopy:()=>void;selectable?:boolean;selected?:boolean;onSelect?:(checked:boolean)=>void;stale?:boolean;blockingReason?:string}){
  const [detailsOpen,setDetailsOpen]=useState(false);
  const lane=job.lane||jobLaneForKind(job.kind);
  const group=jobGroupOf(job);
  const running=group==="active"&&!stale;
  const percent=running?Math.round((job.progress||0)*100):null;
  const primary=jobPrimary(job);const secondary=jobSecondary(job);const label=jobLabel(job.kind);
  return <><article className={`task-row ${group} lane-${lane}${selected?" selected":""}${stale?" stale":""}`} data-job-id={job.id} data-stale={stale||undefined}>
    <span className={`cell-thumb kind kind-${lane}`} aria-label={jobLaneLabels[lane]} title={jobLaneLabels[lane]}>
      {jobLaneGlyph(lane)}
      {selectable&&<label className="row-select"><input type="checkbox" aria-label={`选择 ${primary}`} checked={selected} onChange={()=>onSelect?.(!selected)}/></label>}
    </span>
    <span className="cell-name task-detail-trigger" role="button" tabIndex={0} aria-label={`查看 ${primary} 的任务详情`} onClick={()=>setDetailsOpen(true)} onKeyDown={event=>{if(event.key==="Enter"||event.key===" "){event.preventDefault();setDetailsOpen(true)}}}>
      <strong title={primary}>{primary}</strong>
      <span title={secondary}>{secondary}</span>
    </span>
    <span className={`cell-status ${group}`}>
      <span className={`chip ${stale?"waiting":jobChipTone(job)}`}>{group==="failed"?<AlertCircle/>:stale||group==="waiting"?<Clock3/>:group==="ended"?<CheckCircle2/>:<Activity/>}{jobStatusText(job,stale)}</span>
      {!stale&&!jobTerminal(job)&&(percent===null
        ?<i className="cell-bar indeterminate" role="progressbar" aria-label={`${primary}，百分比未知`}><b/></i>
        :<i className="cell-bar" role="progressbar" aria-label={`${primary} 进度`} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{width:`${percent}%`}}/></i>)}
      {percent!==null&&<em className="cell-percent">{percent}%</em>}
      {stale&&<em className="cell-percent stale-note">系统报告没有运行中的任务</em>}
      {blockingReason&&<button type="button" className="task-resource-note link-button" onClick={()=>setDetailsOpen(true)} title={blockingReason}>等待资源 · 查看原因</button>}
    </span>
    <span className="cell-target"><Folder/><span>{jobTarget(job)}</span></span>
    <span className="cell-time">{relativeTime(job.created_at)}</span>
    <span className="cell-actions">
      {group==="failed"&&<button type="button" className="primary" disabled={retrying} onClick={onRetry} aria-label={`重试${label}`}>{retrying?<RefreshCw className="spin"/>:<RefreshCw/>}重试</button>}
      {!jobTerminal(job)&&group!=="failed"&&<button type="button" className="secondary job-cancel" disabled={cancelling} onClick={onCancel} aria-label={`取消${label}`}>{cancelling?<RefreshCw className="spin"/>:<X/>}取消</button>}
      <button type="button" className="icon-button" onClick={onCopy} aria-label={`复制${label}的任务信息`}><MoreVertical/></button>
    </span>
  </article>{detailsOpen&&<Sheet title="任务详情" className="form-sheet task-detail-sheet" onClose={()=>setDetailsOpen(false)}><h3>{primary}</h3><p className="sheet-intro">{secondary}</p><dl className="detail-fields"><div><dt>状态</dt><dd>{jobStatusText(job,stale)}</dd></div><div><dt>来源</dt><dd>{jobTarget(job)}</dd></div><div><dt>创建时间</dt><dd>{job.created_at?new Date(job.created_at).toLocaleString():"未知"}</dd></div><div><dt>任务编号</dt><dd>{job.id}</dd></div>{blockingReason&&<div><dt>等待原因</dt><dd>{blockingReason}</dd></div>}</dl>{job.error&&<p className="error">{job.error}</p>}{!stale&&percent!==null&&<div className="detail-progress"><progress max={100} value={percent}/><span>{percent}%</span></div>}<footer className="sheet-actions"><button className="secondary" onClick={onCopy}><Copy/>复制任务信息</button>{group==="failed"?<button className="primary" disabled={retrying} onClick={onRetry}><RefreshCw/>重试任务</button>:!jobTerminal(job)?<button className="secondary" disabled={cancelling} onClick={onCancel}><X/>取消任务</button>:<button className="primary" onClick={()=>setDetailsOpen(false)}>完成</button>}</footer></Sheet>}</>;
}

// 折叠行：一行摘要（N 条 · 类型 · 错误）+ 展开后的逐条明细，摘要自己带重试与清理。
function TaskGroupRow({kind,error,jobs,open,onToggle,retrying,cancelling,onRetry,onCancel,onCopy,onRetryGroup,onCleanupGroup,busy}:{kind:string;error:string;jobs:Job[];open:boolean;onToggle:(open:boolean)=>void;retrying:boolean;cancelling:boolean;onRetry:(job:Job)=>void;onCancel:(job:Job)=>void;onCopy:(job:Job)=>void;onRetryGroup:()=>void;onCleanupGroup:()=>void;busy:boolean}){
  const label=jobLabel(kind);
  const lastError=error||jobs[0]?.error||"未知错误";
  return <details className="task-group" data-group-kind={kind} open={open} onToggle={event=>onToggle((event.currentTarget as HTMLDetailsElement).open)}>
    <summary className="task-group-summary failed">
      <span className="cell-thumb kind kind-scan" aria-hidden="true"><AlertCircle/></span>
      <span className="cell-name">
        <strong>{`${jobs.length} 条 · ${label}`}</strong>
        <span title={lastError}>{lastError}</span>
      </span>
      <span className="cell-status failed"><span className="chip failed"><AlertCircle/>失败</span><em className="cell-percent">{open?"收起":"展开"}</em></span>
      <span className="cell-target"><Folder/><span>{new Set(jobs.map(jobTarget)).size===1?jobTarget(jobs[0]):"多个来源"}</span></span>
      <span className="cell-time">{relativeTime(jobs.reduce((oldest,job)=>job.created_at<oldest?job.created_at:oldest,jobs[0].created_at))}</span>
      <span className="cell-actions">
        <button type="button" className="primary" disabled={busy} onClick={event=>{event.preventDefault();onRetryGroup()}} aria-label={`重试这 ${jobs.length} 条${label}`}><RefreshCw/>重试</button>
        <button type="button" className="secondary" disabled={busy} onClick={event=>{event.preventDefault();onCleanupGroup()}} aria-label={`清理这 ${jobs.length} 条${label}`}><Trash2/>清理</button>
      </span>
    </summary>
    <div className="task-group-rows">
      {jobs.map(job=><TaskRow key={job.id} job={job} retrying={retrying} cancelling={cancelling} onRetry={()=>onRetry(job)} onCancel={()=>onCancel(job)} onCopy={()=>onCopy(job)}/>)}
    </div>
  </details>;
}

function TaskCentrePage({onUploads,onSources}:{onUploads:()=>void;onSources:()=>void}){
  const isMobile=useIsMobile();const [mobilePanel,setMobilePanel]=useMobilePanel();
  const [moreFilters,setMoreFilters]=useState(false);
  const [jobData,setJobData]=useState<JobPage>({items:[],page:1,page_size:10,total:0,pages:1,retryable_failed_count:0});
  const [jobLane,setJobLane]=useState<"all"|JobLane>("all");
  const [jobStatus,setJobStatus]=useState("moving");
  const [jobCounts,setJobCounts]=useState<Record<string,number>>({});
  const [jobsLoad,setJobsLoad]=useState<LoadStatus>(idleLoad());
  const [retryingJob,setRetryingJob]=useState("");
  const [retryingFailedJobs,setRetryingFailedJobs]=useState(false);
  const [cancellingJob,setCancellingJob]=useState("");
  const [status,setStatus]=useState("");const [error,setError]=useState("");
  const [resources,setResources]=useState<ResourceStatus|null>(null);
  // 208 条 / 21 页的页面必须能在服务端收窄：q 与 sort 都进查询串，改动一律回到第 1 页。
  const [query,setQuery]=useState("");const [queryDraft,setQueryDraft]=useState("");
  const [sort,setSort]=useState<JobSort>("recent");
  const [selected,setSelected]=useState<Set<string>>(new Set());
  const [batchBusy,setBatchBusy]=useState(false);
  const [openGroups,setOpenGroups]=useState<Set<string>>(new Set());
  const [groupBusy,setGroupBusy]=useState("");
  const [queueSummary,setQueueSummary]=useState<{queues:Record<string,{running:number;queued:number;failed:number}>;pending_videos:number;unavailable_components:string[]}>();
  const [queueAction,setQueueAction]=useState(false);
  const [externalFailed,setExternalFailed]=useState(0);
  const laneQuery=jobLane==="all"?"lanes=ai,scan":`lane=${jobLane}`;
  const statusQuery=jobSegment(jobStatus).query;
  // 列表与角标同源：两者都用同一个 lane+status+q+sort 过滤器集合。
  const readJobs=useCallback(async(page:number,signal:AbortSignal)=>{
    setJobsLoad(current=>({phase:current.phase==="ready"?"ready":"loading",refreshing:current.phase==="ready"}));
    try{
      const params=new URLSearchParams({page:String(page),page_size:"10",sort});
      if(query)params.set("q",query);
      const data=await api<JobPage>(`/jobs?${params}&${laneQuery}&${statusQuery}&view=worklist`,{signal});
      if(signal.aborted)return;
      setJobData(data);
      setJobsLoad({phase:"ready",refreshing:false});
    }catch(reason){if(signal.aborted)return;const message=(reason as Error).message;setJobsLoad(current=>current.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message})}
  },[laneQuery,query,sort,statusQuery]);
  // 每个状态分段的角标 = 那个分段自己查询的 total（只取 1 条正文，不搬数据）。
  const readCounts=useCallback(async(_page:number,signal:AbortSignal)=>{
    const rows=await Promise.all(JOB_STATUS_SEGMENTS.map(async segment=>{
      try{const data=await api<JobPage>(`/jobs?page=1&page_size=1&${laneQuery}&${segment.query}&view=worklist`,{signal});return [segment.key,data.total] as [string,number]}
      catch{return [segment.key,-1] as [string,number]}
    }));
    if(!signal.aborted)setJobCounts(Object.fromEntries(rows));
    try {
      const summary=await api<NonNullable<typeof queueSummary>>("/jobs/queue/summary",{signal});
      if(!signal.aborted)setQueueSummary(summary);
    } catch { /* Keep the last successful summary during a transient failure. */ }
  },[laneQuery]);
  // 非自有通道（transfer / download）的失败数：本页只给一行指路提示，不复制它们的任务。
  useEffect(()=>{
    const read=async()=>{if(document.hidden)return;try{const value=await api<JobPage>("/jobs?page=1&page_size=1&lanes=transfer,download&status=failed");setExternalFailed(value.total)}catch{/* 指路提示失败不影响本页 */}};
    void read();const timer=window.setInterval(()=>void read(),10000);document.addEventListener("visibilitychange",read);
    return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",read)};
  },[]);
  const loadJobs=usePollingLoader(readJobs,2500);
  const loadCounts=usePollingLoader(readCounts,10000);
  // 通道资源（/system/resources）只用来画两条自有通道的并发卡，以及判断
  // transfer / download 是否正在占用资源 —— 后者只给一行提示，不复制它们的任务。
  useEffect(()=>{
    const refresh=async()=>{if(document.hidden)return;try{setResources(await api<ResourceStatus>("/system/resources"))}catch{/* 资源条失败不阻塞任务列表 */}};
    void refresh();const timer=window.setInterval(()=>void refresh(),3000);return()=>window.clearInterval(timer);
  },[]);
  async function refreshAll(where=jobData.page){setSelected(new Set());await Promise.all([loadJobs(where),loadCounts()])}
  async function retryJob(job:Job){setRetryingJob(job.id);setError("");try{await api(`/jobs/${job.id}/retry`,{method:"POST",body:"{}"});setStatus(`${jobPrimary(job)}已重新排队`);await refreshAll()}catch(reason){setError((reason as Error).message)}finally{setRetryingJob("")}}
  async function runQueueAction(lane?:JobLane){
    if(lane&&!await appConfirm(`清除${jobLaneLabels[lane]}失败记录`,"会删除此队列的全部失败记录。影片、已有索引和活动任务会保留，缺失结果仍计入待补齐。",true))return;
    setQueueAction(true);setError("");
    try{
      if(lane){
        const result=await api<{removed:number}>(`/jobs/queue/${lane}/clear-failed`,{method:"POST",body:"{}"});
        toast(`已清除 ${result.removed} 条失败记录`);
      }else{
        const result=await api<{queued:number}>("/index/reconcile",{method:"POST",body:"{}"});
        toast(result.queued?`已安排 ${result.queued} 条索引任务`:"没有可安排的缺失项");
      }
      await refreshAll(1);
    }catch(reason){setError((reason as Error).message)}finally{setQueueAction(false)}
  }
  async function retryFailedJobs(){
    const count=jobData.retryable_failed_count;
    if(!count)return;
    const scope=jobLane==="all"?"AI 识别与来源扫描":jobLaneLabels[jobLane];
    if(!await appConfirm(`重试 ${count} 个失败任务`,`范围：${scope}。只会重新排队尚未被后续任务取代的失败记录；正在运行、已经完成或已被新任务接管的记录不会重复创建。`))return;
    setRetryingFailedJobs(true);setError("");
    try{
      const value=await api<{lane:string;retried:number;skipped:number;job_ids:string[]}>(`/jobs/retry-failed?${laneQuery}`,{method:"POST",body:"{}"});
      const message=value.retried?`已重新排队 ${value.retried} 个失败任务${value.skipped?`，跳过 ${value.skipped} 个`:""}`:"没有仍需重试的失败任务";
      setStatus(message);toast(message);await refreshAll(1);
    }catch(reason){setError((reason as Error).message)}finally{setRetryingFailedJobs(false)}
  }
  async function cancelJob(job:Job){setCancellingJob(job.id);setError("");try{await api(`/jobs/${job.id}/cancel`,{method:"POST",body:"{}"});setStatus(`${jobPrimary(job)}正在安全停止`);await refreshAll()}catch(reason){setError((reason as Error).message)}finally{setCancellingJob("")}}
  // 批量取消走 POST /v1/jobs/bulk-actions（上传中心批量语言的同一套交互，只是换了接口）。
  async function bulkCancel(){
    const ids=[...selected].filter(id=>{const job=jobData.items.find(item=>item.id===id);return job&&!jobTerminal(job)&&["queued","paused"].includes(job.status)});
    if(!ids.length)return;
    if(!await appConfirm(`取消 ${ids.length} 个等待中的任务`,"任务会停止并被标记为已取消；正在运行的任务请单独取消，避免中途打断。",true))return;
    setBatchBusy(true);setError("");
    try{
      const value=await api<{results:Array<{id:string;ok:boolean;error?:string}>}>("/jobs/bulk-actions",{method:"POST",body:JSON.stringify({job_ids:ids,action:"cancel"})});
      const failures=value.results.filter(item=>!item.ok);
      const message=failures.length?`${value.results.length-failures.length} 条已取消，${failures.length} 条失败：${failures[0].error||"状态不允许"}`:`已取消 ${value.results.length} 个等待中的任务`;
      setStatus(message);toast(message,failures.length?"error":"success");await refreshAll();
    }catch(reason){setError((reason as Error).message)}finally{setBatchBusy(false)}
  }
  // 折叠组的两个动作：重试整组 = 逐个 /jobs/{id}/retry；清理 = 契约里的 DELETE /v1/jobs/{job_id}。
  async function retryGroup(jobIds:string[]){
    if(!jobIds.length)return;
    setGroupBusy(jobIds.join(","));setError("");
    try{
      const results=await Promise.all(jobIds.map(async id=>{try{await api(`/jobs/${id}/retry`,{method:"POST",body:"{}"});return true}catch{return false}}));
      const done=results.filter(Boolean).length;const message=`已重新排队 ${done} / ${jobIds.length} 条`;
      setStatus(message);toast(message,done?"success":"error");await refreshAll();
    }finally{setGroupBusy("")}
  }
  async function cleanupGroup(jobs:Job[]){
    const ids=jobs.map(job=>job.id);
    if(!await appConfirm(`清理 ${ids.length} 条失败记录`,"这些记录会被永久删除，队列里不会再有它们；已经写入媒体库的结果不受影响。",true))return;
    setGroupBusy(ids.join(","));setError("");
    try{
      const results=await Promise.all(ids.map(async id=>{try{await api(`/jobs/${id}`,{method:"DELETE"});return true}catch{return false}}));
      const done=results.filter(Boolean).length;const message=`已删除 ${done} / ${ids.length} 条失败记录`;
      setStatus(message);toast(message,done?"success":"error");await refreshAll();
    }finally{setGroupBusy("")}
  }
  // 溢出动作：复制这一条任务的摘要（LAN 上走 http 时 Clipboard API 不可用，
  // 退回 execCommand；两条路都失败就把摘要显示出来，让用户手动复制）。
  async function copyJob(job:Job){
    const text=jobSummaryLine(job);
    try{
      if(navigator.clipboard?.writeText){await navigator.clipboard.writeText(text)}
      else{const area=document.createElement("textarea");area.value=text;area.setAttribute("readonly","");area.style.position="fixed";area.style.opacity="0";document.body.append(area);area.select();document.execCommand("copy");area.remove()}
      toast("任务信息已复制");
    }catch{toast(text,"error")}
  }
  // 队列被暂停时最误导人的一件事：lane 卡还写着"运行 1 · 排队 139"。
  // 这里以 /v1/system/resources 为准，把暂停状态顶到页面最上方并提供对称的恢复动作。
  const queuedOwned=OWNED_JOB_LANES.reduce((total,[lane])=>total+(resources?.lanes?.[lane]?.queued||0),0);
  const pausedReason=[resources?.lanes?.ai?.pressure_reason||resources?.lanes?.scan?.pressure_reason,resources?.io?.state==="paused"?"I/O 受限":""].filter(Boolean).join("；");
  const queuePaused=Boolean(resources?.manual_pause||resources?.lanes?.ai?.pressure_reason?.includes("暂停")||resources?.lanes?.scan?.pressure_reason?.includes("暂停"));
  // 残留的 running 行：/v1/system/resources 才是运行事实的来源。当它报告 0 个运行中任务时，
  // 列表里那些 running 行只是上一次异常退出留下的记录（后端的 recover_lost_heartbeats 会
  // 在 5 分钟后回收它们），页面不能再宣称"进行中"。
  const runningDenied=resources?.running_jobs===0&&!queuePaused;
  const staleRunning=(job:Job)=>runningDenied&&jobGroupOf(job)==="active";
  async function resumeQueue(){
    setError("");
    try{
      // 契约指定：横幅按钮用对称的别名 POST /v1/system/resources/resume（PATCH manual_pause:false 等价）。
      const value=await api<{manual_pause:boolean;manual_transfer_pause?:boolean;pressure_reason:string|null}>("/system/resources/resume",{method:"POST",body:"{}"});
      setResources(current=>current?{...current,manual_pause:value.manual_pause,pressure_reason:value.pressure_reason||undefined}:current);
      toast("AI 与扫描已恢复");
      await Promise.all([loadJobs(jobData.page),loadCounts()]);
    }catch(reason){setError((reason as Error).message)}
  }
  const blocking=EXTERNAL_JOB_LANES.filter(lane=>{const value=resources?.lanes?.[lane];return Boolean(value&&(value.running>0||value.paused>0||value.pressure_reason))});
  const rows=jobData.items.slice().sort((a,b)=>JOB_GROUP_PRIORITY[jobGroupOf(a)]-JOB_GROUP_PRIORITY[jobGroupOf(b)]);
  const grouped=useMemo(()=>groupFailedJobs(rows),[rows]);
  const movingCount=jobCounts.moving;
  const emptyText=movingCount===0?"这里暂时没有任务":"当前状态下没有任务";
  const selectableCount=rows.filter(job=>!jobTerminal(job)&&["queued","paused"].includes(job.status)).length;
  // 原型（taskPage）的工具栏只有**一行**：左侧类型分段，右侧一个状态下拉。
  // 正式版的搜索、排序、通道并发、可区分性自检收在「更多筛选」里，默认折叠。
  const taskStatusSelect=(<label className="task-status-select"><span className="sr-only">任务状态</span><Select aria-label="任务状态" value={jobStatus} onChange={event=>{setJobStatus(event.target.value);setSelected(new Set())}}>{JOB_STATUS_SEGMENTS.map(segment=><option key={segment.key} value={segment.key}>{segment.label}</option>)}</Select></label>);
  const taskSearchControls=(    <form className="task-search-bar" role="search" onSubmit={event=>{event.preventDefault();setSelected(new Set());const next=queryDraft.trim();if(next===query)void loadJobs(1);else setQuery(next)}}>
      <label className="task-search"><span className="sr-only">搜索任务</span><Search/><input value={queryDraft} onChange={event=>setQueryDraft(event.target.value)} placeholder="搜索类型、消息、错误或视频标题"/><button className="secondary" type="submit" aria-label="搜索后台任务">搜索</button></label>
      <label className="task-sort"><span>排序</span><Select aria-label="任务排序" value={sort} onChange={event=>{const next=event.target.value as JobSort;setSort(next);setSelected(new Set())}}>{JOB_SORTS.map(([key,label])=><option key={key} value={key}>{label}</option>)}</Select></label>
      {query&&<button type="button" className="secondary task-search-clear" onClick={()=>{setQuery("");setQueryDraft("");setSelected(new Set())}}><X/>清除搜索「{query}」</button>}
      <span className="task-search-total" role="status">{query?`「${query}」命中 ${jobData.total} 条`:`当前筛选共 ${jobData.total} 条`}</span>
    </form>);
  return <div className="page task-center">
    <PageHead title={PAGE_HEAD.tasks.title} subtitle={PAGE_HEAD.tasks.subtitle} back actions={<button className="secondary job-retry-all" disabled={retryingFailedJobs||!jobData.retryable_failed_count} onClick={()=>void retryFailedJobs()} title={jobData.retryable_failed_count?`${jobData.retryable_failed_count} 条可重试`:"没有可重试的失败任务"}>{retryingFailedJobs?<RefreshCw className="spin"/>:<RefreshCw/>}{retryingFailedJobs?"正在重试":PAGE_ACTIONS.retryFailed}</button>}/>
    <section className="resource-lanes task-queue-cards" aria-label="任务队列">
      {OWNED_JOB_LANES.map(([lane,label])=>{
        const counts=queueSummary?.queues[lane];
        return <article key={lane}>
          <header><button type="button" className="link-button" onClick={()=>{setJobLane(lane);setJobStatus("moving");setSelected(new Set())}}>{label}</button></header>
          <p>进行中 {counts?.running??"—"} · 等待中 {counts?.queued??"—"}</p>
          {lane==="ai"&&<p>待补齐 {queueSummary?.pending_videos??"—"} 部影片</p>}
          {lane==="ai"&&!!queueSummary?.unavailable_components.length&&<small>暂不可运行：{queueSummary.unavailable_components.map(name=>({visual:"画面语义",ocr:"OCR",faces:"人物识别"}[name]??name)).join("、")}</small>}
          {!!counts?.failed&&<><button className="secondary" onClick={()=>{setJobLane(lane);setJobStatus("failed");setSelected(new Set())}}>失败 {counts.failed} 条</button><button className="secondary" disabled={queueAction} onClick={()=>void runQueueAction(lane)}>清除失败</button></>}
          {lane==="ai"&&<button className="secondary" disabled={queueAction||!queueSummary?.pending_videos} onClick={()=>void runQueueAction()}>仅处理缺失项</button>}
          {lane==="scan"&&<button className="secondary" onClick={onSources}>管理来源</button>}
        </article>;
      })}
    </section>

    {status&&<p className="status-line"><Activity/>{status}</p>}
    {error&&<div className="error"><AlertCircle/>{error}</div>}
    {/* 原型 taskPage 的工具栏：一行，左侧类型分段 + 右侧状态下拉。 */}
    <div className="toolbar task-toolbar">
      <nav className="tabs job-lane-filters" role="group" aria-label="任务通道">
        {([["all","全部"],...OWNED_JOB_LANES] as Array<[string,string]>).map(([key,label])=><button key={key} type="button" aria-pressed={jobLane===key} className={`tab ${jobLane===key?"active":""}`} onClick={()=>{setJobLane(key as "all"|JobLane);setSelected(new Set())}}>{label}</button>)}
      </nav>
      <button type="button" className={`icon-button task-more-filters${moreFilters?" active":""}`} aria-expanded={moreFilters} aria-label="更多筛选与任务工具" onClick={()=>setMoreFilters(value=>!value)}><SlidersHorizontal/></button>
      <span className="push"/>
      {taskStatusSelect}
    </div>
    {moreFilters&&<div className="task-more-panel">{queuePaused&&<div className="task-pause-banner" role="alert" data-queue-paused="true"><Pause/><div><strong>AI 与扫描已暂停 · {queuedOwned} 条排队中</strong><small>{pausedReason?`原因：${pausedReason}。`:"队列处于手动暂停状态。"}</small></div><button type="button" className="primary" onClick={()=>void resumeQueue()}><Play/>恢复</button></div>}{externalFailed>0&&<p className="task-context-note"><button className="link-button" onClick={onUploads}>在上传中心查看 {externalFailed} 条失败记录</button></p>}{taskSearchControls}<section className="lane-strip" aria-label="本页通道并发">
      {OWNED_JOB_LANES.map(([lane,label])=>{const value=resources?.lanes?.[lane];const note=value?.pressure_reason;const running=queuePaused?0:value?.running||0;return <article className={!queuePaused&&note?"paused":running?"running":"idle"} key={lane} title={note||undefined}><strong>{label}</strong><span>{`运行 ${running}`} · 排队 {value?.queued||0}</span>{queuePaused?<b className="quiet">已暂停</b>:note?<b>让行</b>:<b className="quiet">并发 {value?.limit||1}</b>}</article>})}
    </section><button type="button" className="secondary" disabled={jobsLoad.refreshing} onClick={()=>void Promise.all([loadJobs(jobData.page),loadCounts()])}><RefreshCw className={jobsLoad.refreshing?"spin":""}/>刷新任务列表</button></div>}
    {mobilePanel&&<Sheet title="筛选与管理" className="task-management-sheet" onClose={()=>setMobilePanel(false)}><div className="panel-controls">{taskStatusSelect}{taskSearchControls}{jobData.retryable_failed_count>0&&<button className="secondary job-retry-all" disabled={retryingFailedJobs} onClick={()=>void retryFailedJobs()}><RefreshCw/>重试失败任务 ({jobData.retryable_failed_count})</button>}<button className="secondary" disabled={jobsLoad.refreshing} onClick={()=>void Promise.all([loadJobs(jobData.page),loadCounts()])}><RefreshCw/>刷新任务</button></div></Sheet>}
    {selected.size>0&&<div className="upload-selection-bar task-selection-bar" role="status"><strong>已选择 {selected.size} 条</strong><span/><button className="danger-text" disabled={batchBusy||!selectableCount} onClick={()=>void bulkCancel()}>{batchBusy?<RefreshCw className="spin"/>:<X/>}批量取消</button><button className="icon-button" aria-label="清除选择" onClick={()=>setSelected(new Set())}><X/></button></div>}
    {jobsLoad.phase==="loading"||jobsLoad.phase==="idle"?<AsyncNotice label="正在加载任务…"/>
      :jobsLoad.phase==="error"?<div className="empty compact async-error"><AlertCircle/><h3>任务加载失败</h3><p>{jobsLoad.error}</p><button className="secondary" onClick={()=>void loadJobs(jobData.page)}><RefreshCw/>重试</button></div>
      :<>
        <div className="data-table task-table">
          <div className="row-head-line" aria-hidden="true">
            <span className="cell-thumb-spacer"/><span className="cell-name">{TASK_TABLE.jobHeaders[0]}</span><span className="cell-status">{TASK_TABLE.jobHeaders[1]}</span><span className="cell-target">{TASK_TABLE.jobHeaders[2]}</span><span className="cell-time">{TASK_TABLE.jobHeaders[3]}</span><span className="cell-actions">{TASK_TABLE.jobHeaders[4]}</span>
          </div>
          <div className="task-list">{grouped.map(item=>item.kind==="group"
            ?<TaskGroupRow key={`group-${item.bucket.key}`} kind={item.bucket.kind} error={item.bucket.error} jobs={item.bucket.jobs} open={openGroups.has(item.bucket.key)} onToggle={open=>setOpenGroups(current=>{const next=new Set(current);if(open)next.add(item.bucket.key);else next.delete(item.bucket.key);return next})} retrying={false} cancelling={false} onRetry={job=>void retryJob(job)} onCancel={job=>void cancelJob(job)} onCopy={job=>void copyJob(job)} onRetryGroup={()=>void retryGroup(item.bucket.jobs.map(job=>job.id))} onCleanupGroup={()=>void cleanupGroup(item.bucket.jobs)} busy={groupBusy===item.bucket.jobs.map(job=>job.id).join(",")}/>
            :<TaskRow key={item.job.id} job={item.job} stale={staleRunning(item.job)} blockingReason={["queued","paused"].includes(item.job.status)?resources?.lanes?.[item.job.lane||jobLaneForKind(item.job.kind)]?.pressure_reason||resources?.pressure_reason||(queuePaused?"队列已手动暂停":blocking.length?`${blocking.map(lane=>jobLaneLabels[lane]).join("、")}正在占用系统资源，任务等待资源恢复`:undefined):undefined} retrying={retryingJob===item.job.id} cancelling={cancellingJob===item.job.id} selectable={!jobTerminal(item.job)&&["queued","paused"].includes(item.job.status)} selected={selected.has(item.job.id)} onSelect={checked=>setSelected(current=>{const next=new Set(current);if(checked)next.add(item.job.id);else next.delete(item.job.id);return next})} onRetry={()=>void retryJob(item.job)} onCancel={()=>void cancelJob(item.job)} onCopy={()=>void copyJob(item.job)}/>)}</div>
          {/* 空态放在表内：原型（app.js L111）的表头常驻，列名属于设计而不依赖是否有数据。 */}
          {!rows.length&&<div className="empty"><Activity/><h3>{emptyText}</h3><p>上传与下载进度请在上传中心查看。</p>{query&&<button className="secondary" onClick={()=>{setQuery("");setQueryDraft("")}}><X/>清除搜索条件</button>}{!query&&jobStatus!=="moving"&&typeof movingCount==="number"&&movingCount>0&&<button className="secondary" onClick={()=>setJobStatus("moving")}><RefreshCw/>查看未结束任务</button>}{!query&&jobStatus==="moving"&&typeof movingCount==="number"&&movingCount===0&&<button className="secondary" onClick={onUploads}><Upload/>去上传中心</button>}</div>}
          <div className="table-end"><span>共 {jobData.total} 条{query?` · 已按「${query}」筛选`:""}</span></div>
        </div>
        {jobData.pages>1&&<nav className="transfer-pagination" aria-label="任务分页"><button className="secondary" disabled={jobData.page<=1} onClick={()=>void loadJobs(jobData.page-1)}>上一页</button><span>第 {jobData.page} / {jobData.pages} 页<small>共 {jobData.total} 条</small></span><button className="secondary" disabled={jobData.page>=jobData.pages} onClick={()=>void loadJobs(jobData.page+1)}>下一页</button></nav>}
      </>}
    <p className="note"><Activity/><button type="button" className="link-button" onClick={onUploads}>上传与后台下载的进度在上传中心</button></p>
  </div>;
}


function restoredNavigation(){const state=window.history.state?.imagefindNavigation as AppHistoryState|undefined;return state&&["home","search","library","series","uploads","tasks","tags","actors","profile","settings","player"].includes(state.page)?state:undefined}

type RecentSearch = {
  id:string;
  status:"queued"|"running"|"completed"|"failed"|"cancelled";
  label:string;
  is_image?:boolean;
  created_at:string;
};

type SearchTaskPage = {items:Result[];next_cursor:number|null;total_candidates:number;query_notice?:string};
const searchTaskActive=(task:RecentSearch)=>task.status==="queued"||task.status==="running";
const searchTaskLabels={queued:"排队中",running:"搜索中",completed:"已完成",failed:"失败",cancelled:"已取消"};

export default function App() {
  const [configured,setConfigured]=useState<boolean|null>(null); const [authenticated,setAuthenticated]=useState(false);
  const [liveEvents,setLiveEvents]=useState(false);
  const [accessMode,setAccessMode]=useState<AccessMode>(appBase==="/"?"direct":"gateway");const [gatewayError,setGatewayError]=useState("");
  const [page,setPage]=useState<Page>(()=>restoredNavigation()?.page||(location.hash.startsWith("#/settings")?"settings":"home"));
  // 唯一断点判断：≤720px 使用顶部导航与频道（无固定底栏），>720px 使用分组侧栏。
  const isMobile=useMediaQuery(MOBILE_QUERY);
  const [sources,setSources]=useState<Source[]>([]); const [videos,setVideos]=useState<Video[]>([]); const [uploads,setUploads]=useState<UploadTask[]>([]);const [queueEntries,setQueueEntries]=useState<QueueEntry[]>([]);const [uploadPage,setUploadPage]=useState<UploadPage>({items:[],status_items:[],active_count:0,failed_count:0,page:1,page_size:10,total:0,pages:1});const [downloads,setDownloads]=useState<DownloadTask[]>([]);
  const [groups,setGroups]=useState<TagGroup[]>([]);
  const [profile,setProfile]=useState<Profile|null>(null);const [collections,setCollections]=useState<CollectionItem[]>([]);
  const [loadStatus,setLoadStatus]=useState<Record<AppResource,LoadStatus>>({home:idleLoad(),sources:idleLoad(),videos:idleLoad(),uploads:idleLoad(),downloads:idleLoad(),people:idleLoad(),actors:idleLoad(),groups:idleLoad(),preferences:idleLoad(),activity:idleLoad(),profile:idleLoad(),collections:idleLoad()});
  const [homeFeed,setHomeFeed]=useState<HomeFeed|null>(null);const [homeBrowseKey,setHomeBrowseKey]=useState<string|null>(()=>{const state=restoredNavigation();return state?.kind==="page"?state.homeSection||null:null});const [homeBrowseItems,setHomeBrowseItems]=useState<Video[]>([]);const [homeBrowseBusy,setHomeBrowseBusy]=useState(false);const [homeBrowseDone,setHomeBrowseDone]=useState(false);const [collectionRoute,setCollectionRoute]=useState<CollectionRoute>(()=>{const state=restoredNavigation();return state?.kind==="page"&&state.page==="series"?{mode:state.collectionMode||(state.collectionId?"detail":"index"),id:state.collectionId}:{mode:"index"}});
  const [preferences,setPreferences]=useState<Preferences>({autoplay:true,mask_covers:false,theme:storedTheme(),home_video_columns:2,upload_paths:{}});const [activity,setActivity]=useState<ActivityItem[]>([]);const [unread,setUnread]=useState(0);
  // 「减少动态效果」（原型 app.js L118 的开关）是纯前端表现，不需要后端字段：
  // 与原型一致地记在本地，并只切 html.reduce-motion 类。SSR/隐私模式下读不到就退回 false。
  const [reduceMotion,setReduceMotion]=useState(()=>{try{return localStorage.getItem("imagefind:reduce-motion")==="1"}catch{return false}});
  useEffect(()=>{document.documentElement.classList.toggle("reduce-motion",reduceMotion);try{localStorage.setItem("imagefind:reduce-motion",reduceMotion?"1":"0")}catch{/* private mode */}},[reduceMotion]);
  const [searchPanel,setSearchPanel]=useState(false);
  // 桌面端的筛选展开态独立于手机端的面板：原型桌面工具栏只有一行
  // （类型分段 + 结果数），筛选控件默认收起。
  const [searchFiltersOpen,setSearchFiltersOpen]=useState(false);
  const [query,setQuery]=useState(()=>{try{return sessionStorage.getItem("imagefind:query")||""}catch{return ""}}); const [results,setResults]=useState<Result[]>([]); const [searchBusy,setSearchBusy]=useState(false); const [searchMoreBusy,setSearchMoreBusy]=useState(false);const [searchCursor,setSearchCursor]=useState<number|null>(null);const [searchTotal,setSearchTotal]=useState(0); const [error,setError]=useState("");const [searchNotice,setSearchNotice]=useState("");
  const [detailRefreshError,setDetailRefreshError]=useState<{id:string;message:string}|null>(null);
  const [detailRefreshing,setDetailRefreshing]=useState(false);
  const [activeVideo,setActiveVideo]=useState<Video|null>(null); const [playbackQueue,setPlaybackQueue]=useState<Video[]>([]); const [startMs,setStartMs]=useState(0); const [previousPage,setPreviousPage]=useState<Page>("home");
  const refreshEditedVideo=useCallback(async(id:string)=>{
    setDetailRefreshing(true);
    try{
      const updated=await api<Video>(`/videos/${encodeURIComponent(id)}`);
      setActiveVideo(current=>current?.id===updated.id?updated:current);
      setVideos(rows=>rows.map(item=>item.id===updated.id?updated:item));
      setResults(rows=>rows.map(item=>item.video_id===updated.id?{...item,display_name:updated.title||updated.display_name,catalog_code:updated.catalog_code}:item));
      setDetailRefreshError(null);
    }catch(reason){setDetailRefreshError({id,message:`保存成功，详情刷新失败：${(reason as Error).message}`})}
    finally{setDetailRefreshing(false)}
  },[]);
  const [uploadOpen,setUploadOpen]=useState(false); const [editVideo,setEditVideo]=useState<Video|null>(null); const [masked,setMasked]=useState(false);const [appearanceOpen,setAppearanceOpen]=useState(false);const [resolvedDark,setResolvedDark]=useState(()=>document.documentElement.dataset.theme==="dark");const [notificationsOpen,setNotificationsOpen]=useState(false);const [accountOpen,setAccountOpen]=useState(false);
  useEffect(()=>{
    if(!uploadOpen)return;
    const prior=window.history.state;window.history.pushState({...prior,imagefindUploadDialog:true},"");
    const back=()=>setUploadOpen(false);window.addEventListener("popstate",back);
    return()=>{window.removeEventListener("popstate",back);if(window.history.state?.imagefindUploadDialog)window.history.back()};
  },[uploadOpen]);
  const [searchFilters,setSearchFilters]=useState<{media_type?:"all"|"image"|"video";source_ids:string[];recognition_types:RecognitionType[];min_width?:number;has_people?:boolean;min_duration_ms?:number;tag_ids:string[];sort:"relevance"|"newest"|"duration"}>(()=>{try{const saved=JSON.parse(sessionStorage.getItem("imagefind:search-filters")||"null");if(saved&&Array.isArray(saved.source_ids)&&Array.isArray(saved.recognition_types)&&Array.isArray(saved.tag_ids)&&["relevance","newest","duration"].includes(saved.sort))return saved}catch{/* private mode */}return {source_ids:[],recognition_types:[],tag_ids:[],sort:"relevance" as const}});
  useEffect(()=>{try{sessionStorage.setItem("imagefind:query",query);sessionStorage.setItem("imagefind:search-filters",JSON.stringify(searchFilters))}catch{/* private mode */}},[query,searchFilters]);
  const [pullDistance,setPullDistance]=useState(0);const [pullPhase,setPullPhase]=useState<PullRefreshPhase>("idle");const pullGesture=useRef({active:false,x:0,y:0});const pullDistanceRef=useRef(0);const pullSettleTimer=useRef<number|undefined>(undefined);
  const imageInput=useRef<HTMLInputElement>(null);
  const [imageSearchOpen,setImageSearchOpen]=useState(false);
  const [recentSearches,setRecentSearches]=useState<RecentSearch[]>([]);
  const [recentSearchOpen,setRecentSearchOpen]=useState(false);
  const [recentSearchError,setRecentSearchError]=useState("");
  const [searchUploading,setSearchUploading]=useState(false);
  const [currentSearchTask,setCurrentSearchTask]=useState<string|null>(null);
  const displayedSearchTask=useRef<string|null>(null);
  const recentSearchRequest=useRef<Promise<void>|null>(null);
  const refreshRecentSearches=useCallback(()=>{
    if(recentSearchRequest.current)return recentSearchRequest.current;
    const pending=api<RecentSearch[]>("/search-tasks").then(tasks=>{
      setRecentSearches(tasks);setRecentSearchError("");
    }).catch(reason=>setRecentSearchError((reason as Error).message)).finally(()=>{
      recentSearchRequest.current=null;
    });
    recentSearchRequest.current=pending;
    return pending;
  },[]);
  const appearancePanel=useRef<HTMLSpanElement>(null);
  const pendingCollection=useRef<string|undefined>(undefined);
  const pageRef=useRef<Page>("home");const videosRef=useRef<Video[]>([]);const uploadPageNumber=useRef(1);const uploadRequestSequence=useRef(0);const pendingScroll=useRef<number|null>(null);
  // 侧栏「任务中心」角标：与上传角标同一套轻轮询（page_size=1，15s），必须在任何提前 return 之前。
  const jobCounts=useJobFailureCounts(authenticated);
  const sidebarStorage=useSidebarStorage(authenticated&&!isMobile);
  useEffect(()=>()=>window.clearTimeout(pullSettleTimer.current),[]);
  useEffect(()=>{if(page!=="home"&&pullPhase!=="idle"){window.clearTimeout(pullSettleTimer.current);pullGesture.current.active=false;pullDistanceRef.current=0;setPullDistance(0);setPullPhase("idle")}},[page,pullPhase]);

  const check=useCallback(async()=>{
    try{
      const status=await api<{configured:boolean;access_mode?:AccessMode}>("/status");
      const mode=status.access_mode||"direct";setConfigured(status.configured);setAccessMode(mode);setGatewayError("");
      if(!status.configured){setAuthenticated(false);if(mode==="gateway")setGatewayError("ImageFind 尚未初始化，请先开启直接 Web 入口设置回退密码。");return}
      try{
        const me=await api<{csrf?:string}>("/auth/me");if(me.csrf)setCsrf(me.csrf);
        if(mode==="gateway"){
          const media=await api<{gateway_media_token:string}>("/auth/gateway/media-token",{method:"POST",body:"{}"});
          setGatewayMediaToken(media.gateway_media_token);
        }else setGatewayMediaToken("");
        setAuthenticated(true);
      }catch(reason){
        setCsrf("");setGatewayMediaToken("");
        if(mode!=="gateway"){setAuthenticated(false);return}
        setGatewaySession("");
        try{const value=await api<{csrf_token:string;gateway_session_token:string;gateway_media_token:string}>("/auth/gateway",{method:"POST",body:"{}"});setGatewaySession(value.gateway_session_token);setGatewayMediaToken(value.gateway_media_token);setCsrf(value.csrf_token);await api("/auth/me");setAuthenticated(true)}
        catch(gatewayReason){setGatewaySession("");setGatewayMediaToken("");setAuthenticated(false);setGatewayError((gatewayReason as Error).message||(reason as Error).message)}
      }
    }catch(reason){setConfigured(false);setAuthenticated(false);setGatewayError((reason as Error).message)}
  },[]);
  const runResource=useCallback(async<T,>(key:AppResource,request:()=>Promise<T>,apply:(value:T)=>void,quiet=false)=>{
    if(!quiet)setLoadStatus(current=>{const prior=current[key];return {...current,[key]:{phase:prior.phase==="ready"?"ready":"loading",refreshing:prior.phase==="ready",error:undefined}}});
    try{const value=await request();apply(value);setLoadStatus(current=>({...current,[key]:{phase:"ready",refreshing:false}}));return value}
    catch(reason){const message=(reason as Error).message;setLoadStatus(current=>{const prior=current[key];return {...current,[key]:prior.phase==="ready"?{phase:"ready",refreshing:false,error:message}:{phase:"error",refreshing:false,error:message}}});return undefined}
  },[]);
  const loadSources=useCallback((quiet=false)=>runResource("sources",()=>api<Source[]>("/sources"),setSources,quiet),[runResource]);
  const loadHome=useCallback((quiet=false)=>runResource("home",()=>api<HomeFeed>("/home?item_limit=10&tag_limit=3"),setHomeFeed,quiet),[runResource]);
  const loadVideos=useCallback((quiet=false)=>runResource("videos",()=>api<Video[]>("/media?limit=200"),setVideos,quiet),[runResource]);
  const [uploadFilters,setUploadFilters]=useState<UploadFilters>({status:"all",source_id:"",query:""});
  const uploadFiltersRef=useRef<UploadFilters>(uploadFilters);
  const loadUploads=useCallback((quiet=false,requestedPage?:number,nextFilters?:UploadFilters)=>{
    const target=requestedPage??uploadPageNumber.current;
    if(nextFilters){uploadFiltersRef.current=nextFilters;setUploadFilters(nextFilters)}const filters=uploadFiltersRef.current;
    const requestSequence=++uploadRequestSequence.current;
    if(requestedPage!==undefined)uploadPageNumber.current=target;
    const params=new URLSearchParams({page:String(target),page_size:"10",status:filters.status});if(filters.source_id)params.set("source_id",filters.source_id);if(filters.query)params.set("query",filters.query);
    return runResource("uploads",()=>api<UploadPage|UploadTask[]>(`/uploads?${params}`,{cache:"no-store"}),value=>{
      if(requestSequence!==uploadRequestSequence.current)return;
      const normalized=normalizeUploadPage(value,target);uploadPageNumber.current=normalized.page;setUploadPage(normalized);setUploads(normalized.status_items)
    },quiet);
  },[runResource]);
  const updateUploadTasks=(ids:string[],action:"cancel"|"retry"|"discard")=>{
    ++uploadRequestSequence.current;
    const update=(items:UploadTask[])=>items.flatMap(item=>!ids.includes(item.id)?[item]:action==="discard"?[]:[{...item,status:action==="cancel"?"cancelled":"queued",can_retry:false,can_cancel:action==="retry",can_discard:action==="cancel"}]);
    setUploadPage(current=>{
      const active=(item:UploadTask)=>["receiving","queued","transferring","indexing"].includes(item.status);
      const status=uploadFiltersRef.current.status;
      const items=update(current.items).filter(item=>status==="all"||(status==="active"?active(item):item.status===status));
      return {...current,items,status_items:update(current.status_items),total:Math.max(0,current.total-current.items.length+items.length),active_count:Math.max(0,current.active_count-current.items.filter(active).length+items.filter(active).length),failed_count:Math.max(0,current.failed_count-current.items.filter(item=>item.status==="failed").length+items.filter(item=>item.status==="failed").length)};
    });
    setUploads(update);
  };
  const loadDownloads=useCallback((quiet=false)=>runResource("downloads",()=>api<DownloadTask[]>("/downloads"),setDownloads,quiet),[runResource]);
  const loadGroups=useCallback((quiet=false)=>runResource("groups",()=>api<TagGroup[]>("/tag-groups"),setGroups,quiet),[runResource]);
  const loadPreferences=useCallback((quiet=false)=>runResource("preferences",()=>api<Preferences>("/preferences"),value=>{setPreferences(value);setMasked(value.mask_covers)},quiet),[runResource]);
  const loadActivity=useCallback((quiet=false)=>runResource("activity",()=>api<{items:ActivityItem[];unread:number}>("/activity?limit=40"),events=>{setActivity(events.items);setUnread(events.unread)},quiet),[runResource]);
  const loadProfile=useCallback((quiet=false)=>runResource("profile",()=>api<Profile>("/profile"),setProfile,quiet),[runResource]);
  const loadCollections=useCallback((quiet=false)=>runResource("collections",()=>api<CollectionItem[]>("/collections"),setCollections,quiet),[runResource]);
  const loadSecondary=useCallback(()=>Promise.all([loadGroups(),loadPreferences(),loadActivity(),loadProfile(),loadCollections()]),[loadActivity,loadCollections,loadGroups,loadPreferences,loadProfile]);
  useEffect(()=>{const changed=()=>{void loadGroups(true);void loadVideos(true);void loadHome(true);void loadProfile(true)};window.addEventListener('imagefind-tags-changed',changed);return()=>window.removeEventListener('imagefind-tags-changed',changed)},[loadGroups,loadVideos,loadHome,loadProfile]);
  const reloadAll=useCallback(()=>Promise.all([loadHome(),loadSources(),loadVideos(),loadUploads(),loadDownloads(),loadSecondary()]),[loadHome,loadSources,loadVideos,loadUploads,loadDownloads,loadSecondary]);
  useEffect(()=>{const changed=()=>{void Promise.all([loadHome(true),loadVideos(true),loadCollections(true),loadGroups(true)])};window.addEventListener('imagefind-video-organized',changed);return()=>window.removeEventListener('imagefind-video-organized',changed)},[loadHome,loadVideos,loadCollections,loadGroups]);
  useEffect(()=>{check()},[check]); useEffect(()=>{if(authenticated)reloadAll()},[authenticated,reloadAll]);
  // 应用级上传队列：启动一次领导权选举，订阅队列状态；切换账号时按「服务地址 + 用户」
  // 载入各自的队列，退出登录立即停止当前浏览器上传。
  useEffect(()=>startUploadQueue(),[]);
  useEffect(()=>uploadQueue.subscribe(setQueueEntries),[]);
  useEffect(()=>{
    if(!authenticated){uploadQueue.stop();return}
    void uploadQueue.setAccount(`${appBase}|${profile?.nickname||"default"}`);
  },[authenticated,profile?.nickname]);
  useEffect(()=>{
    if(!authenticated){setLiveEvents(false);return}
    let refreshTimer:number|undefined;const source=new EventSource(appUrl("/api/v1/events"),{withCredentials:true});
    source.onopen=()=>setLiveEvents(true);
    source.onmessage=event=>{setLiveEvents(true);try{const value=JSON.parse(event.data) as {topic?:string};if(value.topic==="jobs"){window.clearTimeout(refreshTimer);refreshTimer=window.setTimeout(()=>void Promise.all([loadUploads(true),loadDownloads(true),loadActivity(true),refreshRecentSearches()]),350)}}catch{/* malformed events are ignored */}};
    source.onerror=()=>setLiveEvents(false);
    return()=>{window.clearTimeout(refreshTimer);source.close();setLiveEvents(false)};
  },[authenticated,loadActivity,loadDownloads,loadUploads,refreshRecentSearches]);
  useEffect(()=>{
    const media=window.matchMedia("(prefers-color-scheme: dark)");const sync=()=>{applyTheme(preferences.theme);setResolvedDark(document.documentElement.dataset.theme==="dark")};sync();
    if(preferences.theme!=="system")return;
    media.addEventListener?.("change",sync);return()=>media.removeEventListener?.("change",sync);
  },[preferences.theme]);
  useEffect(()=>{
    if(!appearanceOpen)return;
    const closeOnPointer=(event:PointerEvent)=>{if(!appearancePanel.current?.contains(event.target as Node))setAppearanceOpen(false)};
    const closeOnKey=(event:KeyboardEvent)=>{if(event.key==="Escape"&&!document.querySelector("dialog[open]"))setAppearanceOpen(false)};
    document.addEventListener("pointerdown",closeOnPointer);window.addEventListener("keydown",closeOnKey);
    return()=>{document.removeEventListener("pointerdown",closeOnPointer);window.removeEventListener("keydown",closeOnKey)};
  },[appearanceOpen]);
  useEffect(()=>{
    document.documentElement.dataset.imagefindAccess=accessMode;
    document.body.classList.toggle("access-gateway-body",accessMode==="gateway");
    return()=>document.body.classList.remove("access-gateway-body");
  },[accessMode]);
  const hasActiveTransfers=uploads.some(item=>["receiving","queued","transferring","indexing"].includes(item.status))||downloads.some(item=>["queued","downloading","transferring"].includes(item.status));
  useEffect(()=>{if(!authenticated)return;const refresh=()=>{if(!document.hidden)void Promise.all([loadUploads(true),loadDownloads(true)])};const timer=window.setInterval(refresh,hasActiveTransfers?1000:liveEvents?30000:7000);document.addEventListener("visibilitychange",refresh);window.addEventListener("focus",refresh);return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",refresh);window.removeEventListener("focus",refresh)}},[authenticated,hasActiveTransfers,liveEvents,loadUploads,loadDownloads]);
  useEffect(()=>{if(!authenticated)return;const refresh=()=>{if(!document.hidden)void loadActivity(true)};const timer=window.setInterval(refresh,liveEvents?60000:15000);document.addEventListener("visibilitychange",refresh);return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",refresh)}},[authenticated,liveEvents,loadActivity]);
  useEffect(()=>{if(!authenticated||document.hidden)return;if(page==="tags")void loadGroups();else if(page==="series")void loadCollections();else if(page==="profile")void Promise.all([loadProfile(),loadPreferences()]);},[authenticated,page,loadCollections,loadGroups,loadPreferences,loadProfile]);
  // 手机顶部频道由标签构成：只要在手机断点下就需要标签数据，不能等到进入分类标签页才加载。
  useEffect(()=>{if(!authenticated||document.hidden||!isMobile)return;void loadGroups(true)},[authenticated,isMobile,loadGroups]);
  useEffect(()=>{pageRef.current=page},[page]);useEffect(()=>{videosRef.current=videos},[videos]);
  useEffect(()=>{
    const previousRestoration=window.history.scrollRestoration;window.history.scrollRestoration="manual";
    const initial=window.history.state?.imagefindNavigation as AppHistoryState|undefined;
    if(initial){const clean={...window.history.state};delete clean.imagefindUploadDialog;delete clean.imagefindMobileSheet;window.history.replaceState(clean,"")}
    if(!initial)window.history.replaceState({...window.history.state,imagefindNavigation:{kind:"page",page:"home",scrollY:scrollPosition()}} as {imagefindNavigation:AppHistoryState},"");
    const restore=(event:PopStateEvent)=>{
      const state=event.state?.imagefindNavigation as AppHistoryState|undefined;
      if(!state){setHomeBrowseKey(null);setCollectionRoute({mode:"index"});setPage("home");scrollInstant();return}
      setPage(state.page);setPreviousPage(state.page==="player"?"home":pageRef.current);
      setHomeBrowseKey(state.page==="home"?state.homeSection||null:null);
      setCollectionRoute(state.page==="series"?{mode:state.collectionMode||(state.collectionId?"detail":"index"),id:state.collectionId}:{mode:"index"});
      if(state.page==="player"&&state.videoId)setActiveVideo(null);
      if(state.page===pageRef.current){pendingScroll.current=null;scrollInstant(state.scrollY||0)}else pendingScroll.current=state.scrollY||0;
    };
    window.addEventListener("popstate",restore);return()=>{window.removeEventListener("popstate",restore);window.history.scrollRestoration=previousRestoration};
  },[]);
  useLayoutEffect(()=>{
    if(pendingScroll.current===null)return;
    const top=pendingScroll.current;pendingScroll.current=null;
    // Restore before paint.  Deferring by two animation frames let a freshly
    // returned page become interactive first, then unexpectedly snapped its
    // scroll position back to zero after the user had already started moving.
    scrollInstant(top);
    let stopped=false;
    const stop=()=>{stopped=true;observer.disconnect()};
    const restore=()=>{if(stopped)return;scrollInstant(top);if(Math.abs(scrollPosition()-top)<2)stop()};
    const observer=new ResizeObserver(restore);
    const content=document.querySelector<HTMLElement>('.content');
    if(content) { observer.observe(content); for(const child of content.children)observer.observe(child); }
    const timer=window.setTimeout(stop,5000);
    window.addEventListener('touchstart',stop,{once:true});window.addEventListener('wheel',stop,{once:true});
    return()=>{stop();window.clearTimeout(timer);window.removeEventListener('touchstart',stop);window.removeEventListener('wheel',stop)};
  },[page]);
  useEffect(()=>{
    if(page!=="player"||activeVideo)return;
    const state=window.history.state?.imagefindNavigation as AppHistoryState|undefined;
    if(state?.kind!=="page"||!state.videoId)return;
    if(!authenticated)return;
    let cancelled=false;
    const existing=videosRef.current.find(item=>item.id===state.videoId);
    const initial=existing?Promise.resolve(existing):api<Video>(`/media/${encodeURIComponent(state.videoId)}`);
    void initial.then(video=>playbackState(video.id,video)).then(video=>{
      if(cancelled)return;
      setActiveVideo(video);
      const candidate=state.position??(video.completed?0:video.progress_ms??0);
      setStartMs(candidate>=0&&(!video.duration_ms||candidate<video.duration_ms)?candidate:0);
    }).catch(reason=>{if(!cancelled)setError((reason as Error).message)});
    return()=>{cancelled=true};
  },[activeVideo,page,authenticated]);

  const commitPage=useCallback((target:Page,options:{replace?:boolean;video?:Video;position?:number;collection?:CollectionRoute;playbackCollectionId?:string}={})=>{
    const current=window.history.state?.imagefindNavigation as AppHistoryState|undefined;
    if(current)window.history.replaceState({...window.history.state,imagefindNavigation:{...current,scrollY:scrollPosition()}},"");
    if(target===pageRef.current&&!options.video&&!options.replace&&!options.collection){if(target==="home"&&homeBrowseKey){setHomeBrowseKey(null);setHomeBrowseItems([]);window.history.pushState({...window.history.state,imagefindNavigation:{kind:"page",page:"home",scrollY:0} as AppHistoryState},"")}scrollToPosition(0,"smooth");return}
    const nextCollection=target==="series"?(options.collection||(pendingCollection.current?{mode:"detail",id:pendingCollection.current}:{mode:"index"})):undefined;
    pendingCollection.current=undefined;
    const state:AppHistoryState={kind:"page",page:target,scrollY:0,...(target==='player'?{playbackCollectionId:options.playbackCollectionId}:{}),...(options.video?{videoId:options.video.id,position:options.position}:{}),...(nextCollection?{collectionMode:nextCollection.mode,collectionId:nextCollection.id}:{})};
    window.history[options.replace?"replaceState":"pushState"]({...window.history.state,imagefindPersonDetail:undefined,imagefindNavigation:state},"");
    if(target!=="home"&&target!=="player"){setHomeBrowseKey(null);setHomeBrowseItems([])}
    if(target!=="player")setCollectionRoute(nextCollection||{mode:"index"});
    if(pageRef.current!=="player")setPreviousPage(pageRef.current);setNotificationsOpen(false);setAccountOpen(false);setPage(target);scrollInstant();
  },[homeBrowseKey]);
  const navigate=useCallback((target:Page)=>commitPage(target),[commitPage]);
  const openCollectionRoute=useCallback((next:CollectionRoute,replace=false)=>commitPage("series",{collection:next,replace}),[commitPage]);
  const setCollectionTarget=(id:string|undefined)=>{pendingCollection.current=id};
  const logout=async()=>{uploadQueue.stop();await api("/auth/logout",{method:"POST",body:"{}"});setCsrf("");setGatewaySession("");setGatewayMediaToken("");for(const key of ["imagefind:query","imagefind:search-filters","imagefind:profile-tab","imagefind:library-sort","imagefind:library-source"])sessionStorage.removeItem(key);setAuthenticated(false)};
  const playGeneration=useRef(0);
  const play=async(video:Video,position?:number,inCollection=false,queue?:Video[])=>{
    const generation=++playGeneration.current;
    const entryPage=pageRef.current;
    if(!isImageMedia(video))video=await playbackState(video.id,video);
    if(generation!==playGeneration.current||pageRef.current!==entryPage)return;
    if(pageRef.current!=="player"||queue)setPlaybackQueue(queue||[video]);const candidate=position??(video.completed?0:video.progress_ms??0);const start=candidate>=0&&(!video.duration_ms||candidate<video.duration_ms)?candidate:0;setPreviousPage(pageRef.current==="player"?previousPage:pageRef.current);setActiveVideo(video);setStartMs(start);commitPage("player",{video,position,replace:pageRef.current==="player",playbackCollectionId:pageRef.current==="series"?collectionRoute.id:inCollection?(window.history.state?.imagefindNavigation as AppHistoryState|undefined)?.playbackCollectionId:undefined})};
  const playFromList:ListPlay=(video,position,queue)=>play(video,position,false,queue);
  const playResult=async(result:Result)=>{const known=videosRef.current.find(v=>v.id===result.video_id);if(known){play(known,result.segment_start_ms,false,videosRef.current);return}try{const value=await api<Video>(`/media/${encodeURIComponent(result.video_id)}`);play(value,result.segment_start_ms,false,[value,...videosRef.current.filter(item=>item.id!==value.id)])}catch(reason){toast((reason as Error).message,"error")}};
  const searchAttempt=useRef<{text:string;image?:File;filters:typeof searchFilters;imageId?:string|null}|null>(null);
  const [searchFailedAppend,setSearchFailedAppend]=useState(false);
  const [resultLabel,setResultLabel]=useState("");
  const searchGeneration=useRef(0),searchAppend=useRef(false),searchAbort=useRef<AbortController|null>(null);
  const lastRecentStatus=useRef(new Map<string,string>());
  const activeRecentSearch=recentSearches.some(searchTaskActive)||Boolean(currentSearchTask);
  useEffect(()=>{
    if(!authenticated)return;
    const refresh=()=>{if(!document.hidden)void refreshRecentSearches()};
    refresh();
    document.addEventListener("visibilitychange",refresh);
    const timer=activeRecentSearch?window.setInterval(refresh,3000):undefined;
    return()=>{window.clearInterval(timer);document.removeEventListener("visibilitychange",refresh)};
  },[authenticated,activeRecentSearch,refreshRecentSearches]);
  useEffect(()=>{
    if(!authenticated){lastRecentStatus.current.clear();return}
    for(const task of recentSearches){
      const previous=lastRecentStatus.current.get(task.id);
      if((previous==="queued"||previous==="running")&&task.status==="completed"&&page!=="search")
        toast("搜索完成，可在近期搜索查看结果");
    }
    lastRecentStatus.current=new Map(recentSearches.map(task=>[task.id,task.status]));
  },[authenticated,page,recentSearches]);
  useEffect(()=>()=>searchAbort.current?.abort(),[]);

  const openSearchResult=useCallback(async(task:RecentSearch,showPage:boolean)=>{
    searchAbort.current?.abort();
    const controller=new AbortController();
    searchAbort.current=controller;
    const generation=++searchGeneration.current;
    searchAppend.current=false;setSearchMoreBusy(false);setSearchFailedAppend(false);
    setSearchBusy(true);setError("");
    if(showPage){
      searchAttempt.current=null;
      navigate("search");setRecentSearchOpen(false);setCurrentSearchTask(null);setQuery(task.is_image?"":task.label);
    }
    displayedSearchTask.current=task.id;
    setSearchCursor(null);
    try{
      const value=await api<SearchTaskPage>(`/search-tasks/${task.id}/results`,{signal:controller.signal});
      if(generation!==searchGeneration.current)return;
      setResultLabel(task.label);setResults(value.items);setSearchCursor(value.next_cursor);setSearchTotal(value.total_candidates);setSearchNotice(value.query_notice||"");
    }catch(reason){
      if(generation===searchGeneration.current&&(reason as Error).name!=="AbortError")setError((reason as Error).message);
    }finally{if(generation===searchGeneration.current)setSearchBusy(false)}
  },[navigate]);

  useEffect(()=>{
    if(!currentSearchTask)return;
    const task=recentSearches.find(row=>row.id===currentSearchTask);
    if(!task||searchTaskActive(task))return;
    setCurrentSearchTask(null);
    if(task.status==="completed"&&page==="search")void openSearchResult(task,false);
    else {
      setSearchBusy(false);
      if(task.status==="failed"&&page==="search")setError("搜索失败，请重试");
    }
  },[currentSearchTask,recentSearches,page,openSearchResult]);

  const search=useCallback(async(text:string,image?:File,overrides?:Partial<typeof searchFilters>,retry=false)=>{
    if(!text&&!image)return;
    searchAbort.current?.abort();
    const generation=++searchGeneration.current;
    displayedSearchTask.current=null;
    searchAppend.current=false;setSearchMoreBusy(false);setCurrentSearchTask(null);
    setQuery(text);const filters={...searchFilters,...overrides};if(image){filters.recognition_types=["visual"];setSearchFilters(filters)}
    const attempt=retry&&searchAttempt.current?searchAttempt.current:{text,image,filters};searchAttempt.current=attempt;setSearchFailedAppend(false);
    setSearchUploading(Boolean(image&&!attempt.imageId));
    setSearchBusy(true);setError("");setSearchNotice("");setSearchCursor(null);navigate("search");
    try{
      const imageId=attempt.imageId??(image?(await uploadImage(image)).id:null);
      attempt.imageId=imageId;
      if(generation!==searchGeneration.current)return;
      setSearchUploading(false);
      const task=await api<{id:string}>("/search-tasks",{method:"POST",body:JSON.stringify({text:text||null,image_id:imageId,...filters,media_type:filters.media_type||"all"})});
      if(generation===searchGeneration.current)setCurrentSearchTask(task.id);
      await refreshRecentSearches();
    }catch(reason){
      if(generation===searchGeneration.current){setSearchUploading(false);setError((reason as Error).message);setSearchBusy(false)}
    }
  },[navigate,searchFilters,refreshRecentSearches]);

  const loadMoreSearch=useCallback(async()=>{
    const taskId=displayedSearchTask.current;
    if(searchCursor===null||!taskId||searchAppend.current)return;
    searchAbort.current?.abort();const controller=new AbortController();searchAbort.current=controller;
    setSearchFailedAppend(true);searchAppend.current=true;const generation=searchGeneration.current;
    setSearchMoreBusy(true);setError("");
    try{
      const value=await api<SearchTaskPage>(`/search-tasks/${taskId}/results?cursor=${searchCursor}`,{signal:controller.signal});
      if(generation!==searchGeneration.current)return;
      setResults(current=>[...current,...value.items]);
      setSearchCursor(value.next_cursor);setSearchTotal(value.total_candidates);
    }catch(reason){if(generation===searchGeneration.current)setError((reason as Error).message)}finally{if(generation===searchGeneration.current){searchAppend.current=false;setSearchMoreBusy(false)}}
  },[searchCursor]);
  useEffect(()=>{const handler=(event:Event)=>{const text=(event as CustomEvent<string>).detail;setQuery(text);search(text)};window.addEventListener("imagefind-search",handler);return()=>window.removeEventListener("imagefind-search",handler)},[search]);
  const videoById=useMemo(()=>new Map(videos.map(video=>[video.id,video])),[videos]);
  const updateVideoState=useCallback((video:Video,state:Partial<Video>)=>{setVideos(current=>current.map(item=>item.id===video.id?{...item,...state}:item));setActiveVideo(current=>current?.id===video.id?{...current,...state}:current)},[]);
  async function saveSearchResult(result:Result){try{const video=videoById.get(result.video_id)||await api<Video>(`/media/${encodeURIComponent(result.video_id)}`);const favorited=!video.favorited;await api(`/videos/${encodeURIComponent(video.id)}/state`,{method:"PATCH",body:JSON.stringify({favorited})});updateVideoState(video,{favorited});if(!videoById.has(video.id))setVideos(current=>[...current,{...video,favorited}])}catch(reason){toast((reason as Error).message,"error")}}
  const updatePreferences=useCallback(async(value:Partial<Preferences>)=>{const next=await api<Preferences>("/preferences",{method:"PATCH",body:JSON.stringify(value)});setPreferences(next);if(value.mask_covers!==undefined)setMasked(value.mask_covers)},[]);
  const applySearchFilter=(value:Partial<typeof searchFilters>)=>{const next={...searchFilters,...value};setSearchFilters(next);if(searchAttempt.current?.image)search(searchAttempt.current.text,searchAttempt.current.image,next);else if(query)search(query,undefined,next)};
  const toggleRecognition=(value:RecognitionType)=>{const current=searchFilters.recognition_types;applySearchFilter({recognition_types:current.includes(value)?current.filter(item=>item!==value):[...current,value]})};

  const homeVideoSections=useMemo(()=>homeFeed?[homeFeed.recent,...homeFeed.categories,...(homeFeed.unorganized?[homeFeed.unorganized]:[])]:[],[homeFeed]);
  const homeBrowseSection=useMemo(()=>homeVideoSections.find(section=>section.id===homeBrowseKey),[homeBrowseKey,homeVideoSections]);
  useEffect(()=>{if(!homeBrowseKey){setHomeBrowseItems([]);setHomeBrowseDone(false);return}if(!homeBrowseSection)return;setHomeBrowseItems(homeBrowseSection.items);setHomeBrowseDone(homeBrowseSection.items.length>=homeBrowseSection.total)},[homeBrowseKey,homeBrowseSection]);
  function openHomeSection(section:HomeVideoSection){
    const current=window.history.state?.imagefindNavigation as AppHistoryState|undefined;
    if(current)window.history.replaceState({...window.history.state,imagefindNavigation:{...current,scrollY:scrollPosition()}},"");
    window.history.pushState({...window.history.state,imagefindNavigation:{kind:"page",page:"home",scrollY:0,homeSection:section.id} as AppHistoryState},"");
    setHomeBrowseKey(section.id);setHomeBrowseItems(section.items);setHomeBrowseDone(section.items.length>=section.total);scrollInstant();
  }
  const [homeBrowseError,setHomeBrowseError]=useState('');
  const homeBrowseFlight=useRef(false),homeBrowseLatest=useRef(homeBrowseKey);
  useLayoutEffect(()=>{homeBrowseLatest.current=homeBrowseKey},[homeBrowseKey]);
  useEffect(()=>setHomeBrowseError(''),[homeBrowseKey]);
  async function loadMoreHomeSection(){
    if(!homeBrowseSection||homeBrowseFlight.current||homeBrowseDone)return;
    const key=homeBrowseKey;homeBrowseFlight.current=true;setHomeBrowseBusy(true);setHomeBrowseError('');
    try{
      const params=new URLSearchParams({limit:'24',offset:String(homeBrowseItems.length)});
      if(homeBrowseSection.id==='recent')params.set('sort','added');
      else if(homeBrowseSection.id==='unorganized'){params.set('organized','false');params.set('sort','added')}
      else if(homeBrowseSection.tag_id)params.set('tag_ids',homeBrowseSection.tag_id);
      const next=await api<Video[]>(`/media?${params}`);
      if(homeBrowseLatest.current!==key)return;
      setHomeBrowseItems(current=>{const known=new Set(current.map(item=>item.id));return [...current,...next.filter(item=>!known.has(item.id))]});
      setHomeBrowseDone(next.length<24||homeBrowseItems.length+next.length>=homeBrowseSection.total);
    }catch(reason){if(homeBrowseLatest.current===key)setHomeBrowseError((reason as Error).message)}
    finally{homeBrowseFlight.current=false;setHomeBrowseBusy(false)}
  }
  function settlePull(){window.clearTimeout(pullSettleTimer.current);pullDistanceRef.current=0;setPullDistance(0);setPullPhase("settling");pullSettleTimer.current=window.setTimeout(()=>setPullPhase("idle"),220)}
  function beginPull(event:ReactTouchEvent<HTMLElement>){if(page!=="home"||pullPhase!=="idle"||!isMobile||event.currentTarget.scrollTop>1)return;const touch=event.touches[0];window.clearTimeout(pullSettleTimer.current);pullGesture.current={active:true,x:touch.clientX,y:touch.clientY}}
  function movePull(event:ReactTouchEvent<HTMLElement>){if(!pullGesture.current.active)return;const touch=event.touches[0];const dx=touch.clientX-pullGesture.current.x;const dy=touch.clientY-pullGesture.current.y;if(dy<=0||Math.abs(dx)>Math.abs(dy)){pullGesture.current.active=false;settlePull();return}event.preventDefault();const distance=Math.min(112,dy*.48);pullDistanceRef.current=distance;setPullDistance(distance);setPullPhase(distance>=72?"ready":"pulling")}
  async function endPull(){if(!pullGesture.current.active)return;pullGesture.current.active=false;if(pullDistanceRef.current<72){settlePull();return}pullDistanceRef.current=54;setPullDistance(54);setPullPhase("refreshing");try{await Promise.all([loadHome(true),loadVideos(true),loadCollections(true),loadProfile(true),loadUploads(true)]);toast("首页已刷新")}catch(reason){toast((reason as Error).message,"error")}finally{settlePull()}}

  if(configured===null)return <div className="splash"><span className="brand-symbol"/><Sparkles className="pulse"/></div>;
  if(accessMode==="gateway"&&(!configured||gatewayError))return <GatewayAccessScreen message={gatewayError||"请使用飞牛管理员账号重新打开 ImageFind。"}/>;
  if(!configured||!authenticated)return <AuthScreen configured={Boolean(configured)} onReady={()=>{setConfigured(true);setAuthenticated(true)}}/>;

  // 侧栏分组 = 页眉 eyebrow 的唯一来源：有分组的页面渲染组名，没有分组的（设置/播放器/个人中心）不渲染 eyebrow。
  // 侧栏分组按原型（app.js L89）：前 4 项不挂标签，然后「我的内容」「管理」。
  const navGroups:Array<{label:string;pages:Page[]}>=([
    ["",["home","search","library","series"]],
    [NAV_GROUPS.mine.label,["tags","actors"]],
    [NAV_GROUPS.manage.label,["uploads","tasks","settings"]],
  ] as Array<[string,Page[]]>).map(([label,pages])=>({label,pages}));
  // 导航项文案逐字取自原型（app.js L76）：分类标签、人物。
  const nav: Array<[Page,string,ReactNode]>=[["home","首页",<House/>],["search","搜索",<Search/>],["library","资料库",<Library/>],["series","合集",<GalleryVerticalEnd/>],["uploads","上传中心",<Upload/>],["tasks","任务中心",<ListChecks/>],["tags","分类标签",<Tags/>],["actors","人物",<Users/>],["settings","设置",<Settings/>]];
  const mobileMorePages:Page[]=["library","series","uploads","tasks","tags","actors","settings"];
  const mobileSecondaryPages:Page[]=[...mobileMorePages,"player"];
  const mobileHeaderlessPages:Page[]=[...mobileSecondaryPages,"profile","search"];
  const mobileActiveChannelKey=page==="home"?"home":page==="series"?"collections":page==="library"&&searchFilters.tag_ids.length===1?`tag:${searchFilters.tag_ids[0]}`:"";
  const mobileCanGoBack=Boolean(window.history.state?.imagefindNavigation)&&page!=="home";
  const transfersLoading=loadStatus.uploads.phase!=="ready"||loadStatus.downloads.phase!=="ready";
  const profileLoading=loadStatus.profile.phase!=="ready";
  // 分段文案按原型（app.js L106：全部／画面／字幕／人物）—— 只有这四项。
  // 线上多出的 `OCR 文字`、`影片资料` 是真实识别类型，但不属于原型的分段设计，
  // 因此移出分段、放进「筛选」面板（能力保留，位置服从原型）。
  const recognitionOptions:Array<[RecognitionType,string]>=[["visual",TOOLBAR.searchTypes[1]],["subtitle",TOOLBAR.searchTypes[2]],["person",TOOLBAR.searchTypes[3]]];
  const extraRecognitionOptions:Array<[RecognitionType,string]>=[["ocr","OCR 文字"],["metadata","影片资料"]];
  const searchControls=(<><Select aria-label="搜索媒体类型" value={searchFilters.media_type||"all"} onChange={event=>applySearchFilter({media_type:event.target.value as "all"|"image"|"video",min_duration_ms:undefined})}><option value="all">全部媒体</option><option value="image">图片</option><option value="video">视频</option></Select><div className="recognition-filter recognition-extra" role="group" aria-label="更多识别类型"><span className="filter-label">更多识别类型</span>{extraRecognitionOptions.map(([key,label])=><button key={key} aria-pressed={searchFilters.recognition_types.includes(key)} className={searchFilters.recognition_types.includes(key)?"active":""} onClick={()=>toggleRecognition(key)}>{label}</button>)}</div><div className="filter-row"><Select value={searchFilters.sort} onChange={event=>applySearchFilter({sort:event.target.value as typeof searchFilters.sort})}><option value="relevance">相关度最高</option><option value="newest">最近更新</option><option value="duration">时长最长</option></Select><Select value={searchFilters.source_ids[0]||""} onChange={event=>applySearchFilter({source_ids:event.target.value?[event.target.value]:[]})}><option value="">全部来源</option>{sources.map(source=><option key={source.id} value={source.id}>{source.name}</option>)}</Select><Select value={searchFilters.tag_ids[0]||""} onChange={event=>applySearchFilter({tag_ids:event.target.value?[event.target.value]:[]})}><option value="">全部标签</option>{groups.map(group=><optgroup key={group.id} label={group.name}>{group.tags.map(tag=><option key={tag.id} value={tag.id}>{tag.name}</option>)}</optgroup>)}</Select><button className={searchFilters.min_width?"active":""} onClick={()=>applySearchFilter({min_width:searchFilters.min_width?undefined:3800})}>4K</button><button className={searchFilters.has_people?"active":""} onClick={()=>applySearchFilter({has_people:searchFilters.has_people?undefined:true})}>有人物</button><button className={searchFilters.min_duration_ms?"active":""} onClick={()=>applySearchFilter({min_duration_ms:searchFilters.min_duration_ms?undefined:1800000})}>30 分钟以上</button></div></>);
  return <div className={`app-shell ${isMobile?"mobile-app":""} mobile-page-${page} ${accessMode==="gateway"?"access-gateway":"access-direct"} ${masked?"covers-masked":""} ${mobileHeaderlessPages.includes(page)?"mobile-headerless":""} ${mobileSecondaryPages.includes(page)?"mobile-secondary":"mobile-primary"}`}>
    {isMobile&&<MobileShell
      page={page}
      groups={groups}
      profile={profile}
      profileLoading={profileLoading}
      accessMode={accessMode}
      activeChannelKey={mobileActiveChannelKey}
      query={query}
      searchBusy={searchBusy}
      canGoBack={mobileCanGoBack}
      onBack={()=>window.history.length>1?window.history.back():navigate("home")}
      onNavigate={navigate}
      onChannel={(channel:MobileChannel)=>{if(channel.tagId){setSearchFilters(current=>({...current,tag_ids:[channel.tagId as string]}));navigate("library");return}navigate(channel.page)}}
      onSearch={text=>search(text)}
      onImageSearch={file=>void search("",file)}
      imageInputRef={imageInput}
      onOpenImageSearch={()=>setImageSearchOpen(true)}
      onOpenRecentSearch={()=>{setRecentSearchOpen(true);void refreshRecentSearches()}}
      onToggleTheme={()=>updatePreferences({theme:resolvedDark?"light":"dark"}).catch(reason=>toast((reason as Error).message,"error"))}
      resolvedDark={resolvedDark}
      onLogout={()=>void logout()}
      onUpload={()=>setUploadOpen(true)}
      uploadStatus={<UploadStatusButton className="mobile-upload-status" uploads={uploads} uploadCounts={uploadPage} downloads={downloads} queue={queueEntries} loading={transfersLoading} onUpload={()=>setUploadOpen(true)} onCenter={()=>navigate("uploads")} label="上传中心" onOpenUploadsPage={page==="uploads"}/>}
      onOpenPanel={page==="home"||page==="library"||page==="uploads"||page==="tasks"?()=>window.dispatchEvent(new CustomEvent(MOBILE_PANEL_EVENT)):undefined}
    />}
    {recentSearchOpen&&<Sheet title="近期搜索" className="form-sheet" onClose={()=>setRecentSearchOpen(false)}>
      {recentSearchError&&<div role="alert">{recentSearchError} <button className="secondary" onClick={()=>void refreshRecentSearches()}>重试</button></div>}
      {!recentSearchError&&!recentSearches.length&&<p>暂无近期搜索</p>}
      <div className="activity-list">{recentSearches.map(task=><article key={task.id}>
        <div><strong>{task.label}</strong><p>{searchTaskLabels[task.status]} · {new Date(task.created_at).toLocaleString()}</p></div>
        {task.status==="completed"&&<button className="secondary" onClick={()=>void openSearchResult(task,true)}>查看结果</button>}
        {searchTaskActive(task)&&<button className="secondary" onClick={()=>void api(`/search-tasks/${task.id}/cancel`,{method:"POST"}).then(refreshRecentSearches).catch(reason=>setRecentSearchError((reason as Error).message))}>取消</button>}
      </article>)}</div>
    </Sheet>}
    {imageSearchOpen&&<ImageSearchDialog onClose={()=>setImageSearchOpen(false)} onSearch={file=>search("",file)}/>}
    {!isMobile&&<header className="topbar">
      <form className="global-search" onSubmit={event=>{event.preventDefault();search(query)}} aria-label={TOPBAR.searchLabel}><Search/><input value={query} onChange={e=>setQuery(e.target.value)} placeholder={TOPBAR.searchPlaceholder} aria-label={TOPBAR.searchLabel}/><kbd>{TOPBAR.searchShortcut}</kbd><button aria-label="提交搜索"><Search/></button><button type="button" className="image-search" title={TOOLBAR.imageSearchLabel} aria-label={TOOLBAR.imageSearchLabel} onClick={()=>setImageSearchOpen(true)}><ImageIcon/></button><input ref={imageInput} hidden type="file" accept="image/*" onChange={e=>{const file=e.target.files?.[0];if(file)search("",file);e.currentTarget.value=""}}/></form>
      <div className="top-actions">
        <button className="icon-button" title="近期搜索" aria-label="近期搜索" onClick={()=>{setRecentSearchOpen(true);void refreshRecentSearches()}}><Search/></button>

        <span className="top-menu-wrap appearance-toolbar" ref={appearancePanel}>
          <button className={`icon-button appearance-trigger ${masked?"masked":""}`} aria-haspopup="dialog" aria-expanded={appearanceOpen} title="外观与隐私" aria-label={`外观与隐私：当前${resolvedDark?"深色":"浅色"}，封面${masked?"已遮罩":"未遮罩"}`} onClick={()=>{const open=!appearanceOpen;setAppearanceOpen(open);if(open){setNotificationsOpen(false);setAccountOpen(false)}}}>
            {resolvedDark?<Moon/>:<Sun/>}<i aria-hidden="true">{masked?<EyeOff/>:<Eye/>}</i>
          </button>
          {appearanceOpen&&<span className="appearance-popover" role="dialog" aria-label="外观与隐私快捷设置">
            <header><span><strong>外观与隐私</strong><small>立即应用到所有页面</small></span><button className="icon-button" aria-label="关闭外观设置" onClick={()=>setAppearanceOpen(false)}><X/></button></header>
            <PreferenceSwitch title="遮罩媒体封面" description="隐藏首页、合集和影片列表中的代表画面" checked={masked} onChange={value=>updatePreferences({mask_covers:value}).catch(reason=>toast((reason as Error).message,"error"))}/>
            <ThemeSelector value={preferences.theme} onChange={value=>updatePreferences({theme:value}).catch(reason=>toast((reason as Error).message,"error"))}/>
            <footer><span className={`appearance-resolved ${resolvedDark?"dark":"light"}`}>{resolvedDark?<Moon/>:<Sun/>}当前显示为{resolvedDark?"深色":"浅色"}</span></footer>
          </span>}
        </span>
        <span className="top-menu-wrap"><button className="icon-button notification-button" aria-label="通知与活动" onClick={async()=>{const open=!notificationsOpen;setNotificationsOpen(open);setAccountOpen(false);setAppearanceOpen(false);if(open){await api("/activity/read",{method:"POST",body:"{}"});setUnread(0)}}}><Bell/>{unread>0&&<b>{Math.min(99,unread)}</b>}</button>{notificationsOpen&&<Sheet title="消息与动态" className="form-sheet activity-sheet" onClose={()=>setNotificationsOpen(false)}><div className="activity-list">{loadStatus.activity.phase==="idle"||loadStatus.activity.phase==="loading"?<AsyncNotice compact label="正在加载活动…"/>:loadStatus.activity.phase==="error"?<div className="popover-load-error"><AlertCircle/><span>{loadStatus.activity.error}</span><button onClick={()=>void loadActivity()}>重试</button></div>:activity.length?activity.slice(0,15).map(item=><article key={`${item.type}-${item.id}`}><span className={item.status}/><div><strong>{item.type==="upload"?"上传任务":item.type==="download"?"后台下载":item.type==="tag_suggestion"?"AI 标签建议":jobLabel(item.kind)}</strong><p>{item.error||item.message||item.status}</p><small>{new Date(item.timestamp).toLocaleString()}</small></div></article>):<p className="muted">暂无活动</p>}<button className="wide secondary" onClick={()=>{setNotificationsOpen(false);navigate("tasks")}}>查看后台任务</button></div></Sheet>}</span>
        {page!=="uploads"&&<span className="top-upload"><UploadStatusButton uploads={uploads} uploadCounts={uploadPage} downloads={downloads} queue={queueEntries} loading={transfersLoading} onUpload={()=>setUploadOpen(true)} onCenter={()=>navigate("uploads")} label="上传"/></span>}
        <span className="top-menu-wrap"><button className="avatar" aria-label="账户菜单" onClick={()=>{setAccountOpen(!accountOpen);setNotificationsOpen(false);setAppearanceOpen(false)}}><AvatarMark profile={profile} loading={profileLoading}/></button>{accountOpen&&<span className="account-popover"><button onClick={()=>{navigate("profile");setAccountOpen(false)}}><UserCircle2/>个人中心</button><button onClick={()=>{navigate("settings");setAccountOpen(false)}}><Settings/>设置</button>{accessMode==="direct"&&<button onClick={logout}><LogOut/>退出登录</button>}</span>}</span>
      </div>
    </header>}
    {!isMobile&&<aside className="sidebar" aria-label="主导航"><button className="brand" aria-label="返回首页" onClick={()=>navigate("home")}><BrandMark/><strong>ImageFind</strong></button><p className="brand-sub">私人媒体空间</p><nav className="primary-nav">{navGroups.map(group=><Fragment key={group.label||"primary"}>{group.label&&<p className="nav-section-label">{group.label}</p>}{group.pages.map(key=>{const entry=nav.find(([pageKey])=>pageKey===key);if(!entry)return null;const [,label,icon]=entry;const order=nav.findIndex(([pageKey])=>pageKey===key)+1;
      if(key==="uploads")return <UploadStatusButton key={key} uploads={uploads} uploadCounts={uploadPage} downloads={downloads} queue={queueEntries} loading={transfersLoading} onUpload={()=>{if(isMobile||page==="uploads")setUploadOpen(true);else navigate("uploads")}} onCenter={()=>navigate("uploads")} label="上传中心" onOpenUploadsPage={!isMobile&&page==="uploads"}/>;
      if(key==="tasks")return <button key={key} aria-label={`${label}${jobCounts.owned?`，后台任务失败 ${jobCounts.owned} 条`:""}`} aria-current={page===key?"page":undefined} className={`${page===key?"active":""} nav-item-${order} has-nav-count`} onClick={()=>navigate(key)}>{icon}<span>{label}</span><NavCountBadge count={jobCounts.owned} subject="后台任务失败"/></button>;
      return <button key={key} aria-label={label} aria-current={page===key?"page":undefined} className={`${page===key?"active":""} nav-item-${order}`} onClick={()=>navigate(key)}>{icon}<span>{label}</span></button>;
    })}</Fragment>)}</nav>
      <div className="side-section"><p>媒体来源</p>{loadStatus.sources.phase==="ready"?sources.slice(0,4).map(source=><button key={source.id} onClick={()=>navigate("library")}>{source.config.mode==="encrypted"?<LockKeyhole/>:source.kind==="local"?<HardDrive/>:<Cloud/>}<span>{source.name}</span></button>):<AsyncNotice compact label="正在加载来源…"/>}</div>
      {/* 侧栏底部按原型（app.js L89）：存储条 + 账户卡 + 品牌页脚。
          存储条用真实磁盘用量，取不到就不渲染。 */}
      <div className="sidebar-bottom">
        {sidebarStorage&&<div className="storage">
          <div><ShieldCheck/>{SIDEBAR.storageNotice}</div>
          <div className="storage-track"><span style={{width:`${Math.min(100,sidebarStorage.disk.total_bytes?sidebarStorage.disk.used_bytes/sidebarStorage.disk.total_bytes*100:0)}%`}}/></div>
          <span>{SIDEBAR.storageLabel(formatSize(sidebarStorage.disk.used_bytes||0),formatSize(sidebarStorage.disk.total_bytes||0))}</span>
        </div>}
        <div className="side-footer">

          {accessMode==="direct"&&<button onClick={logout}><LogOut/><span>退出</span></button>}
        </div>
      </div>
    </aside>}
    <main className={`content pull-${pullPhase}`} style={{"--pull-distance":`${pullDistance}px`,"--pull-rotation":`${pullDistance*2.2}deg`} as CSSProperties} onTouchStart={beginPull} onTouchMove={movePull} onTouchEnd={()=>void endPull()} onTouchCancel={()=>{pullGesture.current.active=false;settlePull()}}>
      {/* 这里原先有一条全局「上传失败 N 条 · 去上传中心处理」红横幅。
          设计原型没有这个元素（app.js 里 grep 上传失败/去上传中心 均为 0），
          失败可见性由侧栏「上传中心」项的角标承担 —— 那才是原型的位置。
          因此整块移除，不再在每页顶部插一条自造横幅。 */}
      {page==="home"&&pullPhase!=="idle"&&<div className={`pull-refresh ${pullPhase}`} role="status"><RefreshCw className={pullPhase==="refreshing"?"spin":""}/><span>{pullPhase==="refreshing"?"正在刷新":pullPhase==="ready"?"松开刷新":pullPhase==="settling"?"刷新完成":"下拉刷新"}</span></div>}
      <RetainedPage active={page==="home"}><AsyncBoundary status={loadStatus.home} label="首页内容" onRetry={()=>void loadHome()}><div className="page home-page">{<PageHead title={PAGE_HEAD.home.title} subtitle={PAGE_HEAD.home.subtitle} actions={!isMobile?<span className="date-chip"><CalendarDays/>{todayChip()}</span>:undefined}/>}{homeFeed?.video_count?isMobile?<MobileHomePage active={page==="home"} section={homeFeed.recent} hidden={masked} onPlay={playFromList}/>:homeBrowseKey&&homeBrowseSection?<section className="home-focused-browser"><header><button className="icon-button" aria-label="返回首页分区" onClick={()=>window.history.back()}><ArrowLeft/></button><div><h1>{homeBrowseSection.title}</h1><p>{homeBrowseSection.group_name?`${homeBrowseSection.group_name} · `:""}共 {homeBrowseSection.total} 部影片</p></div><div className="home-layout-toggle" role="group" aria-label="首页视频布局"><button aria-label="单列显示" aria-pressed={preferences.home_video_columns===1} className={preferences.home_video_columns===1?"active":""} onClick={()=>updatePreferences({home_video_columns:1}).catch(reason=>toast((reason as Error).message,"error"))}><List/></button><button aria-label="双列显示" aria-pressed={preferences.home_video_columns===2} className={preferences.home_video_columns===2?"active":""} onClick={()=>updatePreferences({home_video_columns:2}).catch(reason=>toast((reason as Error).message,"error"))}><Grid2X2/></button></div></header><div className={`video-grid home-video-grid columns-${preferences.home_video_columns}`}>{homeBrowseItems.map(video=><VideoCard showActions={false} key={video.id} video={video} onPlay={video=>playFromList(video,undefined,homeBrowseItems)} hidden={masked}/>)}</div><AutoLoadMore active={page==='home'} hasMore={!homeBrowseDone} busy={homeBrowseBusy} error={homeBrowseError} onLoad={loadMoreHomeSection}/></section>:<div className="home-feed"><DesktopContinue refreshKey={homeFeed.updated_at} hidden={masked} onPlay={playFromList} onHistory={()=>{sessionStorage.setItem("imagefind:profile-tab","history");window.history.replaceState({...window.history.state,profileTab:"history"},"");navigate("profile")}}/><HomeVideoRail section={homeFeed.recent} columns={preferences.home_video_columns} hidden={masked} onPlay={playFromList} onViewAll={()=>openHomeSection(homeFeed.recent)} showLayout onColumns={value=>updatePreferences({home_video_columns:value}).catch(reason=>toast((reason as Error).message,"error"))}/>{!!homeFeed.collections.items.length&&<HomeCollectionRail collections={homeFeed.collections.items} total={homeFeed.collections.total} onOpen={id=>{setCollectionTarget(id);navigate("series")}} onViewAll={()=>{setCollectionTarget(undefined);navigate("series")}}/>}{homeFeed.categories.map(section=><HomeVideoRail key={section.id} section={section} columns={preferences.home_video_columns} hidden={masked} onPlay={playFromList} onViewAll={()=>openHomeSection(section)}/>) }{!!homeFeed.people.length&&<section className="home-content-rail home-people-rail" aria-labelledby="home-section-people"><header><div><h2 id="home-section-people">演员与人物</h2></div><button className="text-button" onClick={()=>navigate("actors")}>查看全部 <ChevronRight/></button></header><div className="people-row">{homeFeed.people.map(actor=><button className="home-person-card" aria-label={`查看 ${actor.name} 的影片`} key={actor.id} onClick={()=>{setQuery(actor.name);search(actor.name)}}><span>{actor.thumbnail_url?<img src={appUrl(actor.thumbnail_url)} alt=""/>:<UserCircle2/>}</span><strong>{actor.name}</strong><small>{actor.video_count} 部影片</small></button>)}</div></section>}{homeFeed.unorganized&&<HomeVideoRail section={homeFeed.unorganized} columns={preferences.home_video_columns} hidden={masked} onPlay={playFromList} onViewAll={()=>openHomeSection(homeFeed.unorganized!)}/>}</div>:<div className="empty home-empty"><Film/><h3>{EMPTY.libraryEmpty.title}</h3><p>{EMPTY.libraryEmpty.desc}</p><button className="primary" onClick={()=>navigate("library")}><Plus/>{EMPTY.libraryEmpty.action}</button></div>}</div></AsyncBoundary></RetainedPage>
      {page==="search"&&<AsyncBoundary status={mergeLoadStatus(loadStatus.sources,loadStatus.groups,loadStatus.videos)} label="搜索筛选项" onRetry={()=>void Promise.all([loadSources(),loadGroups(),loadVideos()])}><div className="page search-page"><form className="mobile-search-header" aria-label="移动端搜索" onSubmit={event=>{event.preventDefault();search(query)}}><Search/><input aria-label="搜索内容" value={query} onChange={event=>setQuery(event.target.value)} placeholder={TOOLBAR.searchPlaceholder}/><button type="button" aria-label="以图搜索" onClick={()=>setImageSearchOpen(true)}><ImageIcon/></button><button className="mobile-search-submit">搜索</button></form><header className="search-heading"><div><h1>{resultLabel?`${resultLabel}的搜索结果`:PAGE_HEAD.search.title}</h1><p>{PAGE_HEAD.search.subtitle}</p></div></header>
        {/* 桌面搜索框：原型（app.js L106）在页头下方有一个大搜索框
            （放大镜 + 输入 + 以图搜索图标按钮 + 蓝色「搜索」按钮）。
            此前只有手机用的 .mobile-search-header，桌面被 CSS 隐藏，导致桌面没有搜索框。 */}
        {!isMobile&&<form className="search-box" aria-label="站内搜索" onSubmit={event=>{event.preventDefault();search(query)}}><Search/><input aria-label={TOOLBAR.searchInputLabel} value={query} onChange={event=>setQuery(event.target.value)} placeholder={TOOLBAR.searchPlaceholder}/><button type="button" className="icon-btn" aria-label={TOOLBAR.imageSearchLabel} onClick={()=>setImageSearchOpen(true)}><ImageIcon/></button><button className="btn primary" type="submit" disabled={!query.trim()}>{TOOLBAR.searchSubmit}</button></form>}
        {searchNotice&&<div className="search-scope-note" role="status"><span>短关键词仅匹配标题、人物与标签</span><details><summary>了解搜索范围</summary><p>{searchNotice}</p></details></div>}
        {isMobile?<>
          {/* 原型 mobile.js 的搜索页顺序：顶栏搜索框 → 识别类型分段 →「试着搜」→ 结果。
              此前手机上把分段和「试着搜」都藏了，只剩一行「已显示 N 个片段 + 筛选」。 */}
          <div className="search-toolbar">
            <div className="recognition-filter" role="group" aria-label="识别类型">
              <button aria-pressed={!searchFilters.recognition_types.length} className={!searchFilters.recognition_types.length?"active":""} onClick={()=>applySearchFilter({recognition_types:[]})}>{TOOLBAR.searchTypes[0]}</button>
              {recognitionOptions.map(([key,label])=><button key={key} aria-pressed={searchFilters.recognition_types.includes(key)} className={searchFilters.recognition_types.includes(key)?"active":""} onClick={()=>toggleRecognition(key)}>{label}</button>)}
            </div>
            <button type="button" className="secondary search-filter-toggle" onClick={()=>setSearchPanel(true)}><SlidersHorizontal/>筛选</button>
          </div>

          {!query&&!searchBusy&&<div className="search-hints"><span>{TOOLBAR.searchHintLabel}</span>{["山间风景","森林","日落","城市"].map(t=><button key={t} type="button" onClick={()=>{setQuery(t);search(t)}}>{t}</button>)}</div>}
          <p className="mobile-search-total" role="status">{searchBusy?"":`已显示 ${results.length}${searchTotal?` / ${searchTotal}`:""} 个片段`}</p>
          {searchPanel&&<Sheet title="搜索筛选" onClose={()=>setSearchPanel(false)}><div className="search-panel-controls">{searchControls}<button className="primary" onClick={()=>setSearchPanel(false)}>查看结果</button></div></Sheet>}
        </>:<>
          {/* 顺序按原型（app.js L106）：搜索框 →「试着搜」→ 工具栏（一行分段 + 结果数）→ 结果。
              先前把「试着搜」放在工具栏下方，与原型相反。 */}
          {!query&&!searchBusy&&<div className="search-hints"><span>{TOOLBAR.searchHintLabel}</span>{["山间风景","森林","日落","城市"].map(t=><button key={t} type="button" onClick={()=>{setQuery(t);search(t)}}>{t}</button>)}</div>}
          <div className="search-toolbar">
            <div className="recognition-filter" role="group" aria-label="识别类型">
              <button aria-pressed={!searchFilters.recognition_types.length} className={!searchFilters.recognition_types.length?"active":""} onClick={()=>applySearchFilter({recognition_types:[]})}>{TOOLBAR.searchTypes[0]}</button>
              {recognitionOptions.map(([key,label])=><button key={key} aria-pressed={searchFilters.recognition_types.includes(key)} className={searchFilters.recognition_types.includes(key)?"active":""} onClick={()=>toggleRecognition(key)}>{label}</button>)}
            </div>
            <span className="search-count">{searchBusy?"":`已显示 ${results.length}${searchTotal?` / ${searchTotal}`:""} 个相关片段`}</span>
            <button type="button" className="secondary search-filter-toggle" aria-expanded={searchFiltersOpen} onClick={()=>setSearchFiltersOpen(value=>!value)}><SlidersHorizontal/>筛选</button>
          </div>
          {searchFiltersOpen&&<div className="search-filter-panel">{searchControls}</div>}
        </>}{error&&!searchFailedAppend&&<div className="error banner" role="alert"><span>搜索失败<details><summary>详情</summary>{error}</details></span><button className="secondary" onClick={()=>{const task=recentSearches.find(row=>row.id===displayedSearchTask.current&&row.status==="completed");const attempt=searchAttempt.current;if(task)void openSearchResult(task,false);else if(attempt)void search(attempt.text,attempt.image,attempt.filters,true)}}>重试</button></div>}{results.length>0&&(searchBusy||error)&&<p className="search-state-note" role="status">{searchBusy?"正在更新，当前显示":"当前显示"}：{resultLabel}</p>}{searchBusy&&!results.length?<div className="loading"><RefreshCw className="spin"/><p>{currentSearchTask?"搜索正在后台进行，可以离开此页":searchUploading?"正在上传查询图片…":"正在提交搜索…"}</p></div>:<div className={isMobile?"result-list":"result-list"}>
                {/* 手机：每项先呈现主要命中，其余片段在 details 里展开。桌面行保持原样，
                    两者共用同一份 results 与同一批跳转回调，因此行为完全一致。 */}
                {isMobile&&results.map(result=>{const video=videoById.get(result.video_id);const title=video?mediaTitle(video):cleanMediaTitle(result.display_name);return <MobileResultRow key={`m-${result.frame_id}`} result={result} title={title} onPlay={()=>void playResult(result)}/>})}
                {!isMobile&&results.map(result=>{const video=videoById.get(result.video_id);const detail=result.match_details?.[0];const title=video?mediaTitle(video):cleanMediaTitle(result.display_name);const activate=()=>void playResult(result);return <article className="search-result" key={result.frame_id} role="button" tabIndex={0} aria-label={isImageMedia(result)?`查看图片 ${title}`:`播放 ${title}，从 ${formatTime(result.segment_start_ms)} 开始`} onClick={activate} onKeyDown={event=>{if(event.key==="Enter"||event.key===" "){event.preventDefault();activate()}}}><div className="result-thumb"><Thumb src={result.thumbnail_url||result.preview_url} title={title}/>{!isImageMedia(result)&&<span className="duration">{formatTime(result.timestamp_ms)}</span>}<i>{isImageMedia(result)?<ImageIcon/>:<Play fill="currentColor"/>}</i></div><div><h2>{title}</h2><p>{result.catalog_code||result.source_name}{isImageMedia(result)?" · 图片":` · 命中时间 ${formatTime(result.segment_start_ms)}–${formatTime(result.segment_end_ms)}`}</p><div className="match-card"><span><Sparkles/>AI 匹配</span><div>{result.match_sources.map(source=><b key={source}>{({semantic:"画面语义",image:"相似画面",ocr:"OCR 文字",subtitle:"字幕",person:"人物识别",metadata:"影片资料",filename:"文件名",path:"路径"} as Record<string,string>)[source]||source}</b>)}</div></div>{detail?.text&&<blockquote className="match-excerpt">{detail.text}</blockquote>}</div><button className="icon-button search-save" aria-label={`${video?.favorited?"取消收藏":"收藏"} ${title}`} aria-pressed={Boolean(video?.favorited)} onClick={event=>{event.stopPropagation();void saveSearchResult(result)}} onKeyDown={event=>event.stopPropagation()}><Bookmark/></button></article>})}{!searchBusy&&results.length>0&&(!error||searchFailedAppend)&&<><AutoLoadMore hasMore={Boolean(searchCursor)} busy={searchMoreBusy} error={searchFailedAppend?error:undefined} onLoad={()=>loadMoreSearch()}/>{error&&searchFailedAppend&&<div role="alert">更多结果加载失败，已显示的结果仍可使用。<details><summary>详情</summary>{error}</details></div>}</>}{!results.length&&!error&&<div className="empty"><Search/><h3>{resultLabel?"没有找到相关片段":"输入关键词或选择图片"}</h3>{resultLabel&&<><p>{searchFilters.source_ids.length||searchFilters.tag_ids.length||searchFilters.recognition_types.length||searchFilters.min_width||searchFilters.has_people!==undefined||searchFilters.min_duration_ms?"当前筛选条件下没有匹配片段，可清除筛选后重试。":"可尝试其他关键词，或在任务中心查看媒体处理进度。"}</p><button className="secondary" onClick={()=>applySearchFilter({source_ids:[],recognition_types:[],tag_ids:[],min_width:undefined,has_people:undefined,min_duration_ms:undefined,sort:"relevance"})}>清除筛选并重试</button><button className="secondary" onClick={()=>navigate("tasks")}>查看处理任务</button></>}</div>}</div>}</div></AsyncBoundary>}
      <RetainedPage active={page==="library"}><AsyncBoundary status={mergeLoadStatus(loadStatus.sources,loadStatus.videos)} label="媒体资料库" onRetry={()=>void Promise.all([loadSources(),loadVideos()])}><LibraryPage active={page==="library"} sources={sources} videos={videos} uploads={uploads} uploadCounts={uploadPage} downloads={downloads} queue={queueEntries} transfersLoading={transfersLoading} reload={reloadAll} onUpload={()=>setUploadOpen(true)} onUploadCenter={()=>navigate("uploads")} groups={groups} tagId={searchFilters.tag_ids[0]||""} onTag={id=>setSearchFilters(current=>({...current,tag_ids:id?[id]:[]}))} onPlay={playFromList} masked={masked} onChanged={()=>void Promise.all([loadHome(true),loadVideos(true),loadProfile(true)])}/></AsyncBoundary></RetainedPage>
      <RetainedPage active={page==="series"}><AsyncBoundary status={mergeLoadStatus(loadStatus.collections,loadStatus.videos,loadStatus.groups)} label="合集" onRetry={()=>void Promise.all([loadCollections(),loadVideos(),loadGroups()])}><CollectionsPage collections={collections} allVideos={videos} groups={groups} route={collectionRoute} onRoute={openCollectionRoute} reload={async()=>{await Promise.all([loadHome(true),loadCollections(),loadVideos()])}} onPlay={playFromList}/></AsyncBoundary></RetainedPage>
      {page==="tags"&&<AsyncBoundary status={mergeLoadStatus(loadStatus.groups,loadStatus.videos)} label="分类与标签" onRetry={()=>void Promise.all([loadGroups(),loadVideos()])}><TagsPage groups={groups} videos={videos} reload={loadSecondary} onVideosChanged={()=>void Promise.all([loadHome(true),loadVideos()])} onBrowse={tagId=>{setSearchFilters(current=>({...current,tag_ids:tagId?[tagId]:[]}));navigate("library")}}/></AsyncBoundary>}
      {page==="actors"&&<ActorsPage reload={()=>{void loadSecondary();void loadHome(true);void loadVideos(true)}} onTasks={()=>navigate("tasks")} onPlay={playFromList}/>}
      {page==="uploads"&&<AsyncBoundary status={mergeLoadStatus(loadStatus.uploads,loadStatus.downloads,loadStatus.sources)} label="传输任务" onRetry={()=>void Promise.all([loadUploads(),loadDownloads(),loadSources()])}><UploadsPage onPlay={id=>{void api<Video>(`/videos/${encodeURIComponent(id)}`).then(video=>play(video)).catch(reason=>toast((reason as Error).message,"error"))}} uploads={uploadPage.items} uploadPage={uploadPage} downloads={downloads} onDownloads={setDownloads} sources={sources} filters={uploadFilters} reload={()=>loadUploads()} onPage={(next,filters)=>loadUploads(false,next,filters)} onUpdate={updateUploadTasks} onUpload={()=>setUploadOpen(true)} onTasks={()=>navigate("tasks")} queue={queueEntries} onQueuePause={id=>void uploadQueue.pause(id)} onQueueResume={id=>void uploadQueue.resume(id)} onQueueRetry={id=>void uploadQueue.retry(id)} onQueueCancel={id=>void uploadQueue.cancel(id)} onQueueAttach={(id,file)=>uploadQueue.attachFile(id,file)}/></AsyncBoundary>} {page==="profile"&&<AsyncBoundary status={mergeLoadStatus(loadStatus.profile,loadStatus.preferences)} label="个人中心" onRetry={()=>void Promise.all([loadProfile(),loadPreferences()])}><ProfilePage profile={profile} preferences={preferences} onPreferences={updatePreferences} onProfile={setProfile} onLogout={()=>{uploadQueue.stop();setAuthenticated(false);void check()}} onPlay={playFromList} onBrowse={()=>navigate("library")} masked={masked} accessMode={accessMode}/></AsyncBoundary>} {page==="tasks"&&<TaskCentrePage onUploads={()=>navigate("uploads")} onSources={()=>{sessionStorage.setItem("imagefind:open-sources","1");navigate("library")}}/>} {page==="settings"&&<SettingsPage onDuplicatePlay={(id,start)=>{void api<Video>(`/videos/${encodeURIComponent(id)}`).then(video=>play(video,start)).catch(reason=>toast((reason as Error).message,"error"))}} onDuplicateChanged={()=>{void reloadAll()}} preferences={preferences} sources={sources} onPreferences={updatePreferences} reduceMotion={reduceMotion} onReduceMotion={setReduceMotion} onSources={()=>{sessionStorage.setItem("imagefind:open-sources","1");navigate("library")}} onTasks={()=>navigate("tasks")}/>}
      {page==="player"&&!activeVideo&&<div className="page"><div className={error?"empty async-error":"loading"} role="status">{error?<><AlertCircle/><h3>无法读取视频</h3><p>{error}</p><button className="secondary" onClick={()=>window.history.back()}>返回</button></>:<><RefreshCw className="spin"/><p>正在读取视频…</p></>}</div></div>}
      {page==="player"&&activeVideo?.id===detailRefreshError?.id&&detailRefreshError&&<div className="error banner" role="alert">{detailRefreshError.message}<button className="secondary" disabled={detailRefreshing} onClick={()=>void refreshEditedVideo(detailRefreshError.id)}>重新读取详情</button></div>}
      {page==="player"&&activeVideo&&isImageMedia(activeVideo)&&<ImageViewer media={activeVideo} queue={playbackQueue.length?playbackQueue:videos} onBack={()=>window.history.back()} onOpen={next=>void play(next,undefined,false,playbackQueue)} onState={updateVideoState}/>}
      {page==="player"&&activeVideo&&!isImageMedia(activeVideo)&&<PlayerPage playbackQueue={playbackQueue} playbackCollectionId={(window.history.state?.imagefindNavigation as AppHistoryState|undefined)?.playbackCollectionId} key={activeVideo.id} video={activeVideo} startMs={startMs} videos={videos} collections={collections} onBack={()=>window.history.back()} onPlay={(next,inCollection)=>void play(next,undefined,inCollection)} onEdit={()=>setEditVideo(activeVideo)} onDeleted={async()=>{setActiveVideo(null);navigate(previousPage==="player"?"home":previousPage);await Promise.all([loadHome(true),loadCollections(),loadVideos(),api<Profile>("/profile").then(setProfile)])}} preferences={preferences} onPreferences={updatePreferences} onState={updateVideoState} onCollectionsChanged={async()=>{await Promise.all([loadHome(true),loadCollections(),loadVideos()])}}/>}
    </main>
    <UploadDialog open={uploadOpen} sources={sources} groups={groups} collections={collections} preferences={preferences} onPreferences={updatePreferences} onClose={()=>setUploadOpen(false)} onEnqueue={async(files,options)=>{const added=await uploadQueue.enqueue(files,options);void Promise.all([loadUploads(true,1),loadVideos(true)]);return added}} onCollectionsChanged={async()=>{await Promise.all([loadHome(true),loadCollections(true)])}}/>
    {editVideo&&<MetadataDialog video={editVideo} groups={groups} seriesOptions={collections.map(item=>item.name)} onClose={()=>setEditVideo(null)} onSaved={async()=>{await Promise.all([refreshEditedVideo(editVideo.id),loadHome(true),loadCollections()])}}/>}
    <AppDialogHost/>
    <DialogAccessibility/><ToastHost/>
  </div>;
}

