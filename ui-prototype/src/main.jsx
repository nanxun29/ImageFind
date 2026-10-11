import React, { useEffect, useMemo, useRef, useState } from "react";
import { createRoot } from "react-dom/client";
import {
  Activity, AlertCircle, ArrowDownToLine, ArrowLeft, Bell, Bookmark, Boxes, Check,
  CheckCircle2, ChevronDown, ChevronRight, CircleUserRound, Clock3, Cloud, Database,
  Download, Ellipsis, Eye, EyeOff, Film, Filter, Folder, FolderOpen, Gauge, Grid2X2,
  HardDrive, Heart, History, Home, Image, KeyRound, Library, List, ListFilter, LockKeyhole,
  Maximize, Menu, Minimize, MonitorCog, Moon, MoreHorizontal, Pause, Pencil, Play, Plus,
  RefreshCw, RotateCcw, Search, Settings, ShieldCheck, SkipBack, SkipForward, Sparkles,
  Subtitles, Sun, Tags, ThumbsUp, Trash2, Upload, UserRound, UsersRound, Volume2, VolumeX, Wifi,
  X, Zap
} from "lucide-react";
import {
  collections, downloadTasks, jobSummary, jobTasks, laneSummary,
  people, searchResults, tagGroups, uploadSummary, uploadTasks, videos
} from "./mockData";
import "./styles.css";

const pageMeta = {
  home: ["首页", Home], search: ["搜索", Search], library: ["资料库", Library],
  collections: ["合集", Boxes], uploads: ["上传中心", Upload], tags: ["分类与标签", Tags],
  people: ["演员与人物", UsersRound], tasks: ["任务中心", Activity], profile: ["个人中心", CircleUserRound], settings: ["设置", Settings]
};

const desktopGroups = [
  { label: "发现", pages: ["home", "search"] },
  { label: "媒体", pages: ["library", "collections"] },
  { label: "管理", pages: ["uploads", "tasks", "tags", "people"] }
];

const morePages = ["library", "collections", "uploads", "tasks", "tags", "people", "settings"];

