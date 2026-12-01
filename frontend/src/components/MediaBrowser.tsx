import {openMediaDeletion} from './MediaDeletionDialog';
import {isImageMedia} from "../media";
import {useLongPress} from '../hooks/useLongPress';
import {VideoOrganizeDialog} from './ui/VideoOrganizeDialog';
import {AutoLoadMore} from './ui/AutoLoadMore';
import {MediaCover} from "./ui/MediaCover";
import { useCallback, useEffect, useRef, useState, type ReactNode } from 'react';
import { Bookmark, Film, Folder, Grid2X2, List, MoreVertical, Play, Plus, RefreshCw, SlidersHorizontal } from "./ui/Icons";
import { api } from '../api';
import type { Source, TagGroup, Video } from '../types/models';
import { useIsMobile } from '../hooks/useMediaQuery';
import { MOBILE_PANEL_EVENT } from './MobileShell';
import { Select } from './ui/Select';
import { Sheet } from './ui/Sheet';

const duration=(n?:number)=>n?`${Math.floor(n/60000)}:${String(Math.floor(n/1000)%60).padStart(2,'0')}`:'时长未知';
const title=(v:Video)=>v.title||v.display_name;
// 原型媒体卡的元信息行是「分类 · 月日 · 分辨率」（app.js L105 的 mediaCard）。
const resolution=(v:Video)=>v.width?v.width>=3800?'4K':v.width>=1900?'1080p':`${v.width}px`:'';
const dateLabel=(v:Video)=>{if(!v.created_at)return '';const d=new Date(v.created_at);return Number.isFinite(d.getTime())?`${d.getMonth()+1}月${String(d.getDate()).padStart(2,'0')}日`:''};
const metaLine=(v:Video)=>[v.tag_items[0]?.name||v.source_name,dateLabel(v),resolution(v)].filter(Boolean).join(' · ');
function Cover({video}:{video:Video}){return <MediaCover src={video.thumbnail_url||video.preview_url} title={title(video)}/>;}
export function MediaBrowser({active=true,sources,groups,tagId,onTag,onPlay,masked,onManage,onUpload,onChanged,onMessage,tagActions}:{tagActions?:ReactNode;active?:boolean;sources:Source[];groups:TagGroup[];tagId:string;onTag:(id:string)=>void;onPlay:(v:Video,queue?:Video[])=>void;masked:boolean;onManage:()=>void;onUpload:()=>void;onChanged:()=>void;onMessage:(message:string,error?:boolean)=>void}){
  const [mediaType,setMediaType]=useState<"all"|"image"|"video">("all");
  const [organized,setOrganized]=useState('');
  const [organize,setOrganize]=useState<{video:Video;kind:'tags'|'collection'}|null>(null);
  const mobile=useIsMobile(),[views,setViews]=useState(()=>{try{return JSON.parse(localStorage.getItem('imagefind:library-views')||'{}') as {desktop?:string;mobile?:string}}catch{return {desktop:'grid',mobile:'grid'}}}),view=views[mobile?'mobile':'desktop']||'grid';
  const [sort,setSort]=useState(()=>{try{return sessionStorage.getItem('imagefind:library-sort')||'added'}catch{return 'added'}}),[source,setSource]=useState(()=>{try{return sessionStorage.getItem('imagefind:library-source')||''}catch{return ''}}),[items,setItems]=useState<Video[]>([]),[busy,setBusy]=useState(false),[error,setError]=useState(''),[more,setMore]=useState(false),[batch,setBatch]=useState(false),[selected,setSelected]=useState<string[]>([]),[panel,setPanel]=useState(false),[filtersOpen,setFiltersOpen]=useState(false),[menu,setMenu]=useState<Video|null>(null),[saving,setSaving]=useState(false);
  const root=useRef<HTMLElement>(null);
  const longPress=useLongPress<Video>(setMenu,batch);
  useEffect(()=>{try{sessionStorage.setItem('imagefind:library-sort',sort);sessionStorage.setItem('imagefind:library-source',source)}catch{/* private mode */}},[sort,source]);
  const [retryAppend,setRetryAppend]=useState(false);
  const sequence=useRef(0),offset=useRef(0),cursor=useRef<string|null>(null),legacy=useRef(false),appending=useRef(false),pageSize=24;
  const fetchPage=useCallback(async(append=false)=>{if(append&&appending.current)return;appending.current=append;const ticket=++sequence.current;setRetryAppend(append);setBusy(true);setError('');const params=new URLSearchParams({media_type:mediaType,sort,limit:String(pageSize),offset:String(append?offset.current:0)});if(organized)params.set('organized',organized);if(tagId)params.set('tag_ids',tagId);if(source)params.set('source_id',source);try{let next:Video[],hasMore:boolean,nextCursor:string|null=null;
      if(!append){cursor.current=null;legacy.current=false}
      if(append&&cursor.current)params.set('cursor',cursor.current);
      params.delete('offset');
      if(!legacy.current){
        try{
          const page=await api<{items:Video[];next_cursor:string|null}>(`/media/page?${params}`);
          if(!Array.isArray(page.items))throw Object.assign(new Error('服务器不支持游标分页'),{status:404});
          next=page.items;nextCursor=page.next_cursor;hasMore=Boolean(page.next_cursor);
        }catch(reason){
          if(![404,405].includes((reason as {status?:number}).status||0))throw reason;
          params.delete('cursor');params.set('offset',String(append?offset.current:0));
          next=await api<Video[]>(`/media?${params}`);hasMore=next.length===pageSize;
          if(ticket===sequence.current)legacy.current=true;
        }
      }else{
        params.delete('cursor');params.set('offset',String(append?offset.current:0));
        next=await api<Video[]>(`/media?${params}`);hasMore=next.length===pageSize;
      }
      if(ticket!==sequence.current)return;cursor.current=nextCursor;offset.current=(append?offset.current:0)+next.length;setItems(old=>append?[...old,...next.filter(n=>!old.some(o=>o.id===n.id))]:next);setMore(hasMore)}catch(e){if(ticket===sequence.current)setError((e as Error).message)}finally{if(ticket===sequence.current){setBusy(false);appending.current=false}}},[sort,source,tagId,mediaType,organized]);
  useEffect(()=>{setSelected([]);void fetchPage();const requests=sequence;return()=>{requests.current++}},[fetchPage]);
  useEffect(()=>{if(!active){setPanel(false);setBatch(false);setSelected([]);return}const open=()=>setPanel(true);window.addEventListener(MOBILE_PANEL_EVENT,open);return()=>window.removeEventListener(MOBILE_PANEL_EVENT,open)},[active]);
  useEffect(()=>{const changed=async(event:Event)=>{const id=(event as CustomEvent<{videoId:string}>).detail.videoId;try{const next=await api<Video>(`/videos/${id}`);setItems(rows=>rows.map(v=>v.id===id?next:v))}catch{/* preserve list on refresh failure */}};window.addEventListener('imagefind-video-organized',changed);return()=>window.removeEventListener('imagefind-video-organized',changed)},[]);
  const changeView=(value:string)=>{const next={...views,[mobile?'mobile':'desktop']:value};setViews(next);try{localStorage.setItem('imagefind:library-views',JSON.stringify(next))}catch{/* private mode */}};
  async function save(video:Video){if(saving)return;setSaving(true);try{await api(`/videos/${video.id}/state`,{method:'PATCH',body:JSON.stringify({favorited:!video.favorited})});setItems(rows=>rows.map(v=>v.id===video.id?{...v,favorited:!video.favorited}:v));setMenu(null);onChanged()}catch(e){onMessage((e as Error).message,true)}finally{setSaving(false)}}
  async function batchSave(){
    setSaving(true);
    const succeeded:string[]=[],failed:string[]=[];
    // The existing bulk endpoint supports removal only; add favorites with the real per-video API.
    for(const id of selected){try{await api(`/videos/${id}/state`,{method:'PATCH',body:JSON.stringify({favorited:true})});succeeded.push(id)}catch{failed.push(id)}}
    setItems(rows=>rows.map(v=>succeeded.includes(v.id)?{...v,favorited:true}:v));setSelected(failed);setBatch(failed.length>0);setSaving(false);
    if(succeeded.length)onChanged();onMessage(failed.length?`已收藏 ${succeeded.length} 部，${failed.length} 部失败，请重试。`:`已收藏 ${succeeded.length} 项媒体`,failed.length>0);
  }
  // 原型的分类分段是 tabs(['全部','自然','旅行','城市'])（app.js L105）。
  // 正式版的分类必须来自真实数据：每个标签组给一个入口，点它按该组的首个标签过滤。
  // 原型里那三个固定演示分类不迁移。
  const categoryTabs = groups
    .flatMap(group => group.tags.filter(tag=>tag.video_count>0).map(tag => ({ label: tag.name, tagId: tag.id })))
    .slice(0,3);
  const activeCategory = !tagId ? '全部' : categoryTabs.find(item => item.tagId === tagId)?.label ?? '';
  // 原型（app.js L105）的工具栏只有**一行**：左侧分类分段、右侧排序与视图切换，
  // 「批量选择」在最右。正式版多出来的「来源」筛选收进右侧的筛选按钮里，
  // 不再像先前那样把工具栏撑成两行（连标签文案都另起一行）。
  const sourceFilter=<label className="browser-source"><span>来源</span><Select aria-label="媒体来源" value={source} onChange={e=>setSource(e.target.value)}><option value="">全部来源</option>{sources.map(s=><option key={s.id} value={s.id}>{s.name}</option>)}</Select></label>;
  const categoryTabsNode=categoryTabs.length>0?<div className="filter-tabs" role="group" aria-label="分类浏览"><button type="button" className={activeCategory==='全部'?'active':''} aria-pressed={activeCategory==='全部'} onClick={()=>onTag('')}>全部</button>{categoryTabs.map(item=><button key={item.tagId} type="button" className={activeCategory===item.label?'active':''} aria-pressed={activeCategory===item.label} onClick={()=>onTag(item.tagId)}>{item.label}</button>)}</div>:null;
  const sortSelect=<label className="browser-sort"><span className="sr-only">排序</span><Select aria-label="媒体排序" value={sort} onChange={e=>setSort(e.target.value)}><option value="added">最近添加</option><option value="updated">最近更新</option><option value="last_played">最近观看</option></Select></label>;
  const viewToggle=<div className="browser-view" role="group" aria-label="资料库视图"><button type="button" aria-pressed={view==='grid'} onClick={()=>changeView('grid')}><Grid2X2/>{mobile?'双列':'网格'}</button><button type="button" aria-pressed={view==='single'} onClick={()=>changeView('single')}><List/>单列</button></div>;
  const batchToggle=<button type="button" className="secondary browser-batch-toggle" onClick={()=>{setBatch(!batch);setSelected([]);setPanel(false)}}>{batch?'完成选择':'批量选择'}</button>;
  const filterToggle=<button type="button" className={`icon-button browser-filter-toggle${filtersOpen||source||organized?' active':''}`} aria-expanded={filtersOpen} aria-label="按媒体来源筛选" onClick={()=>setFiltersOpen(value=>!value)}><SlidersHorizontal/></button>;
  const controls=<><Select aria-label="媒体类型" value={mediaType} onChange={event=>setMediaType(event.target.value as "all"|"image"|"video")}><option value="all">全部媒体</option><option value="image">图片</option><option value="video">视频</option></Select>{categoryTabsNode}{filterToggle}{filtersOpen&&<>{sourceFilter}<Select aria-label="整理状态" value={organized} onChange={event=>setOrganized(event.target.value)}><option value="">全部整理状态</option><option value="false">待整理</option><option value="true">已整理</option></Select></>}{sortSelect}{viewToggle}{batchToggle}{mobile&&<button type="button" className="secondary" onClick={()=>{setPanel(false);onManage()}}>管理来源</button>}</>;
  return <section ref={root} className="media-browser">{mobile&&<h1 className="sr-only">资料库</h1>}<header className="browser-heading"><div><h1>资料库</h1></div><div className="page-heading-actions"><button type="button" className="secondary" onClick={onManage}><Folder/>媒体来源</button><button type="button" className="primary" onClick={onUpload}><Plus/>添加媒体</button></div></header>
    {/* 原型（app.js L105）在页头下方有一条 `.source-strip`：品牌图标 + 媒体库名 +
        「N 项媒体 · M 个媒体来源」+ 右侧「管理来源 →」。 */}
    {tagActions}

    {!mobile&&<div className="browser-toolbar">{controls}</div>}{panel&&<Sheet title="筛选与管理" onClose={()=>setPanel(false)}><div className="browser-filters">{controls}</div></Sheet>}{batch&&<div className="browser-batch"><span>已选 {selected.length} 项</span><button type="button" className="secondary" onClick={()=>{setBatch(false);setSelected([])}}>完成</button><button className="secondary" onClick={()=>setSelected(items.map(v=>v.id))}>全选当前列表</button>{selected.length>0&&<><button className="primary" disabled={saving} onClick={()=>void batchSave()}>加入收藏</button><button className="danger-text" disabled={saving} onClick={()=>openMediaDeletion(selected.map(id=>({kind:"video",id})),()=>{setSelected([]);void fetchPage(false);onChanged()})}>删除所选媒体</button></>}</div>}{error&&<div className="error banner" role="alert"><span>{retryAppend?"加载下一页失败":"读取失败"}<details><summary>详情</summary>{error}</details></span></div>}
    <div className={`browser-grid ${view==='single'?'browser-single':''} ${masked?'masked':''}`}>{items.map(video=><article key={video.id} className="browser-card" {...longPress(video)}>{batch&&<label className="browser-select"><input type="checkbox" checked={selected.includes(video.id)} aria-label={`选择 ${title(video)}`} onChange={e=>setSelected(ids=>e.target.checked?[...ids,video.id]:ids.filter(id=>id!==video.id))}/></label>}<button type="button" className="browser-cover" aria-label={`${isImageMedia(video)?"查看图片":"播放"} ${title(video)}`} onClick={()=>onPlay(video,items)}><Cover video={video}/>{!!video.duration_ms&&<span className="duration">{duration(video.duration_ms)}</span>}</button><div className="browser-info"><button type="button" className="browser-title" onClick={()=>onPlay(video,items)}><h3>{title(video)}</h3></button>{(!mobile||view==='single')&&<><p>{view==='single'?metaLine(video):metaLine(video)}{view==='single'&&!isImageMedia(video)?` · ${duration(video.duration_ms)}`:''}</p>{view==='single'&&video.description&&<p className="browser-description">{video.description}</p>}<div className="browser-actions">{view==='single'&&<button className="primary" onClick={()=>onPlay(video,items)}><Play/>{isImageMedia(video)?"查看图片":"播放"}</button>}<button className="secondary" aria-label={`${video.favorited?'取消收藏':'收藏'} ${title(video)}`} aria-pressed={video.favorited} disabled={saving} onClick={()=>void save(video)}><Bookmark/>{view==='single'?(video.favorited?'已收藏':'收藏'):null}</button><button className="icon-button" aria-label={`${title(video)}的更多操作`} onClick={()=>setMenu(video)}><MoreVertical/></button></div></>}</div></article>)}</div>{busy&&!mobile&&<p className="browser-loading" role="status"><RefreshCw className="spin"/>正在读取媒体…</p>}{!busy&&!error&&!items.length&&<div className="empty"><Film/><h3>没有符合条件的媒体</h3><button className="secondary" onClick={()=>{if(tagId||source||organized){onTag('');setSource('');setOrganized('')}else onUpload()}}>{tagId||source||organized?"清除筛选":"上传媒体"}</button></div>}<AutoLoadMore active={active} hasMore={more} busy={busy} error={error} showEnd={items.length>0} onLoad={()=>fetchPage(error?retryAppend:true)}/>{menu&&<Sheet title={title(menu)} onClose={()=>setMenu(null)}><div className="browser-filters"><button className="primary" onClick={()=>{setMenu(null);onPlay(menu)}}><Play/>{isImageMedia(menu)?"查看图片":"播放"}</button><button className="secondary" disabled={saving} onClick={()=>void save(menu)}><Bookmark/>{menu.favorited?'取消收藏':'加入收藏'}</button><button className="secondary" onClick={()=>{setOrganize({video:menu,kind:'tags'});setMenu(null)}}>加入分类</button><button className="secondary" onClick={()=>{setOrganize({video:menu,kind:'collection'});setMenu(null)}}>加入合集</button><button className="danger-text" onClick={()=>{openMediaDeletion([{kind:"video",id:menu.id}],()=>{void fetchPage(false);onChanged()});setMenu(null)}}>删除媒体…</button></div></Sheet>}{organize&&<VideoOrganizeDialog video={organize.video} kind={organize.kind} onClose={()=>setOrganize(null)} onSaved={()=>{onChanged();onMessage('整理已完成')}}/>}{mobile&&<button className="sr-only" onClick={()=>setPanel(true)}><SlidersHorizontal/>筛选与管理</button>}</section>;
}
