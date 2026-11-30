/*
 * 应用级上传队列。
 *
 * 计划要求把上传调度从上传弹窗搬到应用级：点击「开始上传」后整批文件立刻出现在上传
 * 中心，关闭弹窗或切换页面都不打断；默认单文件顺序上传，等待项先进入本地队列，轮到
 * 上传时才创建服务端会话，避免批量预占暂存配额。
 *
 * 队列元数据按「服务地址 + 登录用户」保存在 IndexedDB，**不复制文件内容**到浏览器存储。
 * 刷新后拿不到原始文件的条目显示「需要重新选择原文件」；重新选择后核对文件名、大小与
 * 内容指纹，一致才从服务端已确认分块继续。
 *
 * 用 Web Locks 对每个任务的发送阶段加锁；各标签页可以处理自己选择的文件，避免同一
 * 任务被多个标签页同时发送。
 */
import { api, apiUpload } from "./api";
import { hashFile } from "./fileHash";
import { TransferRate } from "./transferMetrics";

const DB_NAME = "imagefind-upload-queue";
const DB_VERSION = 1;
const STORE = "entries";
const CHANNEL_NAME = "imagefind-upload-queue";
const LOCK_NAME = "imagefind-upload-queue-leader";

/** 浏览器上传阶段之外，任务已交给服务端后台转存。 */
export type QueueStatus =
  | "waiting"
  | "uploading"
  | "paused"
  | "offline"
  | "needs-file"
  | "failed"
  | "transferring"
  | "completed"
  | "cancelled";

/** 仍在本地队列里、尚未交给服务端后台转存的状态。 */
export const LOCAL_QUEUE_STATUSES: QueueStatus[] = ["waiting", "uploading", "paused", "offline", "needs-file", "failed"];

export type QueueConflict = "rename" | "replace" | "skip";

export type QueueEntry = {
  id: string;
  /** 服务地址 + 登录用户；队列按它分区保存。 */
  account: string;
  serverId: string | null;
  serverRecord?: Record<string, unknown>;
  name: string;
  size: number;
  lastModified: number;
  /** 内容指纹：文件名、大小与首尾采样的 SHA-256，用来核对重新选择的原文件。 */
  fingerprint: string;
  contentHash?: string;
  sourcePath?: string;
  preserveStructure?: boolean;
  stage?: "hashing" | "creating" | "sending" | "completing";
  hashProgress?: number;
  retryCount?: number;
  clientTaskId?: string;
  deduplicated?: boolean;
  existingPath?: string;
  errorName?: string;
  status: QueueStatus;
  progress: number;
  receivedChunks: number[];
  totalChunks: number;
  chunkSize: number;
  bytesSent: number;
  liveBytesSent?: number;
  bytesPerSecond?: number | null;
  speedSampleAt?: number;
  error: string | null;
  createdAt: number;
  updatedAt: number;
  sourceId: string;
  relativePath: string;
  title: string;
  collectionId: string;
  collectionParentId: string;
  tagIds: string[];
  conflict: QueueConflict;
};

export type EnqueueOptions = {
  sourceId: string;
  relativePath: string;
  conflict: QueueConflict;
  title?: (file: File) => string;
  collectionId?: string;
  collectionParentId?: string;
  tagIds?: string[];
};

export type UploadSession = {
  id: string;
  chunk_size: number;
  total_chunks: number;
  received_chunks?: number[];
  status?: string;
  deduplicated?: boolean;
  existing_path?: string;
  content_sha256?: string;
  can_retry?: boolean;
  error?: string;
};

export function retryableUploadError(reason: unknown): boolean {
  const error = reason as { status?: number; name?: string; message?: string };
  if (error.name === "AbortError" || error.name === "NotReadableError" || error.name === "SecurityError") return false;
  return error.status ? [408,425,429,500,502,503,504].includes(error.status) : /Failed to fetch|NetworkError|network|Load failed/i.test(error.message || "");
}

function now() {
  return Date.now();
}