function routeFromHash() {
  const raw = location.hash.replace(/^#\//, "") || "home";
  const [page, id] = raw.split("/");
  return { page: page === "player" ? "player" : pageMeta[page] ? page : "home", id };
}

function Scene({ scene, label, className = "", wide = false }) {
  return (
    <span className={`scene scene-${scene} ${wide ? "wide" : ""} ${className}`.trim()} role="img" aria-label={label}>
      <i className="scene-light" />
      <i className="scene-depth" />
      <b>{label}</b>
    </span>
  );
}

function IconButton({ label, children, className = "", ...props }) {
  return <button className={`icon-button ${className}`.trim()} aria-label={label} title={label} {...props}>{children}</button>;
}

function PageTitle({ title, description, action, back, compact = false }) {
  return (
    <header className={`page-title ${compact ? "compact" : ""}`}>
      {back && <IconButton label="返回" className="page-back" onClick={back}><ArrowLeft /></IconButton>}
      <div><h1>{title}</h1>{description && <p>{description}</p>}</div>
      {action && <div className="page-title-action">{action}</div>}
    </header>
  );
}

function SkeletonPage() {
  return <div className="state-layout" aria-label="正在加载"><div className="skeleton hero-skeleton"/><div className="skeleton-line wide"/><div className="skeleton-line"/><div className="skeleton-grid">{Array.from({length:6},(_,i)=><div className="skeleton tile-skeleton" key={i}/>)}</div></div>;
}

function EmptyState({ icon: Icon = Film, title = "这里还没有内容", text = "完成第一次添加后，内容会出现在这里。", action }) {
  return <div className="empty-state"><span><Icon /></span><h2>{title}</h2><p>{text}</p>{action}</div>;
}

function ErrorState({ onRetry }) {
  return <div className="empty-state error-state"><span><AlertCircle /></span><h2>内容暂时无法加载</h2><p>网络连接已恢复，可以重新读取本地数据。你的设置和进度不会丢失。</p><button className="primary" onClick={onRetry}><RefreshCw />重新加载</button></div>;
}

function DemoBoundary({ state, children, empty }) {
  if (state === "loading") return <SkeletonPage />;
  if (state === "empty") return empty || <EmptyState />;
  if (state === "error") return <ErrorState onRetry={() => location.reload()} />;
  return children;
}

function VideoCard({ video, columns, onPlay, selected = false }) {
  return (
    <button className={`video-card columns-${columns} ${selected ? "selected" : ""}`} onClick={() => onPlay(video)} aria-label={`播放 ${video.title}`}>
      <span className="video-cover">
        <Scene scene={video.scene} label={video.title} />
        <span className="quality">{video.quality}</span>
        <span className="duration">{video.duration}</span>
        <span className="cover-play"><Play fill="currentColor" /></span>
        {video.progress > 0 && <i className="watch-progress"><b style={{ width: `${video.progress * 100}%` }} /></i>}
      </span>
      <span className="video-copy">
        <strong>{video.title}</strong>
        <small>{video.year} · {video.tags.join(" · ")}</small>
      </span>
    </button>
  );
}

function HomePage({ onNavigate, onPlay, columns, setColumns, demoState }) {
  const [filter, setFilter] = useState("全部");
  const filters = ["全部", "最近新增", "4K", "已整理", "待整理"];
  const shown = filter === "4K" ? videos.filter(v => v.quality.includes("4K")) : filter === "待整理" ? videos.slice(8) : videos;
  return (
    <main className="page home-page">
      <section className="home-search" aria-label="搜索引导">
        <div><Sparkles /><span><strong>搜索视频里的任何内容</strong><small>画面、文字、人物与字幕 · 快捷键 ⌘ K</small></span></div>
        <ul className="home-examples">
          {["海边日落", "夜行列车", "咖啡店的下午"].map(example => (
            <li key={example}><button type="button" onClick={() => onNavigate("search")}>{example}<ChevronRight/></button></li>
          ))}
        </ul>
      </section>
      <div className="content-toolbar">
        <div className="filter-chips" aria-label="首页筛选">{filters.map(item => <button key={item} className={filter === item ? "active" : ""} onClick={() => setFilter(item)}>{item}</button>)}</div>
        <div className="layout-toggle" role="group" aria-label="视频布局"><IconButton label="单列" className={columns === 1 ? "active" : ""} onClick={() => setColumns(1)}><List /></IconButton><IconButton label="双列" className={columns === 2 ? "active" : ""} onClick={() => setColumns(2)}><Grid2X2 /></IconButton></div>
      </div>
      <section className="media-section">
        <header><div><h1>{filter === "全部" ? "最近新增" : filter}</h1><p>{shown.length} 部影片 · 本地索引已更新</p></div><button className="text-button" onClick={() => onNavigate("library")}>查看资料库<ChevronRight /></button></header>
        <DemoBoundary state={demoState} empty={<EmptyState title="媒体库还是空的" text="添加资料库或上传第一部视频，ImageFind 会在本地完成整理。" action={<button className="primary"><Plus />添加媒体</button>} />}>
          <div className={`video-grid columns-${columns}`}>{shown.map(video => <VideoCard key={video.id} video={video} columns={columns} onPlay={onPlay} />)}</div>
        </DemoBoundary>
      </section>
    </main>
  );
}

function SearchPage({ onPlay, demoState, onBack }) {
  const [query, setQuery] = useState("海边日落");
  const [mode, setMode] = useState("全部");
  const [filtersOpen, setFiltersOpen] = useState(false);
  const modes = [["全部", Search], ["画面", Image], ["OCR", ListFilter]];
  return (
    <main className="page search-page">
      <PageTitle title="搜索" description="找到视频中的某一刻，而不只是文件名。" back={onBack} />
      <form className="search-command" onSubmit={e => e.preventDefault()}>
        <Search /><input value={query} onChange={e => setQuery(e.target.value)} aria-label="搜索内容" placeholder="搜索画面、文字、人物或字幕" /><button type="button" className="image-search"><Image />以图搜索</button><button className="primary">搜索</button>
      </form>
      <div className="search-toolbar">
        <div className="mode-tabs" role="tablist">{modes.map(([label, Icon]) => <button role="tab" aria-selected={mode === label} className={mode === label ? "active" : ""} key={label} onClick={() => setMode(label)}><Icon />{label}</button>)}</div>
        <button className="secondary filter-trigger" onClick={() => setFiltersOpen(true)}><Filter />更多筛选<span>2</span></button>
      </div>
      <div className="applied-filters"><span>来源：全部</span><span>时长：30 分钟以内</span><button>清除全部</button></div>
      <DemoBoundary state={demoState} empty={<EmptyState icon={Search} title="没有找到相关片段" text="换一种描述，或尝试选择其他识别类型。" />}>
        <section className="search-results"><header><div><h1>“{query || "海边日落"}”的相关片段</h1><p>3 个结果 · 按相关度排序</p></div></header>{searchResults.map(result => { const video = videos.find(v => v.id === result.videoId); return <button className="result-row" key={result.id} onClick={() => onPlay(video, result.at)}><span className="result-cover"><Scene scene={result.scene} label={video.title} wide/><b>{result.at}</b><i><Play fill="currentColor"/></i></span><span className="result-copy"><span className="match-type"><Sparkles />{result.type}<b>{result.score}</b></span><strong>{video.title}</strong><p>{result.text}</p><small>命中片段 {result.range} · 点击从 {result.at} 播放</small></span><ChevronRight /></button>})}</section>
      </DemoBoundary>
      {filtersOpen && <div className="overlay" onMouseDown={e => e.target === e.currentTarget && setFiltersOpen(false)}><section className="sheet filter-sheet" role="dialog" aria-modal="true" aria-label="更多筛选"><header><div><h2>筛选搜索结果</h2><p>只保留与你当前需求有关的条件</p></div><IconButton label="关闭" onClick={() => setFiltersOpen(false)}><X /></IconButton></header><div className="filter-block"><strong>识别类型</strong><div className="choice-grid">{["画面语义", "OCR 文字", "人物识别", "字幕", "影片资料"].map((x,i)=><button className={i<2?"selected":""} key={x}>{i<2&&<Check/>}{x}</button>)}</div></div><div className="filter-block"><strong>影片条件</strong><label>媒体来源<select><option>全部资料库</option><option>移动云盘</option><option>本地媒体</option></select></label><label>最长时长<select><option>30 分钟以内</option><option>1 小时以内</option><option>不限</option></select></label></div><footer><button className="secondary">清除全部</button><button className="primary" onClick={() => setFiltersOpen(false)}>显示 3 个结果</button></footer></section></div>}
    </main>
  );
}

function LibraryPage({ onBack, demoState }) {
  const sources = [
    { name: "移动云盘", kind: "AList 加密", icon: LockKeyhole, status: "在线", detail: "33 部影片 · 118 GB", color: "blue" },
    { name: "家庭影像", kind: "WebDAV", icon: Cloud, status: "在线", detail: "16 部影片 · 52 GB", color: "cyan" },
    { name: "本地媒体", kind: "本地目录", icon: HardDrive, status: "在线", detail: "8 部影片 · 26 GB", color: "violet" }
  ];
  return <main className="page"><PageTitle title="资料库" description="管理媒体来源、目录和扫描状态。" back={onBack} action={<button className="primary"><Plus />添加来源</button>} /><DemoBoundary state={demoState}><section className="source-list">{sources.map(({name,kind,icon:Icon,status,detail,color})=><article className="source-row" key={name}><span className={`source-icon ${color}`}><Icon/></span><div><strong>{name}</strong><p>{kind} · {detail}</p></div><span className="online"><i/>{status}</span><button className="secondary"><FolderOpen/>浏览</button><IconButton label="更多操作"><MoreHorizontal/></IconButton></article>)}</section><section className="library-browser"><header><div><h2>最近目录</h2><p>快速进入常用路径</p></div></header><div className="folder-grid">{["/旅行/2026","/家庭/日常","/素材/待整理","/归档/已完成"].map((x,i)=><button key={x}><span><Folder/></span><strong>{x.split("/").pop()}</strong><small>{[12,8,5,24][i]} 部影片</small></button>)}</div></section></DemoBoundary></main>;
}

function CollectionsPage({ onBack, onPlay, demoState }) {
  const [active, setActive] = useState(collections[0]);
  const collectionVideos = videos.filter(v => v.collection === active.name);
  const displayVideos = collectionVideos.length >= 4 ? collectionVideos : videos.slice(0, 6);
  return <main className="page"><PageTitle title="合集" description="用章节与小节组织连续内容。" back={onBack} action={<button className="primary"><Plus />新建合集</button>} /><DemoBoundary state={demoState}><div className="collections-layout"><nav className="collection-rail" aria-label="合集列表">{collections.map(item=><button key={item.id} className={active.id===item.id?"active":""} onClick={()=>setActive(item)}><Scene scene={item.scene} label={item.name}/><span><strong>{item.name}</strong><small>{item.count} 部 · {item.duration}</small></span></button>)}</nav><section className="collection-detail"><header className="collection-hero"><Scene scene={active.scene} label={active.name}/><div><span className="privacy-pill"><LockKeyhole/>私有合集</span><h2>{active.name}</h2><p>{active.description}</p><small>{active.count} 部影片 · {active.duration}</small><div><button className="primary"><Play fill="currentColor"/>播放全部</button><button className="secondary"><Pencil/>编辑合集</button></div></div></header><div className="chapter-layout"><aside><h3>目录</h3>{active.chapters.map((chapter,i)=><button className={i===1?"active":""} key={chapter}><span>{String(i+1).padStart(2,"0")}</span>{chapter}<small>{i+2} 部</small></button>)}</aside><div className="collection-video-list"><header><div><h3>沿海公路</h3><p>{displayVideos.length} 部影片</p></div><button className="text-button">调整顺序</button></header>{displayVideos.map((video,i)=><button key={video.id} onClick={()=>onPlay(video)}><span className="order">{i+1}</span><Scene scene={video.scene} label={video.title}/><span><strong>{video.title}</strong><small>{video.duration} · {video.quality}</small></span><MoreHorizontal/></button>)}</div></div></section></div></DemoBoundary></main>;
}

// ---------------------------------------------------------------------------
// 传输与任务中心（0.5.47 重设计 · 原型）
//
// 硬约束（详见 NOTES-transfers-tasks.md）：
//  1. 一行只说三件事：标题 · 状态 · 进度；其余信息与全部操作进详情层；
//  2. 进度必须真实：真实百分比 / 阶段百分比 / 不确定态，绝不画假的 0% 或 100%；
//  3. 已结束（完成+取消）不进默认视图；分组标题不可折叠；
//  4. 尺寸与间距一律走 token；窄屏是重排，不是把桌面布局挤到换行。
// ---------------------------------------------------------------------------

// 分段：默认「活动」= 进行中+等待+失败，已结束单独一段，不再默认占位
const uploadSegments = [
  { key: "moving", label: "活动" },
  { key: "active", label: "进行中" },
  { key: "waiting", label: "等待" },
  { key: "failed", label: "失败" },
  { key: "ended", label: "已结束" }
];

const movingGroups = ["active", "waiting", "failed"];

// 列表不再按状态分栏（顶部状态分段已经是筛选器），只按 失败→进行中→等待→已结束 排序。

const badgeText = {
  dedup: "SHA-256 安全秒传",
  resume: "断点续传",
  recovery: "恢复副本已保留",
  reupload: "源文件已丢失，需重新上传",
  cancelled: "已取消"
};

// 需后端支持清单：只在原型控制器打开时出现，集中展示而不是散落成方框
const backendGaps = {
  external_progress: "云盘侧复制进度（external_progress / external_status / external_task_ref）后端已在返回，界面尚未使用。",
  job_filter: "「任务中心」的状态与关键字筛选目前只能过滤已取回的一页；/v1/jobs 只接受 lane 参数。",
  job_video: "任务与影片的关联（video_id）后端没有返回，所以「关联影片」与「在文件库中定位」只能靠任务消息里的片名。",
  downloads_page: "后台下载没有筛选与分页，一次返回全部记录。",
  jobs_bulk: "后端只有按上传任务的 bulk-actions，没有任务的批量操作。"
};

function BackendNote({ show, children }) {
  if (!show) return null;
  return <p className="backend-note"><Sparkles/><span>{children}</span></p>;
}

// 状态分段同时是筛选器：摘要与状态下拉合并成一个控件，且必须唯一选中
function StateSegments({ label, value, onChange, items, counts }) {
  return (
    <div className="state-segments" role="group" aria-label={label}>
      {items.map(item => (
        <button key={item.key} type="button" className={`${item.key === value ? "active" : ""} ${item.key}`.trim()} aria-pressed={item.key === value} onClick={() => onChange(item.key)}>
          <span>{item.label}</span>
          <b>{counts?.[item.key] ?? 0}</b>
        </button>
      ))}
    </div>
  );
}

// 自绘复选框：appearance:none + CSS 勾，无额外文本节点，无障碍名走 aria-label
function Checkbox({ label, checked, onChange }) {
  return <input type="checkbox" className="checkbox" aria-label={label} checked={checked} onChange={onChange}/>;
}

function StageList({ stages }) {
  return (
    <ol className="stage-list">
      {stages.map((stage, index) => (
        <li className={stage.state} key={stage.key}>
          <i aria-hidden="true">{stage.state === "completed" ? <Check/> : index + 1}</i>
          <span>{stage.label}</span>
          <em>{stage.state === "completed" ? "完成"
            : stage.state === "active" ? `${Math.round(stage.progress * 100)}%`
            : stage.state === "failed" ? "失败"
            : stage.state === "cancelled" ? "已取消" : "等待"}</em>
        </li>
      ))}
    </ol>
  );
}

function DetailFacts({ rows }) {
  return <dl className="detail-facts">{rows.filter(row => row[1]).map(([term, value]) => <div key={term}><dt>{term}</dt><dd>{value}</dd></div>)}</dl>;
}

// 详情层：承载行里被移走的全部信息与全部操作
function DetailSheet({ title, chip, group, facts, stages, badges, error, consequence, actions, notes, showBackend, onClose }) {
  return (
    <div className="overlay" onMouseDown={event => event.target === event.currentTarget && onClose()}>
      <section className="sheet detail-sheet" role="dialog" aria-modal="true" aria-label={`${title} 详情`}>
        <header>
          <div>
            <h2>{title}</h2>
            <span className={`row-chip ${group}`}>{chip}</span>
          </div>
          <IconButton label="关闭详情" onClick={onClose}><X/></IconButton>
        </header>
        {error && <p className="row-error"><AlertCircle/><span><strong>{error}</strong>{consequence ? `　${consequence}` : ""}</span></p>}
        {error && <div className="detail-consequence">{consequence}</div>}
        {stages && <section className="detail-block"><h3>处理阶段</h3><StageList stages={stages}/></section>}
        <section className="detail-block"><h3>任务信息</h3><DetailFacts rows={facts}/></section>
        {badges?.length ? <section className="detail-block"><h3>传输特性</h3><div className="row-badges">{badges.map(badge => <b className={badge} key={badge}>{badgeText[badge]}</b>)}</div></section> : null}
        {notes?.map(note => <BackendNote show={showBackend} key={note}>{backendGaps[note]}</BackendNote>)}
        <footer>{actions}</footer>
      </section>
    </div>
  );
}

function BackendGapPanel({ onClose }) {
  return (
    <div className="overlay" onMouseDown={event => event.target === event.currentTarget && onClose()}>
      <section className="sheet detail-sheet" role="dialog" aria-modal="true" aria-label="需后端支持清单">
        <header><div><h2>需后端支持</h2><span className="row-chip waiting">原型标注</span></div><IconButton label="关闭" onClick={onClose}><X/></IconButton></header>
        <p className="detail-lead">这些能力目前没有对应接口，原型里只做示意，不作为可交付承诺。</p>
        <ul className="gap-list">{Object.entries(backendGaps).map(([key, text]) => <li key={key}><Sparkles/><span>{text}</span></li>)}</ul>
      </section>
    </div>
  );
}

// ---------------------------------------------------------------------------
// 上传中心
// ---------------------------------------------------------------------------

// 列式表格：与系统既有的资料库文件表（frontend/src/App.tsx:934 的 file-table/file-row/file-head）
// 同一范式 —— 表头行 + grid 列 + hairline 分隔 + 空值渲染 —，只是列不同。
// 行里只放列；阶段明细、信任徽标、完整路径、错误全文、设备与尝试次数都在详情层。
function stageNumber(task) {
  const index = task.stages ? task.stages.findIndex(stage => stage.state === "active" || stage.state === "failed") : -1;
  return index >= 0 ? index + 1 : (task.stages ? task.stages.length : 1);
}

function laneIcon(lane) {
  return lane === "ai" ? <Activity/> : lane === "transfer" ? <Upload/> : lane === "download" ? <Download/> : <Gauge/>;
}

// 表头行：沿用 .file-head 的做法（≤720 隐藏）
function TableHead({ columns, batchMode }) {
  return (
    <div className="row-head-line" aria-hidden="true">
      {batchMode && <span className="cell-select"/>}
      <span className="cell-thumb"/>
      {columns.map(column => <span className={column.className} key={column.label}>{column.label}</span>)}
    </div>
  );
}

function UploadRow({ task, batchMode, selected, onSelect, onOpen }) {
  const { group } = task;
  const cancelled = task.phase === "cancelled";
  const statusWord = cancelled ? "已取消" : task.phaseLabel;
  const video = task.videoId ? videos.find(item => item.id === task.videoId) : null;
  const icon = group === "ended" && cancelled ? <X/>
    : group === "ended" ? <CheckCircle2/>
    : group === "failed" ? <AlertCircle/>
    : group === "waiting" ? <Clock3/>
    : <Upload/>;
  const subline = task.error || task.detail || task.filename;
  const percent = task.progressKind === "bytes" || task.progressKind === "stage" ? Math.round(task.progress * 100) : null;
  const running = group === "active" || group === "waiting";
  return (
    <article className={`transfer-row ${group}${selected ? " selected" : ""}`}>
      {batchMode && <label className="cell-select"><Checkbox label={`选择 ${task.title}`} checked={selected} onChange={() => onSelect(task.id)}/></label>}
      <span className="cell-thumb">
        {video
          ? <Scene scene={video.scene} label={task.title}/>
          : <span className={`thumb-fallback ${group}`}><i>{stageNumber(task)}</i><Upload/></span>}
        <b className="thumb-badge">{video ? video.duration : task.size}</b>
      </span>
      <button type="button" className="cell-name" onClick={() => onOpen(task)} aria-label={`查看 ${task.title} 详情`}>
        <strong>{task.title}</strong>
        <span>{subline}</span>
      </button>
      <span className={`cell-status ${group}`}>
        <span className={`chip ${group}${cancelled ? " cancelled" : ""}`}>{icon}{statusWord}</span>
        {running && (percent === null
          ? <i className="cell-bar indeterminate" role="progressbar" aria-label={`${task.phaseLabel}，百分比未知`}><b/></i>
          : <i className="cell-bar" role="progressbar" aria-label={task.phaseLabel} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{ width: `${percent}%` }}/></i>)}
        {running && percent !== null && <em className="cell-percent">{percent}%</em>}
      </span>
      <span className="cell-target"><FolderOpen/><span>{task.target || "—"}</span></span>
      <span className="cell-time">{task.time || "—"}</span>
      
      <span className="cell-actions">
        {group === "failed" && <button type="button" className="primary" onClick={() => onOpen(task)}>{task.primary}</button>}
        <IconButton label={`${task.title} 的更多操作`}><MoreHorizontal/></IconButton>
      </span>
    </article>
  );
}

