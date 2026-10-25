import { useCallback, useEffect, useState } from "react";
import {DuplicateSuggestionsPanel,type DuplicatePanelProps} from './DuplicateSuggestionsPanel';
import { api } from "../api";

type Migration = { status: string; progress: number; error?: string; target: string; categories: string[]; cleaned?: boolean };
type Locations = { target_root: string; categories: Array<{ id: string; label: string; path: string; bytes: number; available_bytes: number; error?: string }>; migration?: Migration };
type HashStatus = { total: number; verified: number; paused: boolean; job?: { status: string; message?: string; error?: string } };
const size = (bytes: number) => `${(bytes / 1024**3).toFixed(2)} GB`;

export function StorageLocationsPanel(props:DuplicatePanelProps) {
  const [value, setValue] = useState<Locations>();
  const [hashes, setHashes] = useState<HashStatus>();
  const [target, setTarget] = useState("");
  const [selected, setSelected] = useState<string[]>([]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const load = useCallback(async () => {
    try {
      const data = await api<Locations>("/storage/locations");
      if(!data || !Array.isArray(data.categories))throw new Error("无法读取存储位置，请更新服务器或重试");
      setError("");
      setValue(data);
      setTarget(current => current || data.target_root);
      if (!["waiting","copying"].includes(data.migration?.status || "")) {
        setHashes(await api<HashStatus>("/storage/content-hashes"));
      }
    } catch (reason) { setError((reason as Error).message); }
  }, []);
  useEffect(() => { void load(); const timer = setInterval(() => void load(), 5000); return () => clearInterval(timer); }, [load]);
  async function perform(path: string, body = {}) {
    setBusy(true); setError(""); setNotice("");
    try { await api(path, { method: "POST", body: JSON.stringify(body) }); await load(); }
    catch (reason) { setError((reason as Error).message); }
    finally { setBusy(false); }
  }
  const migration = value?.migration;
  const running = ["waiting","copying"].includes(migration?.status || "");
  return <section className="storage-locations" aria-label="程序数据存储位置">
    <h3>程序数据存储位置</h3>
    <p className="muted">填写服务器 / NAS 上的目录，勾选需要迁移的数据。未勾选的分类继续使用原位置。</p>
    <label>统一目标目录<input value={target} onChange={event => setTarget(event.target.value)} placeholder="例如 /vol2/ImageFindData" disabled={busy || running}/></label>
    <fieldset disabled={busy || running}><legend>选择迁移分类</legend>
      {value?.categories.map(category => <label className="storage-location-row" key={category.id}>
        <input type="checkbox" checked={selected.includes(category.id)} onChange={event => setSelected(current => event.target.checked ? [...current, category.id] : current.filter(id => id !== category.id))}/>
        <span><strong>{category.label}</strong><small>{category.path}</small>{category.error && <small className="error">{category.error}</small>}</span>
        <span>{size(category.bytes)}<small>所在磁盘可用 {size(category.available_bytes)}</small></span>
      </label>)}
    </fieldset>
    <p className="muted">AI 索引由 PostgreSQL 数据库服务管理，当前不支持在此迁移。</p>
    <div className="storage-location-actions"><button className="primary" disabled={busy || running || !target.trim() || !selected.length || (migration?.status === "completed" && !migration.cleaned)} onClick={() => void perform("/storage/locations/migrate", { target: target.trim(), categories: selected })}>迁移所选数据</button>
      {migration?.status === "failed" && <button className="secondary" disabled={busy} onClick={() => void perform("/storage/locations/migrate", { target: migration.target, categories: migration.categories, retry: true })}>重试上次迁移</button>}
      {migration?.status === "completed" && !migration.cleaned && <button className="secondary" disabled={busy} onClick={() => void perform("/storage/locations/cleanup")}>校验并清理旧副本</button>}
    </div>
    {migration && <div role="status"><p>{migration.status === "waiting" ? "正在等待文件释放，新的文件操作已暂停" : migration.status === "copying" ? "正在复制并校验文件" : migration.status === "completed" ? (migration.cleaned ? "迁移完成，旧副本已清理" : "迁移完成，旧副本已保留。清理后可进行下一次迁移") : `迁移失败：${migration.error}`}</p>{running && <progress max={1} value={migration.progress}/>}</div>}
    <DuplicateSuggestionsPanel {...props}/>
    <h3>重复文件检查</h3>
    <p className="muted">同一存储连接内按完整内容查重。旧媒体需要先补全内容指纹；补全时会读取文件，远程媒体会使用缓存。</p>
    {hashes && <p role="status">已核验 {hashes.verified} / {hashes.total} 个文件 · {hashes.paused ? "已暂停" : hashes.job?.message || "等待开始"}</p>}
    {hashes?.job?.error && <p className="error">{hashes.job.error}</p>}
    <div className="storage-location-actions"><button className="secondary" disabled={busy || running} onClick={() => void perform(`/storage/content-hashes/${hashes?.paused ? "resume" : "start"}`)}>{hashes?.paused ? "继续补全" : "补全旧媒体内容指纹"}</button><button className="secondary" disabled={busy || running || hashes?.paused || !hashes?.job || !["queued","running"].includes(hashes.job.status)} onClick={() => void perform("/storage/content-hashes/pause")}>暂停补全</button></div>
    {error && <p className="error" role="alert">{error}</p>}{notice && <p role="status">{notice}</p>}
  </section>;
}