function randomId() {
  const cryptoApi = globalThis.crypto;
  if (cryptoApi?.randomUUID) return cryptoApi.randomUUID();
  return `q-${now().toString(36)}-${Math.random().toString(36).slice(2, 10)}`;
}

/** 内容指纹：文件名、大小与首尾采样，足以在重新选择时认出同一个文件。 */
export async function fingerprintFile(file: File): Promise<string> {
  const sample = 256 * 1024;
  const head = new Uint8Array(await file.slice(0, Math.min(sample, file.size)).arrayBuffer());
  const tail = file.size > sample
    ? new Uint8Array(await file.slice(Math.max(0, file.size - sample)).arrayBuffer())
    : new Uint8Array(0);
  const meta = new TextEncoder().encode(`${file.name}:${file.size}:${file.lastModified}`);
  const payload = new Uint8Array(meta.length + head.length + tail.length);
  payload.set(meta, 0);
  payload.set(head, meta.length);
  payload.set(tail, meta.length + head.length);
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) return `${file.name}:${file.size}:${file.lastModified}`;
  const digest = await subtle.digest("SHA-256", payload);
  return [...new Uint8Array(digest)].map(value => value.toString(16).padStart(2, "0")).join("");
}

async function chunkDigest(data: ArrayBuffer): Promise<string | null> {
  const subtle = globalThis.crypto?.subtle;
  if (!subtle) return null;
  const digest = await subtle.digest("SHA-256", data);
  return [...new Uint8Array(digest)].map(value => value.toString(16).padStart(2, "0")).join("");
}

/* ------------------------------------------------------------------ *
 * IndexedDB：只存元数据，文件内容一律留在内存里。
 * ------------------------------------------------------------------ */

function openDatabase(): Promise<IDBDatabase | null> {
  return new Promise(resolve => {
    if (typeof indexedDB === "undefined") {
      resolve(null);
      return;
    }
    let request: IDBOpenDBRequest;
    try {
      request = indexedDB.open(DB_NAME, DB_VERSION);
    } catch {
      resolve(null);
      return;
    }
    request.onupgradeneeded = () => {
      const database = request.result;
      if (!database.objectStoreNames.contains(STORE)) {
        const store = database.createObjectStore(STORE, { keyPath: "id" });
        store.createIndex("account", "account", { unique: false });
      }
    };
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => resolve(null);
    request.onblocked = () => resolve(null);
  });
}

async function withStore<T>(mode: IDBTransactionMode, run: (store: IDBObjectStore) => IDBRequest<T>): Promise<T | null> {
  const database = await openDatabase();
  if (!database) return null;
  return new Promise(resolve => {
    let request: IDBRequest<T>;
    try {
      const transaction = database.transaction(STORE, mode);
      request = run(transaction.objectStore(STORE));
    } catch {
      database.close();
      resolve(null);
      return;
    }
    request.onsuccess = () => resolve(request.result ?? null);
    request.onerror = () => resolve(null);
    const finish = () => database.close();
    request.transaction?.addEventListener("complete", finish);
    request.transaction?.addEventListener("abort", finish);
  });
}

async function readAccount(account: string): Promise<QueueEntry[]> {
  const rows = await withStore<QueueEntry[]>("readonly", store => store.index("account").getAll(account) as IDBRequest<QueueEntry[]>);
  return Array.isArray(rows) ? rows : [];
}

async function writeEntry(entry: QueueEntry): Promise<void> {
  await withStore("readwrite", store => store.put(entry) as unknown as IDBRequest<unknown>);
}

async function removeEntry(id: string): Promise<void> {
  await withStore("readwrite", store => store.delete(id) as unknown as IDBRequest<unknown>);
}

/* ------------------------------------------------------------------ *
 * 队列
 * ------------------------------------------------------------------ */

type Listener = (entries: QueueEntry[]) => void;

