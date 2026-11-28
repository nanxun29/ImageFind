import nacl from 'tweetnacl';

export type DirectManifest = {
  transport: 'direct'; purpose: 'playback'|'download'; encoding: 'identity'|'rclone-crypt-v1';
  url: string; headers: Record<string,string>; file_name: string; content_type: string;
  plaintext_size: number; ciphertext_size: number; sha256: string|null; refreshable: boolean;
  crypt: null|{data_key_b64:string;header_bytes:number;plaintext_chunk_bytes:number;ciphertext_overhead_bytes:number};
};
export type DirectCheckpoint={nonce:number[]|null;etag:string|null;modified:string|null;observed:boolean};
const BLOCK=65536, OVERHEAD=16;
export function validateManifest(m: DirectManifest): DirectManifest {
  if(m.transport!=='direct'||!['playback','download'].includes(m.purpose))throw new Error('直连清单无效');
  const url=new URL(m.url);
  if(!['http:','https:'].includes(url.protocol)||url.username||url.password)throw new Error('直连地址无效');
  if(!Number.isSafeInteger(m.plaintext_size)||m.plaintext_size<=0||!Number.isSafeInteger(m.ciphertext_size))throw new Error('直连文件长度无效');
  if(m.encoding==='identity'){
    if(m.ciphertext_size!==m.plaintext_size)throw new Error('直连文件长度不一致');
  }else if(m.encoding==='rclone-crypt-v1'){
    const c=m.crypt;
    if(!c||c.header_bytes!==32||c.plaintext_chunk_bytes!==BLOCK||c.ciphertext_overhead_bytes!==OVERHEAD||m.ciphertext_size!==32+m.plaintext_size+Math.ceil(m.plaintext_size/BLOCK)*OVERHEAD)throw new Error('不支持的加密文件格式');
    if(decodeKey(c.data_key_b64).length!==32)throw new Error('解密密钥长度无效');
  }else throw new Error('不支持的直连编码');
  return m;
}
function decodeKey(value:string){return Uint8Array.from(atob(value),c=>c.charCodeAt(0))}
export function blockNonce(initial:Uint8Array,index:number){
  const nonce=new Uint8Array(initial);let carry=index;
  for(let i=0;i<nonce.length&&carry>0;i++){const sum=nonce[i]+carry%256;nonce[i]=sum%256;carry=Math.floor(carry/256)+Math.floor(sum/256)}
  if(carry)throw new Error('加密块序号溢出');return nonce;
}
export function parseRange(value:string|null,size:number):[number,number]{
  if(!value)return [0,size-1];
  const m=/^bytes=(\d*)-(\d*)$/.exec(value);
  if(!m||(!m[1]&&!m[2]))throw new Error('range');
  const start=m[1]?Number(m[1]):Math.max(0,size-Number(m[2]));
  const end=m[1]?(m[2]?Math.min(size-1,Number(m[2])):size-1):size-1;
  if(!Number.isSafeInteger(start)||!Number.isSafeInteger(end)||start<0||start>end||start>=size||(!m[1]&&Number(m[2])===0))throw new Error('range');
  return [start,end];
}