function DownloadRow({ task }) {
  const tone = task.status === "completed" ? "ended" : task.status === "failed" ? "failed" : task.status === "queued" ? "waiting" : "active";
  const icon = task.status === "completed" ? <CheckCircle2/> : task.status === "failed" ? <AlertCircle/> : task.status === "queued" ? <Clock3/> : <Download/>;
  const running = tone === "active" || tone === "waiting";
  const percent = task.status === "queued" ? null : Math.round(task.progress * 100);
  return (
    <article className={`transfer-row ${tone}`}>
      <span className="cell-thumb">
        <span className={`thumb-fallback ${tone}`}><i>{task.kindLabel}</i><Download/></span>
        <b className="thumb-badge">{task.kindLabel}</b>
      </span>
      <div className="cell-name static">
        <strong>{task.name}</strong>
        <span>{task.error || `${task.kindLabel} · 含 ${task.files} 个文件`}</span>
      </div>
      <span className={`cell-status ${tone}`}>
        <span className={`chip ${tone}`}>{icon}{task.statusLabel}</span>
        {running && (percent === null
          ? <i className="cell-bar indeterminate" role="progressbar" aria-label="下载进度未知"><b/></i>
          : <i className="cell-bar" role="progressbar" aria-label="下载进度" aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{ width: `${percent}%` }}/></i>)}
        {running && percent !== null && <em className="cell-percent">{percent}%{task.speed ? ` · ${task.speed}` : ""}</em>}
      </span>
      <span className="cell-target"><FolderOpen/><span>{task.target || "—"}</span></span>
      <span className="cell-time">{task.time || "—"}</span>
      
      <span className="cell-actions">
        {tone === "failed" && <button type="button" className="primary"><RefreshCw/>重试</button>}
        <IconButton label={`${task.name} 的更多操作`}><Trash2/></IconButton>
      </span>
    </article>
  );
}

const uploadColumns = [
  { label: "名称", className: "cell-name" },
  { label: "状态", className: "cell-status" },
  { label: "目标媒体库", className: "cell-target" },
  { label: "时间", className: "cell-time" },
  
  { label: "操作", className: "cell-actions" }
];