export class UploadQueue {
  private entries: QueueEntry[] = [];
  private files = new Map<string, File>();
  private listeners = new Set<Listener>();
  private account = "";
  get currentAccount(){return this.account;}
  private pumping = false;
  private abort: AbortController | null = null;
  private activeId: string | null = null;
  private online = typeof navigator === "undefined" ? true : navigator.onLine;
  private leader = false;
  private leadershipStarted = false;
  private channel: BroadcastChannel | null = null;
  private started = false;

  /** 由 App 在登录后调用；切换用户时重新载入该用户自己的队列。 */
  async setAccount(account: string, legacyAccount?:string): Promise<void> {
    if(legacyAccount && legacyAccount!==account){
      for(const entry of await readAccount(legacyAccount))await writeEntry({...entry,account});
      this.entries=this.entries.map(entry=>entry.account===legacyAccount?{...entry,account}:entry);
    }
    if (account === this.account && this.started) {if(legacyAccount)await this.reload();return;}
    this.account = account;
    this.started = true;
    await this.reload();
    this.leader = true;
    this.pump();
  }

  /** 退出登录时停止当前浏览器上传；元数据保留在该用户名下。 */
  stop(): void {
    this.abort?.abort();
    this.abort = null;
    this.activeId = null;
    this.pumping = false;
    this.leader = false;
  }

  /** 关闭标签页/切换账号时释放领导权，让其它标签页接管。 */
  dispose(): void {
    this.stop();
    this.channel?.close();
    this.channel = null;
    this.listeners.clear();
  }

  subscribe(listener: Listener): () => void {
    this.listeners.add(listener);
    listener(this.snapshot());
    return () => { this.listeners.delete(listener); };
  }

  snapshot(): QueueEntry[] {
    return this.entries;
  }

  async clientRecords<T>(): Promise<T[]> {
    const account = this.account;
    const results: T[] = [];
    const entries = this.entries.filter(entry => entry.serverId &&
      !LOCAL_QUEUE_STATUSES.includes(entry.status));
    for (let offset = 0; offset < entries.length; offset += 4) {
      const batch = await Promise.all(entries.slice(offset, offset + 4).map(async entry => {
        let record = entry.serverRecord;
        if (!record || !["completed", "cancelled"].includes(String(record.status))) {
          try {
            record = await api<Record<string, unknown>>(`/uploads/${encodeURIComponent(entry.serverId!)}`);
            const current = this.entries.find(row => row.id === entry.id);
            if (account !== this.account || !current) return null;
            // A cached server response is metadata for this local queue row,
            // never a source of new rows from another client.
            await this.persist({...current, serverRecord: record});
          } catch { /* Cached local history remains readable while offline. */ }
        }
        return record as T | undefined;
      }));
      for (const record of batch) if (record) results.push(record);
    }
    return account === this.account ? results : [];
  }

  async forgetServerRecords(ids: string[]): Promise<void> {
    const entries = this.entries.filter(entry => entry.serverId && ids.includes(entry.serverId));
    for (const entry of entries) await removeEntry(entry.id);
    this.entries = this.entries.filter(entry => !entries.includes(entry));
    this.notify();
  }

  private notify(broadcast = true): void {
    const value = this.snapshot();
    for (const listener of this.listeners) listener(value);
    if (broadcast) this.channel?.postMessage({ type: "changed", account: this.account });
  }

  /** 启动一次领导权选举与在线状态监听；由 App 在挂载后调用一次。 */
  async start(): Promise<void> {
    if (this.leadershipStarted) return;
    this.leadershipStarted = true;
    await this.startLeadership();
  }

  private async startLeadership(): Promise<void> {
    if (this.channel === null && typeof BroadcastChannel !== "undefined") {
      this.channel = new BroadcastChannel(CHANNEL_NAME);
      this.channel.onmessage = event => {
        const data = event.data as { type?: string; account?: string } | null;
        if (data?.type === "changed" && data.account === this.account) void this.reload().then(() => this.pump());
      };
    }
    if (typeof navigator !== "undefined" && navigator.onLine !== undefined) {
      this.online = navigator.onLine;
      window.addEventListener("online", this.handleOnline);
      window.addEventListener("offline", this.handleOffline);
    }
    // File objects are owned by the selecting tab. A lifetime global leader
    // would leave files selected in another tab permanently waiting. Lock each
    // task only for its send pass, so all tabs can process their own files.
    this.leader = true;
    this.pump();
  }

