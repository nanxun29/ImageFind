import {describe,it,expect} from 'vitest'
import {fileActions,taskActions,initialTaskFilter,taskTitle,runTaskBatch} from './actions'
import type {Entry,Task} from './api'
const file:Entry={name:'photo.jpg',path:'photo.jpg',kind:'image',size:10,modified:0}
const task=(status:string):Task=>({id:status,status,name:'1 项文件',action:'copy',entries:[file],source:{kind:'local',path:''},target:{kind:'local',path:''},done:0,size:0,skipped:0,created_at:0})
describe('contextual actions',()=>{
 it('keeps read-only archives copyable without write operations',()=>{expect(fileActions([file],{write:false,cut:false},'archive')).toEqual(['open','copy','download','path'])})
 it('does not offer directory download or multi-item rename',()=>{expect(fileActions([{...file,kind:'folder'}],{write:true,cut:true},'local')).not.toContain('download');expect(fileActions([file,{...file,path:'other'}],{write:true,cut:true},'local')).not.toContain('rename')})
 it('blocks operations while location capabilities are pending',()=>{expect(fileActions([file],{write:true,cut:true},'local',true)).toEqual([])})
 it('offers only applicable task operations',()=>{expect(taskActions(task('failed'))).toEqual(['resume','cancel','clear']);expect(taskActions(task('paused'))).toEqual(['resume','cancel']);expect(taskActions(task('completed'))).toEqual(['clear']);expect(taskActions(task('verifying'))).toEqual(['pause','cancel'])})
 it('opens the filter containing actionable work and uses a filename',()=>{expect(initialTaskFilter([task('failed')])).toBe('attention');expect(initialTaskFilter([task('completed'),task('copying')])).toBe('active');expect(taskTitle(task('copying'))).toBe('photo.jpg')})
 it('continues after partial failure and prevents duplicate submissions',async()=>{const pending=new Set<string>();let release!:()=>void;const sent:string[]=[];const send=async(id:string)=>{sent.push(id);if(id==='paused')await new Promise<void>(resolve=>release=resolve);else throw new Error('unavailable')};const first=runTaskBatch([task('paused'),task('failed'),task('completed')],'resume',pending,send);const duplicate=await runTaskBatch([task('paused'),task('failed')],'resume',pending,send);expect(duplicate).toEqual({succeeded:[],failed:[]});release();expect(await first).toEqual({succeeded:['paused'],failed:['failed']});expect(sent).toEqual(['paused','failed']);expect(pending.size).toBe(0)})
})
