import {test,expect} from '@playwright/test';
import nacl from 'tweetnacl';
import {DirectReader,blockNonce,parseRange,type DirectManifest} from '../src/directProtocol';
const key=Uint8Array.from({length:32},(_,i)=>i);
const nonce=Uint8Array.from({length:24},(_,i)=>255-i);
const plain=Uint8Array.from({length:65536*11+173},(_,i)=>i*37%256);
function encrypted(){
 const chunks=[Uint8Array.from([82,67,76,79,78,69,0,0,...nonce])];
 for(let start=0;start<plain.length;start+=65536)chunks.push(nacl.secretbox(plain.slice(start,start+65536),blockNonce(nonce,start/65536),key));
 return Buffer.concat(chunks);
}
function manifest(bytes:Uint8Array,crypt=true):DirectManifest{return {transport:'direct',purpose:'download',encoding:crypt?'rclone-crypt-v1':'identity',url:'https://cloud.example/file',headers:{},file_name:'测试.mp4',content_type:'video/mp4',plaintext_size:plain.length,ciphertext_size:bytes.length,sha256:null,refreshable:true,crypt:crypt?{data_key_b64:Buffer.from(key).toString('base64'),header_bytes:32,plaintext_chunk_bytes:65536,ciphertext_overhead_bytes:16}:null}}
function fetchBytes(bytes:Uint8Array,alter?:(response:Response,start:number)=>Response):typeof fetch{return (async(_url,options)=>{
 options?.signal?.throwIfAborted();
 const range=new Headers(options?.headers).get('Range')!;const [start,end]=range.slice(6).split('-').map(Number);
 const response=new Response(bytes.slice(start,end+1),{status:206,headers:{'Content-Range':`bytes ${start}-${end}/${bytes.length}`,ETag:'"version1"'}});
 return alter?alter(response,start):response;
}) as typeof fetch}
test('decrypts cross-block reads, the final block and arbitrary seeks',async()=>{
 const bytes=encrypted(),m=manifest(bytes);const reader=new DirectReader(m,async()=>m,fetchBytes(bytes));
 for(const [start,end]of [[0,31],[65530,65550],[plain.length-173,plain.length-1],[390001,450000],[1,524288]])expect(Buffer.from(await reader.read(start,end))).toEqual(Buffer.from(plain.slice(start,end+1)));
 reader.close();await expect(reader.read(0,10)).rejects.toThrow();
});
test('rejects tampering, wrong keys, invalid headers and malformed ranges',async()=>{
 for(const mode of ['tampered','key','header','range']){
  const bytes=encrypted();const m=manifest(bytes);
  if(mode==='tampered')bytes[55]^=1;
  if(mode==='key')m.crypt!.data_key_b64=Buffer.alloc(32).toString('base64');
  if(mode==='header')bytes[0]=0;
  const reader=new DirectReader(m,async()=>m,fetchBytes(bytes,response=>{if(mode==='range')response.headers.set('Content-Range',`bytes 1-32/${bytes.length}`);return response}));
  await expect(reader.read(0,50)).rejects.toThrow();reader.close();
 }
});
test('refreshes one expired link and rejects replacement object changes',async()=>{
 const bytes=encrypted(),m=manifest(bytes);let refreshes=0,requests=0;
 const reader=new DirectReader(m,async()=>{refreshes++;return {...m,url:'https://cloud.example/fresh'}},(async(url,init)=>{requests++;if(String(url).endsWith('/file'))return new Response(null,{status:403});return fetchBytes(bytes)(url,init)}) as typeof fetch);
 expect(Buffer.from(await reader.read(65530,65550))).toEqual(Buffer.from(plain.slice(65530,65551)));expect(refreshes).toBe(1);expect(requests).toBe(3);reader.close();
 const replaced=new DirectReader(m,async()=>({...m,plaintext_size:m.plaintext_size+1,ciphertext_size:m.ciphertext_size+1}),async()=>new Response(null,{status:403}));
 await expect(replaced.read(0,4)).rejects.toThrow('源文件已变化');replaced.close();
});
test('rejects version changes and aborts without server fallback',async()=>{
 const bytes=encrypted(),m=manifest(bytes);let changed=false;
 const reader=new DirectReader(m,async()=>m,fetchBytes(bytes,r=>{if(changed)r.headers.set('ETag','"new-version"');return r}));
 await reader.read(0,20);changed=true;await expect(reader.read(65536*9,65536*9+4)).rejects.toThrow('源文件发生变化');
 reader.close();
 const abort=new AbortController();abort.abort();const stopped=new DirectReader(m,async()=>m,fetchBytes(bytes));await expect(stopped.read(0,20,abort.signal)).rejects.toThrow();stopped.close();
});
test('plain byte ranges and HTTP suffix/unsatisfied ranges',async()=>{
 const m=manifest(plain,false),reader=new DirectReader(m,async()=>m,fetchBytes(plain));expect(Buffer.from(await reader.read(70000,70020))).toEqual(Buffer.from(plain.slice(70000,70021)));reader.close();
 expect(parseRange('bytes=-10',100)).toEqual([90,99]);expect(parseRange('bytes=30-',100)).toEqual([30,99]);expect(parseRange('bytes=30-300',100)).toEqual([30,99]);for(const range of ['bytes=100-','bytes=-0','bytes=1-0','bytes=1-2,4-5'])expect(()=>parseRange(range,100)).toThrow();
});