  private handleOnline = () => {
    this.online = true;
    this.entries = this.entries.map(entry =>
      entry.status === "offline" ? { ...entry, status: "waiting" as QueueStatus, updatedAt: now() } : entry);
    void this.persistAll().then(() => { this.notify(); this.pump(); });
  };

  private handleOffline = () => {
    this.online = false;
    if (this.activeId) this.abort?.abort();
    this.entries = this.entries.map(entry =>
      entry.status === "uploading" ? { ...entry, status: "offline" as QueueStatus, updatedAt: now() } : entry);
    void this.persistAll().then(() => this.notify());
  };

  private async persistAll(): Promise<void> {
    for (const entry of this.entries) await writeEntry(entry);
  }

  async reload(): Promise<void> {
    if (!this.account) {
      this.entries = [];
      this.notify(false);
      return;
    }
    const stored = await readAccount(this.account);
    const merged = new Map<string, QueueEntry>();
    for (const entry of stored) {
      if (entry.account === this.account) merged.set(entry.id, entry);
    }
    // 内存里的条目可能比磁盘新（进度刚写入、或登录资料还没加载完就先加入了队列），
    // 因此以内存为准合并；账号为空的条目归属当前账号，避免切换账号时丢失。
    for (const live of this.entries) {
      if (live.account && live.account !== this.account) continue;
      merged.set(live.id, { ...(merged.get(live.id) || live), ...live, account: this.account });
    }
    this.entries = [...merged.values()]
      .map(entry => {
        // 刷新后拿不到原始文件的条目降级为「需要重新选择文件」，已确认分块仍保留。
        if (!this.files.has(entry.id) && (entry.status === "waiting" || entry.status === "uploading")) {
          return { ...entry, status: "needs-file" as QueueStatus };
        }
        return entry;
      })
      .sort((left, right) => left.createdAt - right.createdAt);
    this.notify(false);
  }

  private async persist(entry: QueueEntry): Promise<void> {
    if (entry.status !== 'uploading') entry = {...entry, liveBytesSent: undefined, bytesPerSecond: null, speedSampleAt: undefined};
    this.entries = this.entries.map(current => (current.id === entry.id ? entry : current));
    await writeEntry(entry);
    this.notify();
  }

  private async persistActive(entry: QueueEntry, signal: AbortSignal): Promise<void> {
    const current = this.entries.find(e => e.id === entry.id);
    if (signal.aborted || !current || current.status !== "uploading") throw new DOMException("aborted", "AbortError");
    await this.persist(entry);
  }

  async enqueue(files: File[], options: EnqueueOptions): Promise<number> {
    if (!files.length) return 0;
    let added = 0;
    for (const file of files) {
      // Persist every file before trying to read any bytes. A failed read must
      // remain an identifiable task and must not abort the rest of the batch.
      const fingerprint = `${file.name}:${file.size}:${file.lastModified}:${file.webkitRelativePath || ""}`;
      const entry: QueueEntry = {
        id: randomId(),
        account: this.account,
        serverId: null,
        name: file.name,
        sourcePath: file.webkitRelativePath || file.name,
        preserveStructure: Boolean(file.webkitRelativePath),
        size: file.size,
        lastModified: file.lastModified,
        fingerprint,
        status: this.online ? "waiting" : "offline",
        progress: 0,
        receivedChunks: [],
        totalChunks: 0,
        chunkSize: 0,
        bytesSent: 0,
        error: null,
        createdAt: now(),
        updatedAt: now(),
        sourceId: options.sourceId,
        relativePath: [options.relativePath, ...file.webkitRelativePath.split("/").slice(0,-1)].filter(Boolean).join("/"),
        title: options.title?.(file)?.trim() || "",
        collectionId: options.collectionId || "",
        collectionParentId: options.collectionParentId || "",
        tagIds: options.tagIds || [],
        conflict: options.conflict,
      };
      this.files.set(entry.id, file);
      this.entries = [...this.entries, entry];
      await writeEntry(entry);
      added += 1;
    }
    this.notify();
    this.pump();
    return added;
  }

