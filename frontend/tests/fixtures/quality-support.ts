import type {Page} from '@playwright/test';

const videos=Array.from({length:80},(_,i)=>({id:`v${i}`,source_id:'s',source_name:'云盘',source_kind:'webdav',source_mode:'direct',title:`测试视频 ${i}`,display_name:`v${i}.mp4`,duration_ms:120000,progress_ms:0,completed:false,available:true,width:1920,height:1080,size_bytes:1000,actors:[],tags:[],tag_items:[],collection_id:'c',playback_url:`/api/v1/videos/v${i}/stream`,download_url:`/api/v1/videos/v${i}/download`}));
const collection={id:'c',name:'测试合集',video_count:3,duration_ms:360000,description:'按合集顺序播放'};
export async function fixtures(page:Page,autoplay=false,mockMedia=true){
  if(mockMedia)await page.addInitScript(()=>{
    if(window.MediaSource)MediaSource.isTypeSupported=()=>false;
    const states=new WeakMap<HTMLMediaElement,{paused:boolean,time:number,src:string}>();
    const state=(v:HTMLMediaElement)=>{if(!states.has(v))states.set(v,{paused:true,time:0,src:''});return states.get(v)!};
    Object.defineProperties(HTMLMediaElement.prototype,{
      src:{configurable:true,get(){return state(this).src},set(value:string){state(this).src=new URL(value,location.href).toString()}},
      paused:{configurable:true,get(){return state(this).paused}},
      duration:{configurable:true,get(){return 120}},
      currentTime:{configurable:true,get(){return state(this).time},set(value:number){state(this).time=value}},
    });
    HTMLMediaElement.prototype.load=function(){state(this).time=0;queueMicrotask(()=>{this.dispatchEvent(new Event('loadedmetadata'));this.dispatchEvent(new Event('canplay'))})};
    HTMLMediaElement.prototype.play=function(){state(this).paused=false;this.dispatchEvent(new Event('play'));this.dispatchEvent(new Event('playing'));return Promise.resolve()};
    HTMLMediaElement.prototype.pause=function(){state(this).paused=true;this.dispatchEvent(new Event('pause'))};
  });
  const writes:{path:string;body:unknown}[]=[];
  await page.route('**/api/v1/**',route=>{
    const url=new URL(route.request().url()),p=url.pathname.replace(/^.*\/api\/v1/,'');let data:unknown=[];
    if(['POST','PATCH'].includes(route.request().method()))writes.push({path:p,body:route.request().postDataJSON()});
    if(p==='/status')data={configured:true,access_mode:'direct'};
    else if(p==='/auth/me')data={csrf:'test'};
    else if(p==='/home')data={video_count:80,recent:{id:'recent',title:'最近添加',total:80,items:videos.slice(0,10)},collections:{total:1,items:[collection]},categories:[],people:[],unorganized:null};
    else if(/^\/(?:videos|media)\/v\d+$/.test(p))data=videos.find(v=>p.endsWith(`/${v.id}`));
    else if(p==='/videos'||p==='/media'){const offset=Number(url.searchParams.get('offset')||0),limit=Number(url.searchParams.get('limit')||24);data=videos.slice(offset,offset+limit)}
    else if(p==='/people/page'||p==='/actors/page')data={items:[],next_cursor:null};
    else if(p==='/profile')data={nickname:'验收',avatar:{text:'N',color:'#2463eb'}};
    else if(p==='/preferences')data={theme:'system',autoplay,mask_covers:false,home_video_columns:2,upload_paths:{}};
    else if(p==='/jobs')data={items:[],page:1,page_size:10,total:0,pages:1,retryable_failed_count:0};
    else if(p==='/jobs/queue/summary')data={queues:{ai:{running:0,queued:0,failed:0},scan:{running:0,queued:0,failed:0}},pending_videos:0,unavailable_components:[]};
    else if(p==='/activity')data={items:[],unread:0};
    else if(p==='/collections')data=[collection];
    else if(p==='/collections/c')data={...collection,videos:videos.slice(0,3)};
    else if(p==='/tag-groups')data=[{id:'g',name:'类型',selection_mode:'single',tags:[{id:'t1',name:'旅行'},{id:'t2',name:'生活'}]}];
    else if(/\/direct-access$/.test(p))data={transport:'direct',purpose:'playback',url:'https://media.example.test/clip.mp4',encoding:'identity',headers:{},file_name:'clip.mp4',content_type:'video/mp4',plaintext_size:1000,ciphertext_size:1000,sha256:null,refreshable:true,crypt:null};
    else if(/\/cover\/pending$/.test(p))data={};
    else if(/\/cover\/candidates$/.test(p))data={items:[{frame_id:'f1',timestamp_ms:1000,thumbnail_url:'/candidate.svg',person_count:1},{frame_id:'f2',timestamp_ms:2000,thumbnail_url:'/candidate.svg',person_count:2}],next_after_ms:null};
    else if(/^\/videos\/v\d+$/.test(p))data=videos[Number(p.split('/').at(-1)!.slice(1))];
    return route.fulfill({json:data});
  });
  await page.route('**/candidate.svg',route=>route.fulfill({contentType:'image/svg+xml',body:'<svg xmlns="http://www.w3.org/2000/svg" width="160" height="90"><rect width="160" height="90" fill="#657184"/></svg>'}));
  return writes;
}
