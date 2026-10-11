import { useEffect, useState } from "react";

/**
 * 订阅单个媒体查询。用于「桌面 vs 手机」这一处唯一断点判断：
 * ≤720px 使用顶部导航，>720px 使用分组侧栏。
 * 初始值同步读取，避免首帧渲染错误的分支。
 */
export function useMediaQuery(query: string): boolean {
  const [matches, setMatches] = useState(() => window.matchMedia(query).matches);
  useEffect(() => {
    const list = window.matchMedia(query);
    const sync = () => setMatches(list.matches);
    sync();
    list.addEventListener?.("change", sync);
    return () => list.removeEventListener?.("change", sync);
  }, [query]);
  return matches;
}

/** 手机断点：与 styles.css 的 `@media(max-width:720px)` 必须一致。 */
export const MOBILE_QUERY = "(max-width: 720px)";

export function useIsMobile(): boolean {
  return useMediaQuery(MOBILE_QUERY);
}