  /** 重新选择原文件：核对文件信息与内容指纹后从已确认分块继续。 */
  async attachFile(id: string, file: File): Promise<{ ok: boolean; error?: string }> {
    const entry = this.entries.find(current => current.id === id);
    if (!entry) return { ok: false, error: "任务不存在" };
    let fingerprint: string;
    let digest: string;
    try {
      fingerprint = await fingerprintFile(file);
      digest = await hashFile(file, new AbortController().signal, () => {});
    } catch (error) {
      return { ok: false, error: `${file.name}：无法读取所选文件，${(error as Error).message}` };
    }
    if (file.size !== entry.size || (entry.contentHash ? digest !== entry.contentHash : /^[a-f0-9]{64}$/.test(entry.fingerprint) && fingerprint !== entry.fingerprint)) {
      return { ok: false, error: "所选文件与原文件不一致，请选择同一个文件" };
    }
    let sessionId = entry.serverId;
    let clientTaskId = entry.clientTaskId;
    if (sessionId && !entry.contentHash) {
      const session = await api<UploadSession>(`/uploads/${sessionId}`);
      if (session.content_sha256 && session.content_sha256 !== digest) return { ok: false, error: "所选文件与服务端会话内容不一致" };
      if (!session.content_sha256) {
        // Sampling cannot prove a legacy session's middle chunks are identical.
        await api(`/uploads/${sessionId}?purge_staging=true`, { method: "DELETE" });
        sessionId = null;
        clientTaskId = crypto.randomUUID();
      }
    }
    this.files.set(id, file);
    await this.persist({ ...entry, serverId: sessionId, clientTaskId, fingerprint, contentHash: digest, status: this.online ? "waiting" : "offline", error: null, updatedAt: now() });
    this.pump();
    return { ok: true };
  }

  hasFile(id: string): boolean {
    return this.files.has(id);
  }

  async attachFiles(files: File[]): Promise<{ attached: number; errors: string[] }> {
    let attached = 0;
    const errors: string[] = [];
    for (const file of files) {
      const candidates = this.entries.filter(e => ["needs-file","failed"].includes(e.status) && e.name === file.name && e.size === file.size);
      if (!candidates.length) { errors.push(`${file.name}：没有匹配的失败任务`); continue; }
      if (candidates.length > 1) { errors.push(`${file.name}：有 ${candidates.length} 个同名任务，请在任务行单独重新选择`); continue; }
      const result = await this.attachFile(candidates[0].id, file);
      if (result.ok) attached++; else errors.push(result.error || `${file.name}：匹配失败`);
    }
    return { attached, errors };
  }

  async retryFailed(): Promise<void> {
    for (const entry of this.entries.filter(e => e.status === "failed")) await this.retry(entry.id);
  }

