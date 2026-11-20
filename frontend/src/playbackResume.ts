import {api, appBase} from "./api";

type State = {progress_ms: number; completed: boolean; last_played_at?: string | null};
type Pending = State & {baseline: string | null};
const writes = new Map<string, Promise<State | undefined>>();
const keyFor = (id: string) => `imagefind:playback:${appBase}:${id}`;

function pending(id: string): Pending | undefined {
  try { return JSON.parse(localStorage.getItem(keyFor(id)) ?? "null") ?? undefined; }
  catch { return undefined; }
}

function store(id: string, entry?: Pending) {
  try {
    if (entry) localStorage.setItem(keyFor(id), JSON.stringify(entry));
    else localStorage.removeItem(keyFor(id));
  } catch { /* Storage can be disabled. */ }
}

export async function playbackState<T extends State>(id: string, fallback: T): Promise<T> {
  await writes.get(id);
  try {
    const current = await api<T>(`/videos/${encodeURIComponent(id)}`);
    if (typeof current.progress_ms !== "number") return fallback;
    const unsent = pending(id);
    if (!unsent) return {...fallback, ...current};
    if ((current.last_played_at ?? null) !== unsent.baseline) {
      store(id);
      return {...fallback, ...current};
    }
    const saved = await savePlayback(id, unsent, unsent.baseline);
    return {...fallback, ...current, ...(saved ?? {
      progress_ms: unsent.progress_ms, completed: unsent.completed,
    })};
  } catch { return fallback; }
}

export function savePlayback(id: string, state: State, baseline: string | null, keepalive = false) {
  const queued = {...state, baseline};
  store(id, queued);
  const previous = writes.get(id);
  const write = (previous ?? Promise.resolve(undefined)).then(async (acknowledged) => {
    const base = acknowledged?.last_played_at ?? baseline;
    try {
      const saved = await api<State>(`/videos/${encodeURIComponent(id)}/state`, {
        method: "PATCH", keepalive,
        body: JSON.stringify({
          progress_ms: state.progress_ms, completed: state.completed, base_last_played_at: base,
        }),
      });
      const latest = pending(id);
      if (latest?.progress_ms === state.progress_ms && latest.completed === state.completed) store(id);
      else if (latest?.baseline === baseline) store(id, {...latest, baseline: saved.last_played_at ?? base});
      return saved;
    } catch (error) {
      if ((error as {status?: number}).status === 409 && pending(id)?.baseline === baseline) store(id);
      return undefined;
    }
  });
  writes.set(id, write);
  void write.finally(() => { if (writes.get(id) === write) writes.delete(id); });
  return write;
}