function UploadsPage({ onBack, onUpload, demoState, showBackend }) {
  const [tab, setTab] = useState("uploads");
  const [segment, setSegment] = useState("moving");
  const [page, setPage] = useState(1);
  const [batchMode, setBatchMode] = useState(false);
  const [selected, setSelected] = useState([]);
  const [detail, setDetail] = useState(null);
  const [gapsOpen, setGapsOpen] = useState(false);

  // 计数只有一个来源：正在渲染的这份数据。分段计数、分页总数、失败数全部派生，
  // 因此不可能出现「顶部分段 2 / 下面列表 3」这种自相矛盾。
  const totalOf = group => uploadTasks.filter(task => task.group === group).length;
  const counts = {
    all: uploadTasks.length,
    active: totalOf("active"),
    waiting: totalOf("waiting"),
    failed: totalOf("failed"),
    ended: totalOf("ended")
  };
  counts.moving = counts.active + counts.waiting + counts.failed;
  const priority = { failed: 0, active: 1, waiting: 2, ended: 3 };
  const matches = task => segment === "moving" ? movingGroups.includes(task.group) : task.group === segment;
  // 顶部已经是状态筛选器，所以列表不再按状态分栏：只按 失败→进行中→等待→已结束 排序
  const ordered = uploadTasks.filter(matches).slice().sort((a, b) => priority[a.group] - priority[b.group]);
  const pageSize = uploadSummary.pageSize;
  const pages = Math.max(1, Math.ceil(ordered.length / pageSize));
  const current = Math.min(page, pages);
  const visible = ordered.slice((current - 1) * pageSize, current * pageSize);
  const visibleIds = visible.map(task => task.id);
  const allSelected = visibleIds.length > 0 && visibleIds.every(id => selected.includes(id));
  const toggleSelect = id => setSelected(list => list.includes(id) ? list.filter(item => item !== id) : [...list, id]);
  const failedCount = counts.failed;

  return (
    <main className="page transfer-center">
      <PageTitle
        title="上传中心"
        description="浏览器上传、WebDAV 转存与媒体入库互不阻塞；后台下载在同一条时间线上。"
        back={onBack}
        action={<>
          {failedCount > 0 && <button className="primary" onClick={() => setSegment("failed")}><AlertCircle/>处理失败 ({failedCount})</button>}
          <button className={failedCount > 0 ? "secondary" : "primary"} onClick={onUpload}><Upload/>继续上传</button>
        </>}
      />

      <div className="transfer-bar">
        <nav className="segmented transfer-tabs" aria-label="传输类型">
          <button className={tab === "uploads" ? "active" : ""} aria-pressed={tab === "uploads"} onClick={() => setTab("uploads")}>上传记录 <b>{counts.all}</b></button>
          <button className={tab === "downloads" ? "active" : ""} aria-pressed={tab === "downloads"} onClick={() => setTab("downloads")}>后台下载 <b>{downloadTasks.length}</b></button>
        </nav>
        {tab === "uploads" && <StateSegments label="上传任务状态" value={segment} onChange={item => { setSegment(item); setPage(1); }} items={uploadSegments} counts={counts}/>}
      </div>

      <div className="transfer-bar secondary">
        <label className="bar-field search"><Search/><input placeholder={tab === "uploads" ? "文件名或标题" : "下载名称"} aria-label="搜索任务"/></label>
        <select className="bar-select" aria-label="排序方式" defaultValue="recent"><option value="recent">最新优先</option><option value="name">按名称</option><option value="size">按体积</option><option value="status">失败优先</option></select>
        <select className="bar-select" aria-label="按媒体库筛选" defaultValue="all"><option value="all">全部媒体库</option><option>家庭 WebDAV</option><option>本地媒体库</option><option>AList 加密库</option><option>OpenList 原生云盘</option></select>
        <div className="bar-actions">
          {tab === "uploads" && <button className={`secondary ${batchMode ? "active" : ""}`} aria-pressed={batchMode} onClick={() => { setBatchMode(!batchMode); setSelected([]); }}><Check/>批量</button>}
          {showBackend && <button className="secondary" onClick={() => setGapsOpen(true)}><Sparkles/>需后端支持</button>}
          <IconButton label="刷新任务" onClick={() => {}}><RefreshCw/></IconButton>
        </div>
        <button type="button" className="link-button pipeline-link" onClick={() => { location.hash = "#/tasks"; }}><Activity/>AI 识别与来源扫描的进度在任务中心</button>
        <span className="bar-note">
          <i className="live" aria-hidden="true"/>上次更新 {uploadSummary.updatedSecondsAgo} 秒前
          {pages > 1 ? <b>共 {ordered.length} 条，本页显示 {visible.length} 条</b> : null}
        </span>
      </div>

      {batchMode && <div className="selection-bar" role="toolbar" aria-label="批量操作">
        <button type="button" className="link-button" onClick={() => setSelected(allSelected ? [] : visibleIds)}>{allSelected ? "取消全选" : "全选本页"}</button>
        <strong>已选 {selected.length} 条</strong>
        <div>
          <button className="secondary" disabled={!selected.length}><RefreshCw/>批量重试</button>
          <button className="secondary danger" disabled={!selected.length}><X/>批量取消</button>
        </div>
      </div>}

      <DemoBoundary state={demoState} empty={<EmptyState icon={Upload} title="还没有上传记录" text="把视频拖进上传弹窗，或从手机相册一次选中多个文件。" action={<button className="primary" onClick={onUpload}><Upload/>继续上传</button>}/>}>
        {visible.length === 0
          ? <div className="empty-state"><span><Filter/></span><h2>没有符合条件的记录</h2><p>当前筛选是「{uploadSegments.find(item => item.key === segment)?.label}」。</p><button className="secondary" onClick={() => setSegment("moving")}>回到活动</button></div>
          : <div className={`data-table transfer-table${batchMode ? " batch" : ""}`}>
            <TableHead columns={uploadColumns} batchMode={batchMode}/>
            <div className="transfer-list">{visible.map(task => <UploadRow key={task.id} task={task} batchMode={batchMode} selected={selected.includes(task.id)} onSelect={toggleSelect} onOpen={setDetail}/>)}</div>
          </div>}
      </DemoBoundary>

      <nav className="transfer-pagination" aria-label="任务分页">
        <button className="secondary" disabled={current <= 1} onClick={() => setPage(current - 1)}>上一页</button>
        <span>第 {current} / {pages} 页<small>共 {ordered.length} 条 · 每页 {pageSize} 条</small></span>
        <button className="secondary" disabled={current >= pages} onClick={() => setPage(current + 1)}>下一页</button>
      </nav>

      {detail && <DetailSheet
        title={detail.title}
        chip={detail.phaseLabel}
        group={detail.group}
        error={detail.error}
        consequence={detail.consequence}
        stages={detail.stages}
        badges={detail.badges}
        notes={detail.needsBackend}
        showBackend={showBackend}
        facts={[
          ["体积", detail.size],
          ["已传输", detail.transferred],
          ["速度", detail.speed],
          ["目标媒体库", detail.target],
          ["保存路径", detail.path],
          ["加入合集", detail.collection],
          ["原始文件名", detail.filename],
          ["创建时间", detail.time],
          ["重试次数", detail.autoRetry ? `${detail.autoRetry} 次` : ""],
          ["排队位置", detail.queuePosition]
        ]}
        actions={<>
          {detail.group === "failed" && <button className="primary"><RotateCcw/>{detail.primary}</button>}
          {(detail.group === "active" || detail.group === "waiting") && <button className="secondary"><X/>取消</button>}
          <button className="secondary danger"><Trash2/>删除任务与副本</button>
        </>}
        onClose={() => setDetail(null)}
      />}
      {gapsOpen && <BackendGapPanel onClose={() => setGapsOpen(false)}/>}
    </main>
  );
}

// ---------------------------------------------------------------------------
// 任务中心
// ---------------------------------------------------------------------------

// 边界：任务中心只拥有「非传输类后台任务」两条通道。
// 上传/下载属于上传中心（上传记录 + 后台下载），这里不再出现它们的分类，
// 否则同一件事会在两个页面各说一遍。后端 /v1/jobs 仍有 transfer/download 通道，只是本页不提供入口。
const OWNED_LANES = ["ai", "scan"];
const laneSegments = [
  { key: "all", label: "全部" },
  { key: "ai", label: "AI 识别" },
  { key: "scan", label: "来源扫描" }
];

// 分段键必须与 jobGroupOf() 的返回值一致，否则计数恒为 0、点进去还是空列表
const jobSegments = [
  { key: "moving", label: "活动" },
  { key: "active", label: "进行中" },
  { key: "waiting", label: "等待" },
  { key: "failed", label: "失败" },
  { key: "ended", label: "已结束" }
];

function jobGroupOf(job) {
  if (job.status === "failed") return "failed";
  if (job.status === "running") return "active";
  if (job.status === "queued") return "waiting";
  return "ended";
}

function TaskRow({ job, onOpen }) {
  const group = jobGroupOf(job);
  const icon = group === "failed" ? <AlertCircle/> : group === "waiting" ? <Clock3/> : group === "ended" ? <CheckCircle2/> : <Activity/>;
  const running = group === "active" || group === "waiting";
  const percent = job.progressKind === "bytes" ? Math.round(job.progress * 100) : null;
  return (
    <article className={`task-row ${group} lane-${job.lane}`}>
      <span className={`cell-thumb kind kind-${job.lane}`}>{laneIcon(job.lane)}</span>
      <button type="button" className="cell-name" onClick={() => onOpen(job)} aria-label={`查看 ${job.title} 详情`}>
        <strong>{job.title}</strong>
        <span>{job.error || job.pause_reason || job.message || job.time}</span>
      </button>
      <span className={`cell-status ${group}`}>
        <span className={`chip ${group}`}>{icon}{job.statusLabel}</span>
        {running && (percent === null
          ? <i className="cell-bar indeterminate" role="progressbar" aria-label={`${job.title}，百分比未知`}><b/></i>
          : <i className="cell-bar" role="progressbar" aria-label={job.title} aria-valuenow={percent} aria-valuemin={0} aria-valuemax={100}><b style={{ width: `${percent}%` }}/></i>)}
        {running && percent !== null && <em className="cell-percent">{percent}%</em>}
      </span>
      <span className="cell-target"><Film/><span>{job.video || "—"}</span></span>
      <span className="cell-time">{job.time || "—"}</span>
      <span className="cell-size">{job.attempts > 1 ? `${job.attempts} 次` : "—"}</span>
      <span className="cell-actions">
        {group === "failed" && <button type="button" className="primary" onClick={() => onOpen(job)}><RefreshCw/>重试</button>}
        <IconButton label={`${job.title} 的更多操作`}><MoreHorizontal/></IconButton>
      </span>
    </article>
  );
}

const jobColumns = [
  { label: "名称", className: "cell-name" },
  { label: "状态", className: "cell-status" },
  { label: "关联影片", className: "cell-target" },
  { label: "最近更新", className: "cell-time" },
  { label: "尝试", className: "cell-size" },
  { label: "操作", className: "cell-actions" }
];