/** Bounded reads, authenticated plaintext, and no server media fallback. */
export class DirectReader {
  manifest:DirectManifest;
  private key:Uint8Array|null;
  private nonce:Uint8Array|null=null;
  private etag:string|null=null;
  private modified:string|null=null;
  private observed=false;
  private refreshed=false;
  private refreshing:Promise<void>|null=null;
  private headerPromise:Promise<void>|null=null;
  private restored=false;
  private cache=new Map<number,Uint8Array>();
  private controller=new AbortController();
  private playbackCache=new Map<number,Uint8Array>();
  private reads=new Map<number,{controller:AbortController;users:number;promise:Promise<Uint8Array>}>();
  private measured=false;
  constructor(manifest:DirectManifest,private refresh:()=>Promise<DirectManifest>,private fetcher:typeof fetch=fetch,checkpoint?:DirectCheckpoint){
    this.manifest=validateManifest(manifest);this.key=manifest.crypt?decodeKey(manifest.crypt.data_key_b64):null;
    if(checkpoint){this.nonce=checkpoint.nonce?new Uint8Array(checkpoint.nonce):null;this.etag=checkpoint.etag;this.modified=checkpoint.modified;this.observed=checkpoint.observed;this.restored=true}
  }
  checkpoint():DirectCheckpoint{return {nonce:this.nonce?Array.from(this.nonce):null,etag:this.etag,modified:this.modified,observed:this.observed}}
  close(){this.controller.abort();this.key?.fill(0);this.nonce?.fill(0);for(const b of this.cache.values())b.fill(0);this.cache.clear();for(const bytes of this.playbackCache.values())bytes.fill(0);this.playbackCache.clear()}
  private async request(start:number,end:number,signal?:AbortSignal,retry=true):Promise<Uint8Array>{
    this.controller.signal.throwIfAborted();signal?.throwIfAborted();
    const abort=new AbortController();
    let timedOut=false;
    let timer:ReturnType<typeof setTimeout>|undefined;
    const deadline=()=>{
      clearTimeout(timer);
      if(this.manifest.purpose==="playback")timer=setTimeout(()=>{timedOut=true;abort.abort()},15000);
    };
    const started=performance.now();
    deadline();
    const cancel=()=>abort.abort();
    this.controller.signal.addEventListener('abort',cancel,{once:true});signal?.addEventListener('abort',cancel,{once:true});
    try{
      const m=this.manifest;
      let response:Response;
      try{const fetcher=this.fetcher;response=await fetcher(m.url,{headers:{...m.headers,Range:`bytes=${start}-${end}`},credentials:'omit',cache:'no-store',referrerPolicy:'no-referrer',signal:abort.signal})}
      catch(e){if(abort.signal.aborted)throw e;throw new Error('无法读取云盘直链，请检查跨域许可、网络和 HTTPS',{cause:e})}
      const headersAt=performance.now();deadline();
      if([401,403,404,410].includes(response.status)&&retry&&(!this.refreshed||this.refreshing)){
        await response.body?.cancel();
        if(!this.refreshing){
          this.refreshed=true;
          this.refreshing=(async()=>{
            const next=validateManifest(await this.refresh());
            if(next.encoding!==m.encoding||next.plaintext_size!==m.plaintext_size||next.ciphertext_size!==m.ciphertext_size||next.sha256!==m.sha256||next.crypt?.data_key_b64!==m.crypt?.data_key_b64)throw new Error('源文件已变化，请重新打开');
            // Without any observed version or encrypted nonce, a refresh cannot
            // safely join old plaintext with bytes from a replacement object.
            if(this.observed&&!this.etag&&!this.modified&&!this.nonce&&!m.sha256)throw new Error('无法确认直链对应同一文件，请重新打开');
            this.manifest=next;
            if(this.nonce){
              const header=await this.request(0,31,signal,false);
              if(!header.slice(8).every((v,i)=>v===this.nonce![i]))throw new Error('加密源文件已变化，请重新打开');
            }
          })();
        }
        clearTimeout(timer);
        await this.refreshing;
        return this.request(start,end,signal,false);
      }
      const total=this.manifest.ciphertext_size;
      const full=response.status===200&&start===0&&end===total-1;
      const range=/^bytes (\d+)-(\d+)\/(\d+)$/.exec(response.headers.get('Content-Range')||'');
      if(!full&&(response.status!==206||!range||Number(range[1])!==start||Number(range[2])!==end||Number(range[3])!==total)){
        await response.body?.cancel();throw new Error('云盘未正确返回 Range，请允许跨域读取 Content-Range');
      }
      const raw=response.headers.get('ETag');const etag=raw?.startsWith('W/')?null:raw;
      const modified=response.headers.get('Last-Modified');
      if(this.observed&&(this.etag!==etag||this.modified!==modified)){await response.body?.cancel();throw new Error('读取期间源文件发生变化，请重新打开')}
      this.observed=true;this.etag=etag;this.modified=modified;
      const expected=end-start+1;const output=new Uint8Array(expected);let offset=0;
      if(!response.body)throw new Error('云盘响应为空');
      const reader=response.body.getReader();
      let firstByte=0;
      try{for(;;){const {done,value}=await reader.read();if(done)break;if(value.length){firstByte ||= performance.now();deadline()}if(offset+value.length>expected)throw new Error('云盘返回了超出范围的数据');output.set(value,offset);offset+=value.length}}
      finally{await reader.cancel().catch(()=>{});reader.releaseLock()}
      if(offset!==expected)throw new Error('云盘读取中断，请重试');
      if(this.manifest.purpose==="playback"&&!this.measured){
        this.measured=true;
        console.debug("playback_range", {headersMs:Math.round(headersAt-started),firstByteMs:Math.round(firstByte-started),bytes:offset});
      }
      return output;
    }catch(error){
      if(timedOut)throw new Error("云盘 15 秒未响应或未返回数据，请重试或切换中转", {cause:error});
      throw error;
    }finally{clearTimeout(timer);this.controller.signal.removeEventListener('abort',cancel);signal?.removeEventListener('abort',cancel)}
  }
  private async header(signal?:AbortSignal){
    if(this.nonce&&!this.restored)return;
    if(!this.headerPromise)this.headerPromise=(async()=>{
      const h=await this.request(0,31,signal);
      if(![82,67,76,79,78,69,0,0].every((v,i)=>h[i]===v))throw new Error('不是有效的 rclone 加密文件');
      if(this.nonce&&!h.slice(8).every((value,index)=>value===this.nonce![index]))throw new Error('加密源文件已变化，请重新打开');
      this.nonce=h.slice(8);this.restored=false;
    })().catch(e=>{this.headerPromise=null;throw e});
    await this.headerPromise;
  }
  private async playbackWindow(index:number,signal?:AbortSignal){
    this.controller.signal.throwIfAborted();signal?.throwIfAborted();
    const cached=this.playbackCache.get(index);
    if(cached){this.playbackCache.delete(index);this.playbackCache.set(index,cached);return cached}
    let entry=this.reads.get(index);
    if(!entry||entry.controller.signal.aborted){
      const controller=new AbortController();
      const start=index*BLOCK*8,end=Math.min(start+BLOCK*8,this.manifest.plaintext_size)-1;
      const promise=this.readRaw(start,end,controller.signal).then(bytes=>{
        controller.signal.throwIfAborted();this.controller.signal.throwIfAborted();
        this.playbackCache.set(index,bytes);
        if(this.playbackCache.size>16)this.playbackCache.delete(this.playbackCache.keys().next().value!);
        return bytes;
      }).finally(()=>{if(this.reads.get(index)?.controller===controller)this.reads.delete(index)});
      entry={controller,users:0,promise};
      this.reads.set(index,entry);
    }
    const shared=entry;
    shared.users++;
    let cancel:()=>void=()=>{};
    try{
      if(!signal)return await shared.promise;
      return await Promise.race([shared.promise,new Promise<never>((_,reject)=>{
        cancel=()=>reject(signal.reason);
        signal.addEventListener("abort",cancel,{once:true});
        if(signal.aborted)cancel();
      })]);
    }finally{
      signal?.removeEventListener("abort",cancel);
      if(--shared.users===0&&this.reads.get(index)===shared)shared.controller.abort();
    }
  }
  async read(start:number,end:number,signal?:AbortSignal):Promise<Uint8Array>{
    if(this.manifest.purpose!=="playback")return this.readRaw(start,end,signal);
    const size=BLOCK*8;
    if(start<0||end<start||end>=this.manifest.plaintext_size||end-start+1>size)throw new Error("读取范围无效");
    const output=new Uint8Array(end-start+1);
    for(let offset=start;offset<=end;){
      const index=Math.floor(offset/size),from=offset%size;
      const bytes=await this.playbackWindow(index,signal);
      const length=Math.min(end-offset+1,bytes.length-from);
      output.set(bytes.subarray(from,from+length),offset-start);
      offset+=length;
    }
    return output;
  }
  private async readRaw(start:number,end:number,signal?:AbortSignal):Promise<Uint8Array>{
    const m=this.manifest;
    if(start<0||end<start||end>=m.plaintext_size||end-start+1>BLOCK*8)throw new Error('读取范围无效');
    if(m.encoding==='identity')return this.request(start,end,signal);
    await this.header(m.purpose==="playback"?undefined:signal);
    const first=Math.floor(start/BLOCK),last=Math.floor(end/BLOCK);
    if(!this.cache.has(first)||!this.cache.has(last)){
      const lastBlock=Math.min(Math.max(last,first+7),Math.floor((m.plaintext_size-1)/BLOCK));
      const finalLength=Math.min(BLOCK,m.plaintext_size-lastBlock*BLOCK);
      const cipher=await this.request(32+first*(BLOCK+OVERHEAD),32+lastBlock*(BLOCK+OVERHEAD)+finalLength+OVERHEAD-1,signal);
      for(let block=first;block<=lastBlock;block++){
        const length=Math.min(BLOCK,m.plaintext_size-block*BLOCK);
        const offset=(block-first)*(BLOCK+OVERHEAD);
        const plain=nacl.secretbox.open(cipher.subarray(offset,offset+length+OVERHEAD),blockNonce(this.nonce!,block),this.key!);
        if(!plain)throw new Error('加密数据认证失败，文件或密钥不正确');
        this.cache.set(block,plain);
      }
      while(this.cache.size>32){const id=this.cache.keys().next().value!;this.cache.get(id)?.fill(0);this.cache.delete(id)}
    }
    // Callers keep each read inside an eight-block window.
    const output=new Uint8Array(end-start+1);let position=start;
    while(position<=end){const block=Math.floor(position/BLOCK);if(!this.cache.has(block))return this.readRaw(start,end,signal);const plain=this.cache.get(block)!;const offset=position%BLOCK;const count=Math.min(plain.length-offset,end-position+1);output.set(plain.subarray(offset,offset+count),position-start);position+=count}
    return output;
  }
}