  private async request<T>(path: string, options: RequestInit, signal: AbortSignal, progress?: (sent: number) => void): Promise<T> {
    for (let attempt = 0; ; attempt++) {
      if (signal.aborted) throw new DOMException("aborted", "AbortError");
      try {
        if (progress && options.body instanceof ArrayBuffer) {
          progress(0);
          return await apiUpload<T>(path, options.body, options.headers || {}, signal, progress);
        }
        return await api<T>(path, { ...options, signal });
      }
      catch (error) {
        const migrating = (error as { status?: number }).status === 503 && (error as Error).message.includes("存储正在迁移");
        if (!this.online || (!migrating && (attempt >= 3 || !retryableUploadError(error)))) throw error;
        const current = this.entries.find(e => e.id === this.activeId);
        if (current) await this.persist({ ...current, retryCount: attempt + 1, error: migrating ? "存储正在迁移，等待恢复" : `正在第 ${attempt + 1} 次重试：${(error as Error).message}` });
        await new Promise<void>((resolve, reject) => {
          const abort = () => { clearTimeout(timer); reject(new DOMException("aborted", "AbortError")); };
          const timer = setTimeout(() => { signal.removeEventListener("abort", abort); resolve(); }, migrating ? 3000 : [1000,3000,7000][attempt] * (1 + Math.random() * 0.3));
          signal.addEventListener("abort", abort, { once: true });
          if (signal.aborted) abort();
        });
        if (migrating) attempt--;
      }
    }
  }

  async pause(id: string): Promise<void> {
    const entry = this.entries.find(current => current.id === id);
    if (!entry || !["waiting", "uploading", "offline"].includes(entry.status)) return;
    if (this.activeId === id) this.abort?.abort();
    await this.persist({ ...entry, status: "paused", updatedAt: now() });
  }

  async resume(id: string): Promise<void> {
    const entry = this.entries.find(current => current.id === id);
    if (!entry) return;
    if (!this.files.has(id)) {
      await this.persist({ ...entry, status: "needs-file", updatedAt: now() });
      return;
    }
    await this.persist({ ...entry, status: this.online ? "waiting" : "offline", error: null, updatedAt: now() });
    this.pump();
  }

  async retry(id: string): Promise<void> {
    const entry = this.entries.find(current => current.id === id);
    if (!entry || entry.status !== "failed") return;
    await this.resume(id);
  }

  /** 取消：停止浏览器上传并清理服务端暂存，保留服务端已取消的任务记录。 */
  async cancel(id: string, options: { purgeStaging?: boolean } = {}): Promise<void> {
    const entry = this.entries.find(current => current.id === id);
    if (!entry) return;
    if (this.activeId === id) this.abort?.abort();
    const serverId = entry.serverId;
    this.files.delete(id);
    await removeEntry(id);
    this.entries = this.entries.filter(current => current.id !== id);
    this.notify();
    if (serverId) {
      const query = options.purgeStaging === false ? "" : "?purge_staging=true";
      try {
        await api(`/uploads/${serverId}${query}`, { method: "DELETE" });
      } catch {
        /* 服务端已结束的任务无需再取消；记录仍保留在上传中心。 */
      }
    }
    this.pump();
  }

  async pauseAll(): Promise<void> {
    await Promise.all(this.entries.filter(entry => ["waiting", "uploading", "offline"].includes(entry.status))
      .map(entry => this.pause(entry.id)));
  }

  async resumeAll(): Promise<void> {
    const paused = this.entries.filter(entry => entry.status === "paused");
    for (const entry of paused) await this.resume(entry.id);
  }

  async cancelAll(options: { purgeStaging?: boolean } = {}): Promise<void> {
    const ids = this.entries
      .filter(entry => LOCAL_QUEUE_STATUSES.includes(entry.status))
      .map(entry => entry.id);
    for (const id of ids) await this.cancel(id, options);
  }

  private nextWaiting(): QueueEntry | undefined {
    return this.entries.find(entry => entry.status === "waiting" && this.files.has(entry.id));
  }

  private pump(): void {
    if (!this.leader || this.pumping || this.activeId) return;
    if (!this.online) return;
    const entry = this.nextWaiting();
    if (!entry) return;
    this.pumping = true;
    const execute = async () => {
      const current = this.entries.find(item => item.id === entry.id);
      if (!this.leader || !current || current.status !== "waiting" || !this.files.has(current.id)) return;
      await this.run(current);
    };
    const locks = typeof navigator === "undefined" ? undefined : navigator.locks;
    const running = locks?.request ? locks.request(`${LOCK_NAME}:${entry.id}`, { mode: "exclusive" }, execute) : execute();
    void running.finally(() => {
      this.pumping = false;
      this.activeId = null;
      this.abort = null;
      this.pump();
    });
  }