function TasksPage({ onBack, demoState, showBackend }) {
  const [lane, setLane] = useState("all");
  const [segment, setSegment] = useState("moving");
  const [page, setPage] = useState(1);
  const [detail, setDetail] = useState(null);
  const [gapsOpen, setGapsOpen] = useState(false);

  // 只在自己的两条通道上取数：列表、计数、重试全部失败、分页总数同源
  const ownedJobs = jobTasks.filter(job => OWNED_LANES.includes(job.lane));
  const laneJobs = ownedJobs.filter(job => lane === "all" || job.lane === lane);
  const matches = job => segment === "moving" ? movingGroups.includes(jobGroupOf(job)) : jobGroupOf(job) === segment;
  // 与上传中心同一原则：计数派生自数据，列表不分栏，只按状态优先级排序
  const priority = { failed: 0, active: 1, waiting: 2, ended: 3 };
  const ordered = laneJobs.filter(matches).slice().sort((a, b) => priority[jobGroupOf(a)] - priority[jobGroupOf(b)]);
  const pageSize = jobSummary.pageSize;
  const pages = Math.max(1, Math.ceil(ordered.length / pageSize));
  const current = Math.min(page, pages);
  const jobs = ordered.slice((current - 1) * pageSize, current * pageSize);
  const retryableFailed = ownedJobs.filter(job => job.status === "failed").length;
  // 传输通道占用资源导致让行时，指出阻塞来源并链到上传中心（不复制传输任务）
  const blocking = laneSummary.filter(item => !OWNED_LANES.includes(item.lane) && (item.running > 0 || item.note));
  const laneCounts = laneSegments.reduce((accumulator, item) => ({
    ...accumulator,
    [item.key]: item.key === "all" ? ownedJobs.length : ownedJobs.filter(job => job.lane === item.key).length
  }), {});
  const statusCounts = jobSegments.reduce((accumulator, item) => ({
    ...accumulator,
    [item.key]: item.key === "moving" ? laneJobs.filter(job => movingGroups.includes(jobGroupOf(job))).length : laneJobs.filter(job => jobGroupOf(job) === item.key).length
  }), {});

  return (
    <main className="page task-center">
      <PageTitle
        title="任务中心"
        description="AI 识别与来源扫描各自单并发；前台访问优先，上传与下载的进度在上传中心。"
        back={onBack}
        action={<button className="primary"><RefreshCw/>重试全部失败 ({retryableFailed})</button>}
      />

      <div className="transfer-bar">
        <StateSegments label="任务通道" value={lane} onChange={item => { setLane(item); setSegment("moving"); setPage(1); }} items={laneSegments} counts={laneCounts}/>
        <StateSegments label="任务状态" value={segment} onChange={item => { setSegment(item); setPage(1); }} items={jobSegments} counts={statusCounts}/>
        <section className="lane-strip" aria-label="本页通道并发">
          {laneSummary.filter(item => OWNED_LANES.includes(item.lane)).map(item => (
            <article className={item.note ? "paused" : item.running ? "running" : "idle"} key={item.lane} title={item.note || undefined}>
              <strong>{item.label}</strong>
              <span>运行 {item.running} · 排队 {item.queued}</span>
              {item.note ? <b>让行</b> : <b className="quiet">并发 {item.limit}</b>}
            </article>
          ))}
        </section>
        {blocking.length > 0 && <div className="blocked-note" role="status">
          <ShieldCheck/>
          <span>{blocking.map(item => item.label).join("、")}正在占用系统资源，本页任务已让行</span>
          <button type="button" className="link-button" onClick={() => { location.hash = "#/uploads"; }}>在上传中心查看</button>
        </div>}
      </div>

      <div className="transfer-bar secondary">
        <label className="bar-field search"><Search/><input placeholder="任务名称、通道或错误" aria-label="搜索任务"/></label>
        <select className="bar-select" aria-label="排序方式" defaultValue="recent"><option value="recent">最新优先</option><option value="lane">按通道</option><option value="status">失败优先</option></select>
        <div className="bar-actions">
          {showBackend && <button className="secondary" onClick={() => setGapsOpen(true)}><Sparkles/>需后端支持</button>}
          <button className="secondary"><Pause/>暂停后台任务</button>
          <IconButton label="刷新任务" onClick={() => {}}><RefreshCw/></IconButton>
        </div>
        <span className="bar-note"><i className="live" aria-hidden="true"/>上次更新 2 秒前</span>
      </div>


      <DemoBoundary state={demoState} empty={<EmptyState icon={Activity} title="暂无后台任务" text="扫描媒体库或安装模型后，任务会出现在这里，并保留失败与让行记录；上传与下载的进度在上传中心。"/>}>
        {jobs.length === 0
          ? <div className="empty-state"><span><Filter/></span><h2>当前通道没有符合条件的任务</h2><p>换一个通道或状态看看。</p><button className="secondary" onClick={() => { setLane("all"); setSegment("moving"); }}>清除筛选</button></div>
          : <div className="data-table job-table">
            <TableHead columns={jobColumns} batchMode={false}/>
            <div className="transfer-list">{jobs.map(job => <TaskRow key={job.id} job={job} onOpen={setDetail}/>)}</div>
          </div>}
      </DemoBoundary>

      <nav className="transfer-pagination" aria-label="任务分页">
        <button className="secondary" disabled={current <= 1} onClick={() => setPage(current - 1)}>上一页</button>
        <span>第 {current} / {pages} 页<small>共 {ordered.length} 条 · 每页 {pageSize} 条</small></span>
        <button className="secondary" disabled={current >= pages} onClick={() => setPage(current + 1)}>下一页</button>
      </nav>

      {detail && <DetailSheet
        title={detail.title}
        chip={detail.statusLabel}
        group={jobGroupOf(detail)}
        error={detail.error}
        consequence={detail.consequence}
        notes={detail.video ? ["job_video"] : []}
        showBackend={showBackend}
        facts={[
          ["通道", laneSegments.find(item => item.key === detail.lane)?.label],
          ["状态", detail.statusLabel],
          ["最近更新", detail.time],
          ["尝试次数", detail.attempts > 1 ? `${detail.attempts} 次` : ""],
          ["推理设备", detail.device],
          ["关联影片", detail.video]
        ]}
        actions={<>
          {(detail.status === "queued" || detail.status === "running") && <button className="secondary"><X/>取消</button>}
          {detail.status === "failed" && <button className="primary"><RefreshCw/>重试</button>}
          <button className="secondary" disabled={!detail.video}><FolderOpen/>在文件库中定位</button>
        </>}
        onClose={() => setDetail(null)}
      />}
      {gapsOpen && <BackendGapPanel onClose={() => setGapsOpen(false)}/>}
    </main>
  );
}

function TagsPage({ onBack, demoState }) {
  return <main className="page"><PageTitle title="分类与标签" description="建立稳定的整理规则，AI 建议仍由你确认。" back={onBack} action={<button className="primary"><Plus/>新建分组</button>} /><DemoBoundary state={demoState}><div className="tag-layout"><section className="tag-groups">{tagGroups.map(group=><article key={group.name}><header><div><h2>{group.name}</h2><p>{group.selection} · {group.tags.length} 个标签</p></div><IconButton label="编辑分组"><Pencil/></IconButton></header><div>{group.tags.map(([tag,count])=><button key={tag}><span>{tag}</span><small>{count} 部</small><ChevronRight/></button>)}</div></article>)}</section><aside className="suggestion-panel"><span><Sparkles/></span><h2>7 条 AI 标签建议</h2><p>根据画面与 OCR 内容生成，应用前需要管理员确认。</p><button className="primary">查看建议</button></aside></div></DemoBoundary></main>;
}

function PeoplePage({ onBack, demoState }) {
  return <main className="page"><PageTitle title="演员与人物" description="在本地识别人脸，并与影片演员信息关联。" back={onBack} /><div className="people-toolbar"><div className="search-small"><Search/><input aria-label="搜索人物" placeholder="搜索人物"/></div><button className="secondary"><Filter/>只看待确认</button></div><DemoBoundary state={demoState}><div className="people-grid">{people.map(person=><button key={person.id}><Scene scene={person.scene} label={person.name}/><span><strong>{person.name}</strong><small>{person.role} · 出现在 {person.count} 部影片</small></span><ChevronRight/></button>)}</div></DemoBoundary></main>;
}

function ProfilePage({ onBack, onPlay, demoState, theme, setTheme }) {
  const [tab,setTab]=useState("概览");
  const tabs=["概览","收藏","喜欢","观看记录","个人资料"];
  return <main className="page"><PageTitle title="个人中心" description="你的观看、收藏与偏好只保存在私有空间。" back={onBack}/><section className="profile-identity"><span className="avatar-large">南</span><div><h2>南熏</h2><p>ImageFind 管理员 · 本地账户</p></div><button className="secondary"><Pencil/>编辑资料</button></section><nav className="segmented profile-tabs">{tabs.map(x=><button className={tab===x?"active":""} key={x} onClick={()=>setTab(x)}>{x}</button>)}</nav><DemoBoundary state={demoState}>{tab==="概览"?<><div className="profile-stats">{[[Bookmark,"收藏",8],[ThumbsUp,"喜欢",12],[History,"观看记录",26],[Play,"继续观看",4]].map(([Icon,label,value])=><article key={label}><Icon/><span><strong>{value}</strong><small>{label}</small></span></article>)}</div><section className="media-section continue-section"><header><div><h2>继续观看</h2><p>从上次停下来的位置继续</p></div></header><div className="continue-grid">{videos.filter(v=>v.progress>0).map(v=><VideoCard key={v.id} video={v} columns={2} onPlay={onPlay}/>)}</div></section></>:tab==="个人资料"?<div className="settings-columns"><section className="setting-group"><header><div><h2>个人资料</h2><p>头像由昵称自动生成</p></div></header><label>昵称<input defaultValue="南熏"/></label><button className="primary">保存昵称</button></section><section className="setting-group"><header><div><h2>播放与隐私</h2><p>这些偏好仅对当前管理员生效</p></div></header><Preference label="自动播放下一部" description="当前影片结束后继续合集" defaultOn/><Preference label="默认遮罩封面" description="进入应用时保护私密封面"/><div className="theme-row"><span><strong>外观主题</strong><small>浅色、深色或跟随系统</small></span><select value={theme} onChange={e=>setTheme(e.target.value)}><option value="system">跟随系统</option><option value="light">浅色</option><option value="dark">深色</option></select></div></section></div>:<section className="media-section"><header><div><h2>我的{tab}</h2><p>支持单选与批量管理</p></div><button className="secondary">管理</button></header><div className="video-grid columns-2">{videos.slice(0,6).map(v=><VideoCard key={v.id} video={v} columns={2} onPlay={onPlay}/>)}</div></section>}</DemoBoundary></main>;
}

function Preference({label,description,defaultOn=false}) { const [on,setOn]=useState(defaultOn); return <button className="preference" role="switch" aria-checked={on} onClick={()=>setOn(!on)}><span><strong>{label}</strong><small>{description}</small></span><i className={on?"on":""}><b/></i></button>; }

