import { useCallback, useLayoutEffect, useRef } from 'react';

/** One request at a time; a new page/filter invalidates the previous response. */
export function usePollingLoader(load: (page: number, signal: AbortSignal) => Promise<void>, interval: number, enabled = true) {
  const run = useRef<(page?: number) => Promise<void>>(async () => {});
  useLayoutEffect(() => {
    if (!enabled) { run.current = async () => {}; return; }
    let disposed = false, page = 1;
    let timer: ReturnType<typeof setTimeout> | undefined;
    let active: { controller: AbortController; page: number; promise: Promise<void> } | undefined;
    const clearTimer = () => { if (timer !== undefined) clearTimeout(timer); timer = undefined; };
    const refresh = (nextPage = page): Promise<void> => {
      if (disposed) return Promise.resolve();
      page = nextPage;
      clearTimer();
      if (document.hidden) return Promise.resolve();
      if (active?.page === page) return active.promise;
      active?.controller.abort();
      const controller = new AbortController();
      const request = { controller, page, promise: Promise.resolve() };
      active = request;
      request.promise = Promise.resolve().then(() => {
        if (!controller.signal.aborted) return load(request.page, controller.signal);
      }).finally(() => {
        if (active !== request) return;
        active = undefined;
        if (!disposed && !document.hidden) timer = setTimeout(() => { void refresh(); }, interval);
      });
      return request.promise;
    };
    const visibility = () => {
      clearTimer();
      if (document.hidden) { active?.controller.abort(); active = undefined; }
      else void refresh();
    };
    run.current = refresh;
    void refresh();
    document.addEventListener('visibilitychange', visibility);
    return () => {
      disposed = true;
      clearTimer();
      active?.controller.abort();
      document.removeEventListener('visibilitychange', visibility);
    };
  }, [load, interval, enabled]);
  return useCallback((page?: number) => run.current(page), []);
}
