import { type ReactNode, useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { ArrowLeft, Bookmark, Boxes, ChevronRight, Clock3, Image as ImageIcon, ImageDown, Library, LogOut, Menu, Moon, Search, Settings, SlidersHorizontal, Sun, Tags, Upload, Users } from "./ui/Icons";
import type { AccessMode, Page, Profile, TagGroup } from "../types/models";
import { AvatarMark } from "./ui/AvatarMark";
import { Sheet } from "./ui/Sheet";
import { BrandMark } from "./ui/BrandMark";

/*
 * 移动端（≤720px）顶部导航。
 *
 * 约定（见 prototype/web-redesign/DESIGN.md「移动端结构（最新修订）」）：
 *   - 52px 顶栏，无固定底栏；一级页直接在同一断点内切换。
 *   - 首页 / 合集 + 已有标签中视频数最多的三个非空标签组成频道，频道高 44px；
 *     标签不足时只渲染实际数量，空库不生成演示分类。
 *   - 二级页使用紧凑返回顶栏；搜索页把搜索框嵌入顶栏。
 *   - 头像菜单集中提供资料库、观看记录、收藏、上传、任务、标签、人物、设置和主题入口。
 *   - 断点变化时关闭浮层，但不重置当前页面。
 */

/** 顶栏可显示标题的一级页。 */
const PAGE_TITLE: Partial<Record<Page, string>> = {
  library: "资料库",
  search: "搜索",
  series: "合集",
  tags: "分类与标签",
  actors: "影像中的人",
  uploads: "上传中心",
  tasks: "任务中心",
  profile: "我的",
  settings: "设置",
  player: "正在观看",
};

/** 头像菜单条目：集中提供内容与管理入口，文案与页面标题一致。 */
const ACCOUNT_ITEMS: Array<{ key: string; page: Page; label: string; icon: ReactNode }> = [
  { key: "library", page: "library", label: "资料库", icon: <Library /> },
  { key: "series", page: "series", label: "合集", icon: <Boxes /> },
  { key: "history", page: "profile", label: "观看记录", icon: <Clock3 /> },
  { key: "favorites", page: "profile", label: "我的收藏", icon: <Bookmark /> },
  { key: "uploads", page: "uploads", label: "上传中心", icon: <Upload /> },
  { key: "tasks", page: "tasks", label: "任务中心", icon: <ImageDown /> },
  { key: "tags", page: "tags", label: "分类标签", icon: <Tags /> },
  { key: "actors", page: "actors", label: "人物", icon: <Users /> },
  { key: "settings", page: "settings", label: "设置", icon: <Settings /> },
];

export type MobileChannel = { key: string; label: string; page: Page; tagId?: string };

/**
 * 手机顶栏「筛选／更多」面板的触发事件。
 *
 * 页面自己的管理控件（资料库的排序、分类、来源与批量操作等）在 ≤720px 收进各自页面
 * 渲染的底部面板；顶栏按钮只负责广播「用户想看面板」，由当前页面决定面板内容。
 * 这与既有 `imagefind-search` 事件是同一套做法：外壳不持有页面级状态。
 */
export const MOBILE_PANEL_EVENT = "imagefind-mobile-panel";

export function requestMobilePanel() {
  window.dispatchEvent(new CustomEvent(MOBILE_PANEL_EVENT));
}

/**
 * 频道构成：固定「首页」「合集」，中间取已有标签中视频数最多的三个非空标签。
 * 同数按名称、再按 ID 稳定排序；不足三个时返回实际数量；空库不生成演示分类。
 */
export function mobileChannels(groups: TagGroup[], limit = 3): MobileChannel[] {
  const tags = groups
    .flatMap(group => group.tags)
    .filter(tag => tag.video_count > 0)
    .sort((left, right) =>
      right.video_count - left.video_count
      || left.name.localeCompare(right.name, "zh")
      || left.id.localeCompare(right.id))
    .slice(0, limit)
    .map(tag => ({ key: `tag:${tag.id}`, label: tag.name, page: "library" as Page, tagId: tag.id }));
  return [
    { key: "home", label: "首页", page: "home" },
    ...tags,
    { key: "collections", label: "合集", page: "series" },
  ];
}

type MobileShellProps = {
  page: Page;
  title?: string;
  groups: TagGroup[];
  profile: Profile | null;
  profileLoading: boolean;
  accessMode: AccessMode;
  /** 当前启用的频道键；由 App 依据当前页与资料库标签筛选决定。 */
  activeChannelKey?: string;
  /** 当前搜索词，仅在搜索页用于顶栏搜索框。 */
  query?: string;
  searchBusy?: boolean;
  canGoBack: boolean;
  onBack: () => void;
  onNavigate: (page: Page) => void;
  onChannel: (channel: MobileChannel) => void;
  onSearch: (text: string) => void;
  onToggleTheme: () => void;
  resolvedDark: boolean;
  onLogout: () => void;
  /** 顶栏上传入口：计划要求手机只保留顶栏上传入口。 */
  onUpload?: () => void;
  uploadLabel?: string;
  /** 打开筛选／更多底部面板。 */
  onOpenPanel?: () => void;
  /** 以图搜视频：由 App 提供搜索实现，这里只负责选文件。 */
  onImageSearch?: (file: File) => void;
  onOpenImageSearch?: () => void;
  onOpenRecentSearch?: () => void;
  imageInputRef?: React.RefObject<HTMLInputElement | null>;
  /** 顶栏上传状态控件：桌面由侧栏承担，手机放在顶栏。 */
  uploadStatus?: ReactNode;
};

export function MobileShell({
  page, title, groups, profile, profileLoading, accessMode,
  activeChannelKey, query = "", searchBusy = false, canGoBack,
  onBack, onNavigate, onChannel, onSearch, onToggleTheme, resolvedDark, onLogout,
  onUpload, uploadLabel = "上传", uploadStatus, onOpenPanel, onImageSearch, onOpenImageSearch, onOpenRecentSearch, imageInputRef,
}: MobileShellProps) {
  const [accountOpen, setAccountOpen] = useState(false);
  const [searchText, setSearchText] = useState(query);
  const searchInput = useRef<HTMLInputElement>(null);
  const topRef = useRef<HTMLElement>(null);
  const channelRef = useRef<HTMLElement>(null);

  // 频道行的出现与否只取决于当前页面，先算出来供顶部留白测量使用。
  const channels = mobileChannels(groups);
  const showChannels = page === "home" || page === "library" || page === "series";

  // 顶栏与频道是固定定位，页面需要为它们预留精确的顶部空间。
  // 高度由实际渲染量出后写入 --mobile-nav-height，避免在 CSS 与 JS 里各写一份会漂移的数字。
  //
  // 关键：频道行的出现与否随页面变化（`showChannels`），所以这个 effect 必须在
  // 频道行挂载/卸载后重新量一次。只跑一次的话，从有频道的页面切到没有频道的页面、
  // 再切回来时，留在文档里的频道行会继续固定占位，而变量仍是旧值。
  // 使用当前组件的节点，避免读取其他外壳或已脱离文档的节点。
  useLayoutEffect(() => {
    const root = document.documentElement;
    const measure = () => {
      const top = topRef.current;
      if (!top) return;
      const channels = channelRef.current;
      const height = (top.getBoundingClientRect().height || 0) + (channels?.getBoundingClientRect().height || 0);
      root.style.setProperty("--mobile-nav-height", `${Math.round(height)}px`);
    };
    measure();
    const observer = typeof ResizeObserver === "undefined" ? null : new ResizeObserver(measure);
    // Safe-area padding can change the outer height without changing the
    // content box; observe the same border box that measure() reads.
    if (topRef.current) observer?.observe(topRef.current, { box: "border-box" });
    if (channelRef.current) observer?.observe(channelRef.current, { box: "border-box" });
    window.addEventListener("resize", measure);
    window.visualViewport?.addEventListener("resize", measure);
    return () => {
      observer?.disconnect();
      window.removeEventListener("resize", measure);
      window.visualViewport?.removeEventListener("resize", measure);
    };
  }, [showChannels]);

  // 卸载时清掉变量，避免影响其他外壳。
  useEffect(() => () => { document.documentElement.style.removeProperty("--mobile-nav-height") }, []);

  // 断点变化时关闭浮层，但不重置页面（页面状态由 App 持有）。
  useEffect(() => {
    const query720 = window.matchMedia("(max-width: 720px)");
    const close = () => { if(window.history.state?.imagefindMobileSheet)window.history.back();setAccountOpen(false) };
    query720.addEventListener?.("change", close);
    return () => query720.removeEventListener?.("change", close);
  }, []);

  useEffect(() => { setSearchText(query) }, [query]);
  useEffect(() => { if(searchBusy)setSearchText(query) }, [searchBusy,query]);

  const nextAction=useRef<(()=>void)|null>(null);
  const dismiss=(next?:()=>void)=>{nextAction.current=next||null;if(window.history.state?.imagefindMobileSheet)window.history.back();else{setAccountOpen(false);next?.()}};
  useEffect(()=>{if(!accountOpen)return;const current=window.history.state;const scrollY=document.querySelector<HTMLElement>(".content")?.scrollTop||window.scrollY;if(current?.imagefindNavigation)window.history.replaceState({...current,imagefindNavigation:{...current.imagefindNavigation,scrollY}},"");window.history.pushState({...window.history.state,imagefindMobileSheet:true},"");const pop=()=>{setAccountOpen(false);const next=nextAction.current;nextAction.current=null;if(next)setTimeout(next,0)};window.addEventListener("popstate",pop);return()=>window.removeEventListener("popstate",pop)},[accountOpen]);

  // 进入搜索页时聚焦输入框（原型行为：跳到搜索页后聚焦）。
  useEffect(() => {
    if (page === "search") searchInput.current?.focus();
  }, [page]);

  const isSearchPage = page === "search";  const heading = title || PAGE_TITLE[page] || "ImageFind";

  const submitSearch = useCallback((event: React.FormEvent) => {
    event.preventDefault();
    const text = searchText.trim();
    if (!text) return;
    onSearch(text);
  }, [onSearch, searchText]);

  return <div className="mobile-app">
    <header className="mobile-top" ref={topRef}>
      {isSearchPage
        ? <><button type="button" className="mobile-back" aria-label="返回" onClick={onBack}><ArrowLeft/></button><form className="mobile-top-search" role="search" aria-label="搜索媒体" onSubmit={submitSearch}>
            <Search aria-hidden="true" />
            <input
              ref={searchInput}
              aria-label="搜索影片、人物、文字或字幕"
              value={searchText}
              placeholder="搜索影片、人物、文字或字幕"
              onChange={event => setSearchText(event.target.value)}
            />
            {/* 以图搜视频：与桌面顶栏使用同一个文件输入，保留真实上传与识别语义。 */}
            <button type="button" className="mobile-top-search-image" aria-label="以图搜视频" title="以图搜视频" onClick={() => onOpenImageSearch ? onOpenImageSearch() : imageInputRef?.current?.click()}>
              <ImageIcon />
            </button>
            <button type="submit" className="mobile-top-search-submit" disabled={!searchText.trim()} aria-label="开始搜索">
              {searchBusy ? "搜索中" : "搜索"}
            </button>
            <input
              ref={imageInputRef}
              hidden
              type="file"
              accept="image/*"
              onChange={event => { const file = event.target.files?.[0]; if (file) onImageSearch?.(file); event.currentTarget.value = "" }}
            />
          </form></>
        : showChannels
          ? <button type="button" className="mobile-brand" onClick={() => onNavigate("home")} aria-label="返回首页">
              <BrandMark/><strong>ImageFind</strong>
            </button>
          : <div className="mobile-top-title">
              {canGoBack && <button type="button" className="mobile-back" aria-label="返回" onClick={onBack}><ArrowLeft /></button>}
              {/* 顶栏标题只做视觉提示，不参与标题大纲：页面自身已经有 h1，
                  这里再用 h1 会让「设置」这类名称在可访问树里出现两次。 */}
              <h1 className="mobile-top-title-text">{heading}</h1>
            </div>}
      <div className="mobile-top-spacer" />
      {/* 普通页面保留上传状态入口；搜索页优先留出输入空间，上传可从头像菜单进入。 */}
      {!isSearchPage && (uploadStatus
        ? uploadStatus
        : <button type="button" className="mobile-top-action primary mobile-upload-action" aria-label="上传" onClick={() => onUpload?.()}>{uploadLabel}</button>)}
      {showChannels && <button type="button" className="mobile-top-icon" aria-label="搜索" onClick={() => onNavigate("search")}><Search /></button>}
      {/* 资料库用「筛选」，上传中心与任务中心按计划用「更多」（新建下载放在这个面板里）。 */}
      {!isSearchPage && onOpenPanel && (page === "home" || page === "library"
        ? <button type="button" className="mobile-top-icon" aria-label="筛选与管理" onClick={requestMobilePanel}><SlidersHorizontal /></button>
        : <button type="button" className="mobile-top-icon" aria-label="更多" onClick={requestMobilePanel}><Menu /></button>)}
      <button type="button" className="mobile-top-avatar" aria-label="打开我的菜单" aria-haspopup="dialog" aria-expanded={accountOpen} onClick={() => setAccountOpen(true)}>
        <AvatarMark profile={profile} loading={profileLoading} />
      </button>
    </header>
    {showChannels && <nav className="mobile-channels" aria-label="视频频道" ref={channelRef}>
      {channels.map(channel => {
        const active = channel.key === activeChannelKey;
        return <button
          key={channel.key}
          type="button"
          className={active ? "active" : ""}
          aria-current={active ? "page" : undefined}
          onClick={() => onChannel(channel)}
        >{channel.label}</button>;
      })}
    </nav>}
    {accountOpen && <Sheet title="我的空间" className="mobile-sheet mobile-account-sheet" onClose={()=>dismiss()}>
        <div className="mobile-account-identity"><AvatarMark profile={profile} loading={profileLoading}/><strong>{profile?.nickname||"我的影像空间"}</strong></div>
        <nav className="mobile-account-list" aria-label="我的空间导航">
          {ACCOUNT_ITEMS.map(item => {
            const active = page === item.page && !["history", "favorites"].includes(item.key);
            return <button
              key={item.key}
              type="button"
              aria-current={active ? "page" : undefined}
              className={active ? "active" : ""}
              onClick={() => dismiss(()=>{if(item.page==="profile"){const tab=item.key==="history"?"history":"favorites";sessionStorage.setItem("imagefind:profile-tab",tab);window.history.replaceState({...window.history.state,profileTab:tab},"")}onNavigate(item.page);window.dispatchEvent(new Event("imagefind-profile-tab"))})}
            >{item.icon}<span>{item.label}</span><ChevronRight aria-hidden="true" /></button>;
          })}
        </nav>
        <div className="mobile-account-extra"><button type="button" onClick={()=>dismiss(()=>{sessionStorage.setItem("imagefind:profile-tab","account");window.history.replaceState({...window.history.state,profileTab:"account"},"");onNavigate("profile");window.dispatchEvent(new Event("imagefind-profile-tab"))})}><Settings/><span>编辑资料</span></button>
          {onOpenRecentSearch&&<button type="button" onClick={()=>dismiss(onOpenRecentSearch)}>近期搜索</button>}
          <button type="button" onClick={() => dismiss(onToggleTheme)}>
            {resolvedDark ? <Moon /> : <Sun />}<span>切换主题</span>
          </button>
          {accessMode === "direct" && <button type="button" className="danger" onClick={() => dismiss(onLogout)}>
            <LogOut /><span>退出登录</span>
          </button>}
        </div>
    </Sheet>}
  </div>;
}