function SettingsPage({ onBack, demoState }) {
  const [section,setSection]=useState("AI 与网络");
  const sections=["AI 与网络","存储","备份恢复","账户与 API","任务与偏好"];
  return <main className="page"><PageTitle title="设置" description="系统能力按任务分区，不需要一次理解所有选项。" back={onBack}/><div className="settings-layout"><nav>{sections.map((x,i)=><button className={section===x?"active":""} key={x} onClick={()=>setSection(x)}><span>{i+1}</span>{x}<ChevronRight/></button>)}</nav><DemoBoundary state={demoState}><section className="settings-content"><header><h2>{section}</h2><p>{section==="AI 与网络"?"管理模型、推理设备与下载网络。":"查看并调整当前分区的系统设置。"}</p></header>{section==="AI 与网络"?<><div className="setting-group model-group"><header><div><h3>AI 模型</h3><p>模型按组件独立安装，状态加载完成前显示占位。</p></div><span className="ready-status"><CheckCircle2/>3 个组件就绪</span></header>{[[Image,"画面语义","Intel GPU","3.72 GB"],[ListFilter,"OCR 文字","Intel GPU","15.4 MB"],[UsersRound,"人物识别","Intel GPU","3.7 MB"]].map(([Icon,name,device,size])=><div className="model-row" key={name}><span><Icon/></span><div><strong>{name}</strong><small>{size} · 运行环境已就绪</small></div><b><Zap/>{device}</b><button className="secondary">管理</button></div>)}</div><div className="setting-group"><header><div><h3>推理加速</h3><p>高负载时自动让出系统资源。</p></div></header><div className="device-card"><span><Gauge/></span><div><strong>Intel(R) UHD Graphics</strong><small>GPU 优先 · CPU 回退最多 2 个线程</small></div><span className="online"><i/>工作正常</span></div></div><details className="advanced"><summary>代理与下载地址<ChevronDown/></summary><p>低频网络配置默认折叠，避免干扰模型状态。</p></details></>:section==="存储"?<StorageSettings/>:section==="备份恢复"?<BackupSettings/>:<GenericSettings section={section}/>}</section></DemoBoundary></div></main>;
}

function StorageSettings(){return <><div className="storage-overview"><div><span>NAS 可用空间</span><strong>7.6 TB</strong><small>总容量 12.0 TB</small></div><i><b style={{width:"37%"}}/></i></div><div className="storage-list">{[["媒体数据库","428 MB"],["AI 索引","6.8 GB"],["模型与运行环境","7.1 GB"],["缩略图与预览","1.9 GB"],["上传临时文件","0 B"]].map(([x,v])=><div key={x}><span>{x}</span><strong>{v}</strong></div>)}</div></>}
function BackupSettings(){return <div className="settings-columns"><section className="setting-group"><header><div><h3>创建备份</h3><p>备份昵称、偏好、来源配置、合集和标签。</p></div></header><button className="primary"><ArrowDownToLine/>导出完整备份</button></section><section className="setting-group"><header><div><h3>恢复备份</h3><p>恢复前会检查版本与数据冲突。</p></div></header><button className="secondary"><Upload/>选择备份文件</button></section></div>}
function GenericSettings({section}){return <div className="setting-group"><header><div><h3>{section}</h3><p>原型展示该分区的稳定信息层级与表单样式。</p></div></header><Preference label="启用后台通知" description="任务完成或失败时提醒" defaultOn/><Preference label="允许移动网络播放" description="仅影响当前浏览器"/></div>}

function LegacyPlayerPage({ video, onBack, onToast }) {
  const [playing,setPlaying]=useState(false); const [position,setPosition]=useState(28); const [rate,setRate]=useState(1); const [controls,setControls]=useState(true); const [markers,setMarkers]=useState(false); const [directory,setDirectory]=useState(false); const [buffering,setBuffering]=useState(false);
  const hideTimer=useRef();
  const reveal=()=>{setControls(true);clearTimeout(hideTimer.current);hideTimer.current=setTimeout(()=>playing&&setControls(false),4200)};
  useEffect(()=>()=>clearTimeout(hideTimer.current),[]);
  const toggle=()=>{setPlaying(x=>!x);reveal()};
  return <main className="player-page"><section className={`player-stage ${controls?"controls-visible":"controls-hidden"}`} onPointerMove={reveal} onClick={e=>{if(e.target===e.currentTarget){controls?setControls(false):reveal()}}}><Scene scene={video.scene} label={video.title} wide/><div className="player-shade"/><header><IconButton label="返回" onClick={onBack}><ArrowLeft/></IconButton><strong>{video.title}</strong><span/><IconButton label="合集目录" className={directory?"active":""} onClick={()=>{setDirectory(!directory);setMarkers(false)}}><List/></IconButton></header><div className="player-center">{buffering?<div className="buffering"><RefreshCw/><strong>正在缓冲 64%</strong><small>已加载至视频的 64%</small></div>:<><button onClick={()=>{setPosition(Math.max(0,position-8));onToast("已快退 10 秒")}}><SkipBack/></button><button className="main-play" onClick={toggle}>{playing?<Pause fill="currentColor"/>:<Play fill="currentColor"/>}</button><button onClick={()=>{setPosition(Math.min(100,position+8));onToast("已快进 10 秒")}}><SkipForward/></button></>}</div><footer><div className="timeline"><i className="buffered" style={{width:"64%"}}/><i className="played" style={{width:`${position}%`}}/><input type="range" aria-label="播放进度" min="0" max="100" value={position} onChange={e=>setPosition(Number(e.target.value))}/>{[18,43,72].map(x=><button aria-label={`跳转到时间点 ${x}`} style={{left:`${x}%`}} key={x} onClick={()=>setPosition(x)}/>)}</div><div className="player-controls-row"><IconButton label={playing?"暂停":"播放"} onClick={toggle}>{playing?<Pause fill="currentColor"/>:<Play fill="currentColor"/>}</IconButton><span>08:24 / {video.duration}</span><IconButton label="音量"><Volume2/></IconButton><span className="spacer"/><button className={markers?"active":""} onClick={()=>{setMarkers(!markers);setDirectory(false)}}><Clock3/>时间点</button><button onClick={()=>setRate(rate===2?1:rate+.5)}>{rate}×</button><IconButton label="模拟缓冲" onClick={()=>{setBuffering(!buffering);reveal()}}><Wifi/></IconButton><IconButton label="全屏"><Maximize/></IconButton></div></footer>{markers&&<section className="player-drawer"><header><div><h2>视频时间点</h2><p>点击标记直接跳转</p></div><IconButton label="关闭" onClick={()=>setMarkers(false)}><X/></IconButton></header><button className="add-marker"><Plus/>标记当前位置 08:24</button>{[[18,"出发前的港口"],[43,"沿海公路日落"],[72,"抵达蓝湾码头"]].map(([at,title])=><button key={at} onClick={()=>setPosition(at)}><span>{String(Math.round(at/100*18)).padStart(2,"0")}:24</span><strong>{title}</strong><ChevronRight/></button>)}</section>}{directory&&<section className="player-drawer directory"><header><div><h2>{video.collection}</h2><p>合集目录</p></div><IconButton label="关闭" onClick={()=>setDirectory(false)}><X/></IconButton></header>{videos.filter(v=>v.collection===video.collection).map((item,i)=><button key={item.id}><span>{i+1}</span><Scene scene={item.scene} label={item.title}/><strong>{item.title}</strong><small>{item.duration}</small></button>)}</section>}</section><div className="player-details"><div className="player-title-row"><div><h1>{video.title}</h1><p>{video.year} · {video.quality} · {video.collection}</p></div><div><button><ThumbsUp/>喜欢</button><button><Bookmark/>收藏</button><button><Download/>下载</button><button><Boxes/>加入合集</button></div></div><section className="video-info"><p>{video.description}</p><div>{video.tags.map(x=><span key={x}>{x}</span>)}</div></section><section className="in-video-search"><header><span><Sparkles/></span><div><h2>在当前视频中搜索</h2><p>输入一句话，直接跳到相关画面或文字</p></div></header><div><Search/><input defaultValue="海边日落"/><button className="primary">搜索</button></div></section></div></main>;
}