test('recovered encrypted sessions recheck the pinned nonce before new bytes',async()=>{
 const bytes=encrypted(),m=manifest(bytes);const first=new DirectReader(m,async()=>m,fetchBytes(bytes));await first.read(0,10);
 const checkpoint=first.checkpoint();first.close();const replaced=bytes.slice();replaced[8]^=1;
 const recovered=new DirectReader(m,async()=>m,fetchBytes(replaced),checkpoint);
 await expect(recovered.read(65536*9,65536*9+10)).rejects.toThrow('加密源文件已变化');recovered.close();
});

for (const crypt of [false, true]) {
 test(`playback reuses a cached window and shares overlapping Range reads (encrypted=${crypt})`,async()=>{
  const bytes=crypt?encrypted():plain;
  const m={...manifest(bytes,crypt),purpose:'playback' as const};
  const starts:number[]=[];
  const reader=new DirectReader(m,async()=>m,fetchBytes(bytes,(response,start)=>{
    starts.push(start);return response;
  }));
  const cancelled=new AbortController();
  const old=reader.read(70000,71000,cancelled.signal);
  const current=reader.read(70500,72000);
  cancelled.abort();
  await expect(old).rejects.toThrow();
  expect(await current).toEqual(plain.slice(70500,72001));
  const count=starts.length;
  expect(count).toBe(crypt?2:1);
  expect(await reader.read(70000,71000)).toEqual(plain.slice(70000,71001));
  expect(starts).toHaveLength(count);
  await reader.read(65536*9,65536*9+10);
  expect(starts).toHaveLength(count+1);
  reader.close();
 });
}

test('playback aborts when a Range body stops sending bytes',async()=>{
 const m={...manifest(plain,false),purpose:'playback' as const};
 const reader=new DirectReader(m,async()=>m,async(_url,init)=>{
  const [start,end]=new Headers(init?.headers).get('Range')!.slice(6).split('-').map(Number);
  const body=new ReadableStream<Uint8Array>({
   start(controller){
    controller.enqueue(plain.slice(start,start+1));
    init?.signal?.addEventListener('abort',()=>controller.error(init.signal?.reason),{once:true});
   },
  });
  return new Response(body,{status:206,headers:{'Content-Range':`bytes ${start}-${end}/${plain.length}`}});
 });
 try{await expect(reader.read(0,10)).rejects.toThrow('15 秒')}finally{reader.close()}
});
