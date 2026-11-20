import { mockCompletedSearch } from "./fixtures/search-tasks";
import { readFile } from 'node:fs/promises';
import type { Page } from '@playwright/test';

// Isolated visual fixtures match the approved prototype's content conditions.
// The production client has no dependency on these records or photographs.
const records=[
 ['山野之间','mountains','自然',2538,754,'阿尔卑斯山的清晨'],
 ['在森林里，慢下来','forest','自然',1936,486,'关于自然的声音'],
 ['海边的日落时分','ocean','旅行',1112,362,'夏日海岸影像集'],
 ['城市醒来之前','city','城市',1408,0,'城市观察 · 第三集'],
 ['把周末交给山谷','road','旅行',1674,0,'一段没有目的地的旅程'],
 ['湖光，与远山','lake','自然',2150,0,'湖畔生活手记'],
 ['风经过的地方','desert','旅行',1805,0,'沙漠旅行日记'],
 ['冬日，万物寂静','snow','自然',1243,0,'北境观察'],
] as const;

export async function installRedesignFixtures(page:Page,baseVideos:Array<Record<string,unknown>>) {
 const categories=['自然','旅行','城市'];
 const tagGroups=categories.map((name,index)=>({id:`group-${index}`,name,selection_mode:'multi',sort_order:index,tag_count:1,video_count:records.filter(row=>row[2]===name).length,tags:[{id:`tag-${index}`,group_id:`group-${index}`,group_name:name,selection_mode:'multi',name,ai_enabled:true,ai_method:'visual',ai_description:'',ai_threshold:.28,match_terms:[],video_count:records.filter(row=>row[2]===name).length}]}));
 const rows=baseVideos.map((video,index)=>{const item=records[index];const tag=tagGroups[categories.indexOf(item[2])].tags[0];return {...video,title:item[0],display_name:`${item[0]}.mp4`,thumbnail_url:`/api/v1/frames/design-${index}/thumbnail`,duration_ms:item[3]*1000,progress_ms:item[4]*1000,created_at:`2026-09-${30-index}T10:00:00Z`,catalog_code:'',actors:[],tags:[item[2]],tag_items:[tag],description:item[5],source_name:'本地媒体库',favorited:[0,5].includes(index)}});
 const sets=[{name:'山野来信',description:'在山与林之间，找回自己的节奏。',ids:[0,1,5,7],cover:1},{name:'沿途的风景',description:'把每一次出发，都好好收藏。',ids:[2,4,6],cover:2},{name:'日常的切片',description:'平凡日子里，也有值得重看的瞬间。',ids:[3],cover:3}];
 const collections=sets.map((item,index)=>({id:`collection-${index+1}`,name:item.name,description:item.description,video_count:item.ids.length,duration_ms:item.ids.reduce((sum,id)=>sum+records[id][3]*1000,0),thumbnail_url:rows[item.cover].thumbnail_url}));
 const json=(body:unknown)=>({contentType:'application/json',body:JSON.stringify(body)});
 await page.route('**/api/v1/frames/design-*/thumbnail',async route=>{const id=Number(new URL(route.request().url()).pathname.match(/design-(\d+)/)?.[1]);await route.fulfill({contentType:'image/jpeg',body:await readFile(`../prototype/web-redesign/assets/${records[id][1]}.jpg`)})});
 await page.route('**/api/v1/videos?*',route=>{const p=new URL(route.request().url()).searchParams;let items=rows;if(p.get('continue_only'))items=items.filter(v=>v.progress_ms>0);if(p.get('favorite'))items=items.filter(v=>v.favorited);if(p.get('tag_ids'))items=items.filter(v=>v.tag_items.some(t=>t.id===p.get('tag_ids')));if(!p.get('continue_only')&&p.get('sort')!=='last_played')items=[...items].sort((a,b)=>String(b.created_at).localeCompare(String(a.created_at)));return route.fulfill(json(items.slice(Number(p.get('offset')||0),Number(p.get('offset')||0)+Number(p.get('limit')||200))))});
 await page.route('**/api/v1/home**',route=>route.fulfill(json({video_count:8,updated_at:'2026-10-04T10:00:00Z',recent:{id:'recent',title:'最近添加',total:8,items:(page.viewportSize()?.width||1440)<=720?rows:[...rows.slice(3),...rows.slice(0,3)]},collections:{total:3,items:collections},categories:[],people:[],unorganized:null})));
 await mockCompletedSearch(page,route=>route.fulfill(json({items:rows.slice(0,3).map((video,index)=>({frame_id:`design-result-${index}`,video_id:video.id,display_name:video.title,thumbnail_url:video.thumbnail_url,timestamp_ms:[754000,486000,362000][index],segment_start_ms:[754000,486000,362000][index],segment_end_ms:[760000,492000,368000][index],source_name:'本地媒体库',match_sources:['semantic','subtitle'],score:.94-index*.03,match_details:[{type:'subtitle',text:'自然中的片刻',start_ms:[754000,486000,362000][index],end_ms:[760000,492000,368000][index]}]})),next_cursor:null,total_candidates:3})));
 await page.route('**/api/v1/collections',route=>route.request().method()==='GET'?route.fulfill(json(collections)):route.fallback());
 await page.route('**/api/v1/collections/collection-*',route=>{const path=new URL(route.request().url()).pathname;const index=Number(path.match(/collection-(\d+)$/)?.[1])-1;if(index<0||!sets[index])return route.fallback();return route.fulfill(json({...collections[index],videos:sets[index].ids.map(id=>rows[id])}))});
 await page.route('**/api/v1/tag-groups',route=>route.fulfill(json(tagGroups)));
 await page.route('**/api/v1/profile',route=>route.fulfill(json({nickname:'我的影像空间',avatar:{text:'N',color:'#e5edff',accent:'#e5edff'},role:'administrator',counts:{favorites:2,likes:1,history:3,continue_watching:3}})));
 await page.route('**/api/v1/sources',route=>route.fulfill(json([{id:'source-1',kind:'local',name:'本地媒体库',status:'idle',enabled:true,config:{path:'/media',writable:true}}])));
 await page.route('**/api/v1/actors',route=>route.fulfill(json([])));
 const people=Array.from({length:4},(_,index)=>({id:`design-person-${index}`,name:`人物 ${index+1}`,face_count:12-index*2,video_count:3,hidden:false,thumbnail_url:null}));
 await page.route('**/api/v1/people',route=>route.fulfill(json(people)));
 await page.route('**/api/v1/people/page?*',route=>route.fulfill(json({items:people,next_cursor:null})));
 await page.route('**/api/v1/actors/page?*',route=>route.fulfill(json({items:[],next_cursor:null})));
 await page.route('**/api/v1/people/design-person-*',route=>{
  const id=new URL(route.request().url()).pathname.split('/').at(-1);return route.fulfill(json(people.find(person=>person.id===id)));
 });
 await page.route('**/api/v1/people/design-person-*/videos/page?*',route=>route.fulfill(json({items:rows.slice(0,3),next_cursor:null})));
 await page.route('**/api/v1/people/design-person-*/reference-samples',route=>route.fulfill(json({items:[]})));
 await page.route('**/api/v1/people/design-person-*/faces?*',route=>route.fulfill(json(rows.slice(0,3).map((video,index)=>({id:`design-face-${index}`,video_id:video.id,video_title:video.title,timestamp_ms:index*30000,thumbnail_url:video.thumbnail_url})))));
 await page.route('**/api/v1/people/design-person-*/faces',route=>route.fulfill(json(rows.slice(0,3).map((video,index)=>({id:`design-face-${index}`,video_id:video.id,video_title:video.title,timestamp_ms:index*30000,thumbnail_url:video.thumbnail_url})))));
 await page.route('**/api/v1/videos/video-*',route=>{const id=new URL(route.request().url()).pathname.match(/\/videos\/(video-\d+)$/)?.[1];const video=rows.find(row=>row.id===id);return video?route.fulfill(json(video)):route.fallback()});
 await page.route('**/api/v1/jobs?*',route=>route.fulfill(json({items:[
  {id:'design-job-1',kind:'index_video',lane:'ai',status:'running',progress:.63,message:'正在识别画面中的场景与文字',video_title:'山野之间',source_name:'本地媒体库',attempts:1,created_at:'2026-10-04T06:32:00Z'},
  {id:'design-job-2',kind:'scan_source',lane:'scan',status:'failed',progress:0,error:'无法连接媒体来源',source_name:'WebDAV',attempts:1,created_at:'2026-10-04T06:25:00Z'},
  {id:'design-job-3',kind:'index_video',lane:'ai',status:'queued',progress:0,message:'等待识别任务开始',video_title:'湖光，与远山',source_name:'本地媒体库',attempts:1,created_at:'2026-10-04T06:20:00Z'},
 ],page:1,page_size:10,total:3,pages:1,retryable_failed_count:1})));
 return {rows,collections};
}