function PlayerPage({ video, onBack, onToast }) {
  const [playing, setPlaying] = useState(false);
  const [position, setPosition] = useState(28);
  const [rate, setRate] = useState(1);
  const [controls, setControls] = useState(true);
  const [panel, setPanel] = useState(null);
  const [buffering, setBuffering] = useState(false);
  const [muted, setMuted] = useState(false);
  const [fullscreen, setFullscreen] = useState(false);
  const [liked, setLiked] = useState(false);
  const [saved, setSaved] = useState(false);
  const stageRef = useRef(null);
  const panelRef = useRef(null);
  const hideTimer = useRef(null);
  const markers = [
    { at: 18, time: "03:24", title: "出发前的港口" },
    { at: 43, time: "08:24", title: "沿海公路日落" },
    { at: 72, time: "13:24", title: "抵达蓝湾码头" }
  ];
  const rates = [1, 1.25, 1.5, 2];

  const clearAutoHide = () => clearTimeout(hideTimer.current);
  const reveal = (autoHide = playing) => {
    setControls(true);
    clearAutoHide();
    if (autoHide && !panel) hideTimer.current = setTimeout(() => setControls(false), 3600);
  };
  const togglePlayback = () => {
    const next = !playing;
    setPlaying(next);
    reveal(next);
  };
  const skip = seconds => {
    setPosition(value => Math.max(0, Math.min(100, value + seconds / 1.12)));
    onToast(seconds > 0 ? "已快进 10 秒" : "已快退 10 秒");
    reveal();
  };
  const togglePanel = next => {
    setPanel(current => current === next ? null : next);
    setControls(true);
    clearAutoHide();
  };
  const toggleFullscreen = async () => {
    try {
      const active = document.fullscreenElement || document.webkitFullscreenElement;
      if (active) {
        const exit = document.exitFullscreen || document.webkitExitFullscreen;
        await exit?.call(document);
      } else {
        const request = stageRef.current?.requestFullscreen || stageRef.current?.webkitRequestFullscreen;
        await request?.call(stageRef.current);
      }
    } catch {
      onToast("当前浏览器不支持页面全屏");
    }
    reveal();
  };

  useEffect(() => () => clearAutoHide(), []);
  useEffect(() => {
    const sync = () => setFullscreen(Boolean(document.fullscreenElement || document.webkitFullscreenElement));
    document.addEventListener("fullscreenchange", sync);
    document.addEventListener("webkitfullscreenchange", sync);
    return () => {
      document.removeEventListener("fullscreenchange", sync);
      document.removeEventListener("webkitfullscreenchange", sync);
    };
  }, []);
  useEffect(() => {
    document.body.classList.toggle("player-panel-open", Boolean(panel));
    if (panel) requestAnimationFrame(() => panelRef.current?.focus());
    const close = event => event.key === "Escape" && setPanel(null);
    addEventListener("keydown", close);
    return () => {
      document.body.classList.remove("player-panel-open");
      removeEventListener("keydown", close);
    };
  }, [panel]);

  return (
    <main className="player-page">
      <div className="player-layout">
      <section
        ref={stageRef}
        className={`player-stage player-stage-v2 ${controls ? "controls-visible" : "controls-hidden"} ${panel ? "panel-open" : ""}`}
        onPointerMove={() => reveal()}
        onPointerLeave={() => playing && !panel && setControls(false)}
      >
        <Scene scene={video.scene} label={video.title} wide />
        <div className="player-shade" />
        <button
          className="player-tap-surface"
          aria-label={controls ? "隐藏播放控件" : "显示播放控件"}
          onClick={() => controls ? (clearAutoHide(), setControls(false)) : reveal()}
        />

        <header className="player-topbar">
          <IconButton label="返回" onClick={onBack}><ArrowLeft /></IconButton>
          <div><strong>{video.title}</strong><small>{video.collection} · {video.quality}</small></div>
          <span />
          <IconButton label="合集目录" className={`directory-toggle ${panel === "directory" ? "active" : ""}`} onClick={() => togglePanel("directory")}><List /></IconButton>
        </header>

        <div className="player-center">
          {buffering ? (
            <div className="buffering" role="status"><RefreshCw /><strong>正在缓冲 64%</strong><small>已加载至视频的 64%</small></div>
          ) : (
            <>
              <button aria-label="快退 10 秒" onClick={() => skip(-10)}><SkipBack /></button>
              <button className="main-play" aria-label={playing ? "暂停" : "播放"} onClick={togglePlayback}>{playing ? <Pause fill="currentColor" /> : <Play fill="currentColor" />}</button>
              <button aria-label="快进 10 秒" onClick={() => skip(10)}><SkipForward /></button>
            </>
          )}
        </div>

        <footer className="player-bottombar">
          <div className="timeline">
            <i className="track" />
            <i className="buffered" style={{ width: "64%" }} />
            <i className="played" style={{ width: `${position}%` }} />
            <input type="range" aria-label="播放进度" min="0" max="100" value={position} onChange={event => { setPosition(Number(event.target.value)); reveal(); }} />
            {markers.map(marker => <button aria-label={`跳转到时间点 ${marker.time} ${marker.title}`} style={{ left: `${marker.at}%` }} key={marker.at} onClick={() => { setPosition(marker.at); reveal(); }} />)}
          </div>
          <div className="player-controls-row">
            <IconButton label={playing ? "暂停" : "播放"} onClick={togglePlayback}>{playing ? <Pause fill="currentColor" /> : <Play fill="currentColor" />}</IconButton>
            <span className="player-time">08:24 <i>/</i> {video.duration}</span>
            <span className="spacer" />
            <button className={panel === "markers" ? "active marker-control" : "marker-control"} aria-label="时间点" onClick={() => togglePanel("markers")}><Clock3 /><span>时间点</span></button>
            <button className="rate-control" onClick={() => setRate(rates[(rates.indexOf(rate) + 1) % rates.length])}>{rate}×</button>
            <IconButton label={muted ? "取消静音" : "静音"} className="volume-control" onClick={() => { setMuted(value => !value); reveal(); }}>{muted ? <VolumeX /> : <Volume2 />}</IconButton>
            <IconButton label={buffering ? "结束缓冲演示" : "模拟缓冲"} className="buffer-control" onClick={() => { setBuffering(value => !value); reveal(false); }}><Wifi /></IconButton>
            <IconButton label={fullscreen ? "退出全屏" : "全屏"} onClick={toggleFullscreen}>{fullscreen ? <Minimize /> : <Maximize />}</IconButton>
          </div>
        </footer>

        {panel && <button className="player-panel-scrim" aria-label="关闭播放器面板" onClick={() => setPanel(null)} />}
        {panel === "markers" && (
          <section ref={panelRef} tabIndex="-1" className="player-drawer" role="dialog" aria-modal="true" aria-label="视频时间点">
            <i className="panel-handle" />
            <header><div><h2>视频时间点</h2><p>点击标记直接跳转</p></div><IconButton label="关闭" onClick={() => setPanel(null)}><X /></IconButton></header>
            <button className="add-marker" onClick={() => onToast("已标记当前位置 08:24")}><Plus />标记当前位置 08:24</button>
            {markers.map(marker => <button key={marker.at} onClick={() => { setPosition(marker.at); setPanel(null); reveal(); }}><span>{marker.time}</span><strong>{marker.title}</strong><ChevronRight /></button>)}
          </section>
        )}
        {panel === "directory" && (
          <section ref={panelRef} tabIndex="-1" className="player-drawer directory" role="dialog" aria-modal="true" aria-label="合集目录">
            <i className="panel-handle" />
            <header><div><h2>{video.collection}</h2><p>合集目录 · 当前播放第 1 部</p></div><IconButton label="关闭" onClick={() => setPanel(null)}><X /></IconButton></header>
            {videos.filter(item => item.collection === video.collection).map((item, index) => <button className={item.id === video.id ? "active" : ""} key={item.id} onClick={() => { onToast(`已切换到《${item.title}》`); setPanel(null); }}><span>{index + 1}</span><Scene scene={item.scene} label={item.title} /><strong>{item.title}</strong><small>{item.duration}</small></button>)}
          </section>
        )}
      </section>

      <aside className="player-side-panel" aria-label="合集选集">
        <header><div><h2>{video.collection}</h2><p>合集选集 · {videos.filter(item => item.collection === video.collection).length} 部</p></div><span>自动连播</span></header>
        <div className="player-queue">
          {videos.filter(item => item.collection === video.collection).map((item, index) => (
            <button className={item.id === video.id ? "active" : ""} key={item.id} onClick={() => onToast(item.id === video.id ? "正在播放当前视频" : `已切换到《${item.title}》`)}>
              <span>{index + 1}</span><Scene scene={item.scene} label={item.title} /><div><strong>{item.title}</strong><small>{item.duration} · {item.quality}</small></div>
            </button>
          ))}
        </div>
        <section className="player-recommendations">
          <div className="player-recommendations-title"><h3>接下来播放</h3><span>相关推荐</span></div>
          <div className="player-recommendations-list">
            {videos.filter(item => item.collection !== video.collection).slice(0, 8).map(item => (
              <button key={item.id} onClick={() => onToast(`已切换到《${item.title}》`)}>
                <Scene scene={item.scene} label={item.title} /><div><strong>{item.title}</strong><small>{item.duration} · {item.collection}</small></div>
              </button>
            ))}
          </div>
        </section>
      </aside>

      <div className="player-details">
        <div className="player-title-row">
          <div><h1>{video.title}</h1><p>{video.year} · {video.quality} · {video.collection}</p></div>
          <div>
            <button className={liked ? "active" : ""} aria-pressed={liked} onClick={() => { setLiked(value => !value); onToast(liked ? "已取消喜欢" : "已添加到喜欢"); }}><ThumbsUp />喜欢</button>
            <button className={saved ? "active" : ""} aria-pressed={saved} onClick={() => { setSaved(value => !value); onToast(saved ? "已取消收藏" : "已添加到收藏"); }}><Bookmark />收藏</button>
            <button onClick={() => onToast("已开始浏览器下载")}><Download />下载</button>
            <button onClick={() => onToast(`已加入合集“${video.collection}”`)}><Boxes />加入合集</button>
          </div>
        </div>
        <section className="video-info"><p>{video.description}</p><div>{video.tags.map(tag => <span key={tag}>{tag}</span>)}</div></section>
        <section className="in-video-search"><header><span><Sparkles /></span><div><h2>在当前视频中搜索</h2><p>输入一句话，直接跳到相关画面或文字</p></div></header><div><Search /><input defaultValue="海边日落" /><button className="primary" onClick={() => onToast("找到 3 个相关时间片段")}>搜索</button></div></section>
      </div>
      </div>
    </main>
  );
}

function UploadSheet({ onClose, onToast }) {
  const [step,setStep]=useState(1); const [title,setTitle]=useState("");
  return <div className="overlay" onMouseDown={e=>e.target===e.currentTarget&&onClose()}><section className="sheet upload-sheet" role="dialog" aria-modal="true" aria-label="上传影片"><header><div><h2>上传影片</h2><p>关闭窗口后仍会在后台继续</p></div><IconButton label="关闭" onClick={onClose}><X/></IconButton></header>{step===1?<><button className="drop-zone" onClick={()=>setStep(2)}><span><Upload/></span><strong>选择影片或拖放到这里</strong><small>支持多文件、大文件与断点续传</small></button><div className="upload-options"><label>本次标题（可选）<input value={title} onChange={e=>setTitle(e.target.value)} placeholder="多个文件时将分别使用文件名"/></label><label>加入合集<select><option>不加入合集</option><option>沿海公路日记</option><option>城市切片</option></select></label><label>分类<select><option>不指定分类</option><option>旅行</option><option>生活</option></select></label></div><footer><button className="secondary" onClick={onClose}>取消</button><button className="primary" onClick={()=>setStep(2)}>选择演示文件</button></footer></>:<><div className="selected-upload"><span><Film/></span><div><strong>{title||"海岛航拍-新素材.mp4"}</strong><small>2.8 GB · 将加入“沿海公路日记”</small></div><CheckCircle2/></div><div className="progress large"><i style={{width:"36%"}}/></div><p className="uploading-copy">正在上传至 ImageFind · 1.0 GB / 2.8 GB</p><footer><button className="secondary" onClick={()=>{onToast("已转入后台上传");onClose()}}>关闭并在后台继续</button><button className="primary" onClick={()=>setStep(1)}>继续添加</button></footer></>}</section></div>;
}

