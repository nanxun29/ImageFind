/** Progress toward a short, contiguous playback buffer, never whole-file download. */
export function playbackBufferPercent(position:number,duration:number,ranges:ReadonlyArray<{start:number;end:number}>):number {
 if(!Number.isFinite(position)||position<0)return 0;
 const remaining=Number.isFinite(duration)&&duration>0?Math.max(0,duration-position):3;
 if(remaining<=0)return 0;
 const target=Math.min(3,remaining);
 let end=position;
 for(const range of [...ranges].sort((a,b)=>a.start-b.start)){
  if(!Number.isFinite(range.start)||!Number.isFinite(range.end))continue;
  if(range.start<=end+.05&&range.end>position)end=Math.max(end,range.end);
 }
 return Math.min(99,Math.max(0,Math.floor((end-position)/target*100)));
}