  private async run(start: QueueEntry): Promise<void> {
    this.activeId = start.id;
    const controller = new AbortController();
    this.abort = controller;
    let entry: QueueEntry = { ...start, status: "uploading", error: null, updatedAt: now() };
    await this.persist(entry);
    try {
      const file = this.files.get(entry.id);
      if (!file) throw new Error("需要重新选择原文件");
      if (!entry.contentHash) {
        entry = { ...entry, stage: "hashing", hashProgress: 0 };
        await this.persistActive(entry, controller.signal);
        const digest = await hashFile(file, controller.signal, progress => {
          const current = this.entries.find(e => e.id === entry.id);
          if (current && current.status === "uploading") {
            this.entries = this.entries.map(e => e.id === entry.id ? { ...e, hashProgress: progress } : e);
            this.notify(false);
          }
        });
        entry = { ...entry, contentHash: digest, fingerprint: await fingerprintFile(file), hashProgress: 1 };
        await this.persistActive(entry, controller.signal);
      }
      if (!entry.serverId) {
        entry = { ...entry, stage: "creating" };
        const session = await this.request<UploadSession>("/uploads", {
          method: "POST",
          body: JSON.stringify({
            source_id: entry.sourceId,
            relative_path: entry.relativePath,
            preserve_structure: entry.preserveStructure === true,
            filename: entry.name,
            title: entry.title || null,
            collection_id: entry.collectionId || null,
            collection_parent_id: entry.collectionParentId || null,
            tag_ids: entry.tagIds,
            size_bytes: entry.size,
            conflict: entry.conflict,
            sha256: entry.contentHash,
            client_task_id: entry.clientTaskId || entry.id,
          }),
        }, controller.signal);
        if (session.status && session.status !== "receiving") {
          this.files.delete(entry.id);
          await this.persistActive({ ...entry, serverId: session.id, deduplicated: session.deduplicated,
            existingPath: session.existing_path, status: session.status === "completed" ? "completed" : "transferring", progress: 1 }, controller.signal);
          return;
        }
        entry = { ...entry, serverId: session.id, chunkSize: session.chunk_size, totalChunks: session.total_chunks, receivedChunks: session.received_chunks || [], updatedAt: now() };
        await this.persistActive(entry, controller.signal);
      } else {
        // 继续前重新读取服务端已接收分块，避免重复计数或漏传。
        const session = await this.request<UploadSession>(`/uploads/${entry.serverId}`, {}, controller.signal);
        if (["failed", "cancelled"].includes(session.status || "")) {
          if (session.can_retry) {
            await this.request(`/uploads/${entry.serverId}/retry`, { method: "POST", body: "{}" }, controller.signal);
            this.files.delete(entry.id);
            await this.persistActive({ ...entry, status: "transferring", progress: 1 }, controller.signal);
          } else {
            await this.persistActive({ ...entry, serverId: null, clientTaskId: crypto.randomUUID(),
              receivedChunks: [], bytesSent: 0, status: "waiting" }, controller.signal);
          }
          return;
        }
        if (session.status && session.status !== "receiving") {
          this.files.delete(entry.id);
          await this.persistActive({ ...entry, status: session.status === "completed" ? "completed" : "transferring", progress: 1 }, controller.signal);
          return;
        }
        entry = { ...entry, chunkSize: session.chunk_size, totalChunks: session.total_chunks, receivedChunks: session.received_chunks || [], updatedAt: now() };
        await this.persistActive(entry, controller.signal);
      }
      const received = new Set(entry.receivedChunks);
      const rate = new TransferRate();
      const confirmedBytes = () => [...received].reduce((sum, chunk) => sum + Math.min(entry.chunkSize, entry.size - chunk * entry.chunkSize), 0);
      rate.sample(confirmedBytes());
      let lastNotify = 0;
      const updateLive = (within: number, force = false) => {
        const done = confirmedBytes() + within;
        rate.sample(done);
        const at = now();
        if (!force && at - lastNotify < 200) return;
        lastNotify = at;
        this.entries = this.entries.map(item => item.id === entry.id && item.status === 'uploading'
          ? {...item, stage: 'sending', liveBytesSent: done, bytesPerSecond: rate.speed(), speedSampleAt: at, progress: entry.size ? done / entry.size : 0} : item);
        this.notify(false);
      };
      const speedTick = setInterval(() => updateLive(this.entries.find(item => item.id === entry.id)?.liveBytesSent !== undefined
        ? Math.max(0, (this.entries.find(item => item.id === entry.id)?.liveBytesSent || 0) - confirmedBytes()) : 0, true), 1000);
      const serverId = entry.serverId as string;
      try {
        entry = { ...entry, stage: "sending", error: null };
        await this.persistActive(entry, controller.signal);
        for (let index = 0; index < entry.totalChunks; index += 1) {
          if (controller.signal.aborted) throw new DOMException("aborted", "AbortError");
          if (received.has(index)) continue;
          const start_byte = index * entry.chunkSize;
          const blob = file.slice(start_byte, Math.min(file.size, start_byte + entry.chunkSize));
          const data = await blob.arrayBuffer();
          const headers: Record<string, string> = { "Content-Type": "application/octet-stream" };
          const digest = await chunkDigest(data);
          if (digest) headers["X-Chunk-SHA256"] = digest;
          await this.request(`/uploads/${serverId}/chunks/${index}`, { method: "PUT", body: data, headers }, controller.signal, updateLive);
          received.add(index);
          const bytesSent = [...received].reduce((sum, chunk) => sum + Math.min(entry.chunkSize, entry.size - chunk * entry.chunkSize), 0);
          entry = {
            ...entry,
            receivedChunks: [...received].sort((left, right) => left - right),
            bytesSent,
            liveBytesSent: bytesSent,
            bytesPerSecond: rate.speed(),
            speedSampleAt: now(),
            progress: entry.size > 0 ? bytesSent / entry.size : 0,
            updatedAt: now(),
          };
          await this.persistActive(entry, controller.signal);
        }
      } finally { clearInterval(speedTick); }
      entry = { ...entry, stage: "completing", bytesPerSecond: null, liveBytesSent: undefined };
      const completed = await this.request<{ completed: boolean; missing_chunks?: number[] }>(`/uploads/${serverId}/complete`, { method: "POST", body: "{}" }, controller.signal);
      if (!completed.completed) throw new Error(`仍有 ${completed.missing_chunks?.length || 0} 个分块未确认，请重试续传`);
      this.files.delete(entry.id);
      await this.persistActive({ ...entry, status: "transferring", progress: 1, bytesSent: entry.size, updatedAt: now() }, controller.signal);
    } catch (reason) {
      const aborted = (reason as { name?: string })?.name === "AbortError";
      const current = this.entries.find(item => item.id === entry.id);
      if (!current) return;
      if (aborted) {
        if (current.status === "offline") return;
        await this.persist({ ...current, status: "paused", updatedAt: now() });
        return;
      }
      const message = (reason as Error).message || "上传失败";
      const offline = !this.online;
      const unreadable = ["NotReadableError","SecurityError","NotFoundError"].includes((reason as Error).name);
      if (unreadable) this.files.delete(entry.id);
      await this.persist({ ...current, stage: entry.stage, status: offline ? "offline" : unreadable ? "needs-file" : "failed",
        errorName: (reason as Error).name, error: unreadable ? `无法读取原文件，请重新选择。${message}` : message, updatedAt: now() });
    }
  }
}

export const uploadQueue = new UploadQueue();

/** App 挂载后启动一次领导权选举与在线状态监听。 */
export function startUploadQueue(): void {
  void uploadQueue.start();
}