function MoreSheet({ onClose, onNavigate }) {
  return <div className="overlay mobile-only" onMouseDown={e=>e.target===e.currentTarget&&onClose()}><section className="sheet more-sheet" role="dialog" aria-modal="true" aria-label="更多页面"><i className="handle"/><header><h2>更多</h2><IconButton label="关闭" onClick={onClose}><X/></IconButton></header><div className="more-grid">{morePages.map(page=>{const [label,Icon]=pageMeta[page];return <button key={page} onClick={()=>{onNavigate(page);onClose()}}><span><Icon/></span><strong>{label}</strong>{page==="uploads"&&<b>1</b>}</button>})}</div><button className="logout"><ArrowLeft/>退出当前账户</button></section></div>;
}

function PrototypePanel({ open, setOpen, demoState, setDemoState, theme, setTheme, page, onNavigate, showBackend, setShowBackend }) {
  return <aside className={`prototype-panel ${open?"open":""}`}><button className="prototype-toggle" onClick={()=>setOpen(!open)} aria-expanded={open}><MonitorCog/>{open?"收起原型控制器":"原型"}</button>{open&&<div><header><strong>原型控制器</strong><small>不会出现在正式产品中</small></header><label>页面<select value={page==="player"?"home":page} onChange={e=>onNavigate(e.target.value)}>{Object.entries(pageMeta).map(([key,[label]])=><option value={key} key={key}>{label}</option>)}</select></label><label>数据状态<select value={demoState} onChange={e=>setDemoState(e.target.value)}><option value="normal">正常</option><option value="loading">加载中</option><option value="empty">空状态</option><option value="error">加载失败</option></select></label><label>主题<select value={theme} onChange={e=>setTheme(e.target.value)}><option value="system">跟随系统</option><option value="light">浅色</option><option value="dark">深色</option></select></label><label className="prototype-switch"><input type="checkbox" checked={showBackend} onChange={e=>setShowBackend(e.target.checked)}/><span>显示「需后端支持」标注</span></label></div>}</aside>;
}

function App() {
  const initial=routeFromHash();
  const [route,setRoute]=useState(initial); const [columns,setColumns]=useState(2); const [mobileMore,setMobileMore]=useState(false); const [uploadOpen,setUploadOpen]=useState(false); const [prototypeOpen,setPrototypeOpen]=useState(false); const [demoState,setDemoState]=useState("normal"); const [toast,setToast]=useState(""); const [theme,setTheme]=useState("system"); const [masked,setMasked]=useState(false); const [showBackend,setShowBackend]=useState(false);
  const showPrototypeTools = new URLSearchParams(location.search).has("prototype");
  const currentVideo=useMemo(()=>videos.find(v=>v.id===route.id)||videos[0],[route.id]);
  const showToast=message=>{setToast(message);clearTimeout(showToast.timer);showToast.timer=setTimeout(()=>setToast(""),2400)};
  const navigate=(page,id)=>{location.hash=`#/${page}${id?`/${id}`:""}`};
  const play=(video)=>navigate("player",video?.id||videos[0].id);
  useEffect(()=>{const fn=()=>{setRoute(routeFromHash());setMobileMore(false);window.scrollTo({top:0,behavior:"instant"})};addEventListener("hashchange",fn);return()=>removeEventListener("hashchange",fn)},[]);
  useEffect(()=>{const dark=theme==="dark"||(theme==="system"&&matchMedia("(prefers-color-scheme: dark)").matches);document.documentElement.dataset.theme=dark?"dark":"light";document.querySelector('meta[name="theme-color"]')?.setAttribute("content",dark?"#0b0f16":"#f4f6fa")},[theme]);
  useEffect(()=>{document.body.classList.toggle("sheet-open",mobileMore||uploadOpen);return()=>document.body.classList.remove("sheet-open")},[mobileMore,uploadOpen]);
  useEffect(()=>{const key=e=>{if(e.key==="Escape"){setMobileMore(false);setUploadOpen(false);setPrototypeOpen(false)}if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==="k"){e.preventDefault();navigate("search")}};addEventListener("keydown",key);return()=>removeEventListener("keydown",key)},[]);
  useEffect(()=>{const keyboard=e=>{if(e.key==="Tab"||e.key.startsWith("Arrow"))document.documentElement.dataset.input="keyboard"};const pointer=()=>{document.documentElement.dataset.input="pointer"};addEventListener("keydown",keyboard,true);addEventListener("pointerdown",pointer,true);return()=>{removeEventListener("keydown",keyboard,true);removeEventListener("pointerdown",pointer,true)}},[]);
  useEffect(()=>{const animate=e=>{const button=e.target instanceof Element?e.target.closest("button"):null;if(!button||button.disabled||button.matches(".player-tap-surface,.player-panel-scrim"))return;button.classList.remove("tap-animate");requestAnimationFrame(()=>{button.classList.add("tap-animate");button.addEventListener("animationend",()=>button.classList.remove("tap-animate"),{once:true})})};addEventListener("click",animate,true);return()=>removeEventListener("click",animate,true)},[]);
  const secondary=morePages.includes(route.page);
  const back=()=>history.length>1?history.back():navigate("home");
  let content;
  if(route.page==="home")content=<HomePage onNavigate={navigate} onPlay={play} columns={columns} setColumns={setColumns} demoState={demoState}/>;
  else if(route.page==="search")content=<SearchPage onPlay={play} demoState={demoState} onBack={back}/>;
  else if(route.page==="library")content=<LibraryPage onBack={back} demoState={demoState}/>;
  else if(route.page==="collections")content=<CollectionsPage onBack={back} onPlay={play} demoState={demoState}/>;
  else if(route.page==="uploads")content=<UploadsPage onBack={back} onUpload={()=>setUploadOpen(true)} onPlay={play} demoState={demoState} showBackend={showBackend}/>;
  else if(route.page==="tasks")content=<TasksPage onBack={back} demoState={demoState} showBackend={showBackend}/>;
  else if(route.page==="tags")content=<TagsPage onBack={back} demoState={demoState}/>;
  else if(route.page==="people")content=<PeoplePage onBack={back} demoState={demoState}/>;
  else if(route.page==="profile")content=<ProfilePage onBack={back} onPlay={play} demoState={demoState} theme={theme} setTheme={setTheme}/>;
  else if(route.page==="settings")content=<SettingsPage onBack={back} demoState={demoState}/>;
  else content=<PlayerPage video={currentVideo} onBack={back} onToast={showToast}/>;
  return <div className={`app-shell page-${route.page} ${secondary?"secondary-page":""} ${masked?"covers-masked":""}`}>
    <header className="topbar"><button className="brand" onClick={()=>navigate("home")} aria-label="返回首页"><span className="brand-mark"><Film/></span><strong>ImageFind</strong><small>LOCAL</small></button><button className="top-search" onClick={()=>navigate("search")}><Search/><span>搜索画面、文字、人物或字幕</span><kbd>⌘ K</kbd></button><div className="top-actions"><IconButton label={masked?"显示封面":"遮罩封面"} onClick={()=>setMasked(!masked)}>{masked?<EyeOff/>:<Eye/>}</IconButton><IconButton label="通知"><Bell/></IconButton><button className="avatar" onClick={()=>navigate("profile")}>南</button></div></header>
    <aside className="sidebar">{desktopGroups.map(group=><nav key={group.label}><p>{group.label}</p>{group.pages.map(page=>{const [label,Icon]=pageMeta[page];return <button className={route.page===page?"active":""} aria-current={route.page===page?"page":undefined} key={page} onClick={()=>navigate(page)}><Icon/><span>{label}</span>{page==="uploads"&&<b>1</b>}</button>})}</nav>)}<footer><button onClick={()=>navigate("settings")} className={route.page==="settings"?"active":""}><Settings/><span>设置</span></button><div><i/><span>本地 AI 正常</span></div></footer></aside>
    <div className="app-content">{content}</div>
    {route.page!=="player"&&<nav className="bottom-nav" aria-label="主导航"><button className={route.page==="home"?"active":""} onClick={()=>navigate("home")}><Home/><span>首页</span></button><button className={route.page==="search"?"active":""} onClick={()=>navigate("search")}><Search/><span>搜索</span></button><button className="upload-fab" onClick={()=>setUploadOpen(true)}><span><Plus/></span><b>上传</b></button><button className={route.page==="profile"?"active":""} onClick={()=>navigate("profile")}><CircleUserRound/><span>个人中心</span></button><button className={morePages.includes(route.page)?"active":""} onClick={()=>setMobileMore(true)}><Menu/><span>更多</span></button></nav>}
    {uploadOpen&&<UploadSheet onClose={()=>setUploadOpen(false)} onToast={showToast}/>} {mobileMore&&<MoreSheet onClose={()=>setMobileMore(false)} onNavigate={navigate}/>} {showPrototypeTools&&<PrototypePanel open={prototypeOpen} setOpen={setPrototypeOpen} demoState={demoState} setDemoState={setDemoState} theme={theme} setTheme={setTheme} page={route.page} onNavigate={navigate} showBackend={showBackend} setShowBackend={setShowBackend}/>} {toast&&<div className="toast" role="status"><CheckCircle2/>{toast}</div>}
  </div>;
}

createRoot(document.getElementById("root")).render(<App/>);
