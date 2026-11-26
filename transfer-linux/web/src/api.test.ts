import {describe,expect,it,vi,afterEach} from 'vitest'
import {api,ApiError,bytes,fileURL,parent,setCSRF,requestID} from './api'

afterEach(()=>vi.unstubAllGlobals())
describe('transfer client contract',()=>{
 it('generates UUIDs on LAN HTTP without secure-context randomUUID',()=>{
  vi.stubGlobal('crypto',{getRandomValues:(bytes:Uint8Array)=>bytes.fill(255)})
  expect(requestID()).toBe('ffffffff-ffff-4fff-bfff-ffffffffffff')
 })
 it('preserves opaque archive identities and Chinese paths in download links',()=>{
  const location={kind:'archive',path:'目录/a b.mp4',archive_id:'archive',fingerprint:'version'}
  const query=new URL('https://example.test'+fileURL(location,true)).searchParams
  expect(JSON.parse(query.get('location')!)).toEqual(location)
  expect(query.get('download')).toBe('true')
 })
 it('sends CSRF for mutations and keeps binary chunks as binary',async()=>{
  const fetcher=vi.fn().mockResolvedValue(new Response('{"ok":true}'))
  vi.stubGlobal('fetch',fetcher);setCSRF('session-proof')
  const chunk=new Blob(['chunk'])
  await api('uploads/id/files/0/chunks/0','PUT',chunk,{'X-Chunk-SHA256':'hash'})
  const args=fetcher.mock.calls[0]![1]
  expect(args.headers['X-CSRF-Token']).toBe('session-proof')
  expect(args.headers['Content-Type']).toBeUndefined()
  expect(args.body).toBe(chunk)
 })
 it('exposes structured host key confirmation without hiding server errors',async()=>{
  vi.stubGlobal('fetch',vi.fn().mockResolvedValue(new Response('{"error":"fingerprint changed","host_key":"SHA256:abc"}',{status:409})))
  await expect(api('connections','POST',{})).rejects.toMatchObject({status:409,data:{host_key:'SHA256:abc'}} satisfies Partial<ApiError>)
 })
 it('formats unknown sizes and navigates logical paths',()=>{
  expect(bytes(Number.NaN)).toBe('—');expect(bytes(1024)).toBe('1.0 KB')
  expect(parent('collection/group/file')).toBe('collection/group')
  expect(parent('')).toBe('')
 })
})
