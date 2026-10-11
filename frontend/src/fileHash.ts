export function hashFile(file: File, signal: AbortSignal, onProgress: (progress: number) => void): Promise<string> {
  return new Promise((resolve, reject) => {
    const worker = new Worker(new URL("./fileHash.worker.ts", import.meta.url), { type: "module" });
    const finish = () => { worker.terminate(); signal.removeEventListener("abort", abort); };
    const abort = () => { finish(); reject(new DOMException("aborted", "AbortError")); };
    if (signal.aborted) { abort(); return; }
    signal.addEventListener("abort", abort, { once: true });
    worker.onmessage = event => {
      if (event.data.error) { finish(); reject(new DOMException(event.data.error, event.data.name || "NotReadableError")); }
      else if (event.data.digest) { finish(); resolve(event.data.digest); }
      else onProgress(event.data.progress);
    };
    worker.onerror = event => { finish(); reject(new Error(event.message || "无法启动文件内容检查")); };
    worker.postMessage(file);
  });
}
