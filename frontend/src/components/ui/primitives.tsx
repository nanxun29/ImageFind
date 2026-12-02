/*
 * 共享 UI 原语（与业务无关）。
 *
 * 这些组件从 App.tsx 原样抽出，class 名、ARIA 语义、可访问名称与交互行为均未改动，
 * 因此既有样式与测试契约继续成立。后续按页迁移时，新页面直接复用这里，
 * 不再在页面里内联重复的状态与开关实现。
 */
import { useState, type ReactNode } from "react";
import { AlertCircle, RefreshCw } from "./Icons";
import type { LoadStatus, ThemePreference } from "../../types/models";

/** 骨架屏：用于行式列表的加载占位。 */
export function SkeletonRows({ count = 3, label = "正在读取…" }: { count?: number; label?: string }) {
  return <div className="skeleton-rows" role="status" aria-live="polite" aria-label={label}>{Array.from({ length: count }).map((_, index) => <span className="skeleton-row" key={index}><i /><i /></span>)}<small className="sr-only">{label}</small></div>;
}

/** 加载提示：紧凑模式用于侧栏与弹层内部。 */
export function AsyncNotice({ label = "正在加载数据…", compact = false }: { label?: string; compact?: boolean }) {
  return <div className={`async-notice ${compact ? "compact" : ""}`} role="status" aria-live="polite"><RefreshCw className="spin" /><span>{label}</span><i /><i /><i /></div>;
}

/**
 * 异步边界：把一个资源的加载中／加载失败／刷新中状态统一成同一套呈现。
 * 资源就绪后保留 children，后台刷新不插入加载横幅；刷新失败显示可重试提示。
 */
export function AsyncBoundary({ status, label, onRetry, children }: { status: LoadStatus; label: string; onRetry: () => void; children: ReactNode }) {
  const [resolved, setResolved] = useState(status.phase === "ready");
  if (status.phase === "ready" && !resolved) setResolved(true);
  if (!resolved && (status.phase === "idle" || status.phase === "loading")) return <div className="page async-page"><AsyncNotice label={`正在加载${label}…`} /></div>;
  if (!resolved && status.phase === "error") return <div className="page async-page"><div className="empty async-error"><AlertCircle /><h3>{label}加载失败</h3><p>{status.error || "暂时无法读取数据，请稍后重试。"}</p><button className="secondary" onClick={onRetry}><RefreshCw />重新加载</button></div></div>;
  return <>{status.error && <div className={`async-update ${status.error ? "failed" : ""}`} role="status">{status.error ? <AlertCircle /> : <RefreshCw className="spin" />}<span>{status.error ? `${label}更新失败：${status.error}` : `正在更新${label}…`}</span>{status.error && <button onClick={onRetry}>重试</button>}</div>}{children}</>;
}

/** 开关偏好项：保留 role=switch 语义与"开／关"文字状态。 */
export function PreferenceSwitch({ title, description, checked, onChange, disabled = false }: { title: string; description: string; checked: boolean; onChange: (value: boolean) => void; disabled?: boolean }) {
  return <div className={`preference-item ${disabled ? "disabled" : ""}`}><span><strong>{title}</strong>{description && <small>{description}</small>}</span><button type="button" role="switch" aria-checked={checked} aria-label={title} disabled={disabled} className={`preference-switch ${checked ? "on" : ""}`} onClick={() => onChange(!checked)}><i /><b>{checked ? "开" : "关"}</b></button></div>;
}

/** 主题选择：浅色、深色、跟随系统。
 *
 * 原型（app.js L118）里这是一个三列网格，每格是一张**缩略预览卡**：上面是
 * `.theme-preview`（浅色 / 深色 / 左右分半的跟随系统），下面一行主题名，
 * 选中项用品牌色描边。这里保留 role=radiogroup / radio 的语义与可访问名，
 * 只把视觉换成原型那套预览卡。 */
export function ThemeSelector({ value, onChange }: { value: ThemePreference; onChange: (value: ThemePreference) => void }) {
  const options: Array<[ThemePreference, string]> = [["light", "浅色"], ["dark", "深色"], ["system", "跟随系统"]];
  return <div className="theme-preference"><span><strong>外观主题</strong></span><div className="theme-options" role="radiogroup" aria-label="外观主题">{options.map(([key, label]) => <button type="button" role="radio" aria-checked={value === key} className={`theme-option ${value === key ? "active" : ""}`} key={key} onClick={() => onChange(key)}><span className={`theme-preview ${key}`} aria-hidden="true" /><span>{label}</span></button>)}</div></div>;
}

/** 导航角标：只表达"有多少条坏了"，数量上限显示为 99+。 */
export function NavCountBadge({ count, subject }: { count: number; subject: string }) {
  if (!count) return null;
  return <b className="nav-count-badge" aria-label={`${subject} ${count} 条`} title={`${subject} ${count} 条`}>{count > 99 ? "99+" : count}</b>;
}
