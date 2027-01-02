import type {Entry,Task} from './api'

export type FileAction='open'|'copy'|'cut'|'rename'|'download'|'path'|'delete'|'mkdir'|'upload'
export const fileLabels:Record<FileAction,string>={open:'打开／预览',copy:'复制',cut:'剪切',rename:'重命名',download:'下载原件',path:'复制路径',delete:'删除／移出合集',mkdir:'新建目录／分组',upload:'上传到本栏'}
export function fileActions(entries:Entry[],capabilities:{write:boolean;cut:boolean},kind:string,loading=false):FileAction[]{
 if(loading)return []
 const actions:FileAction[]=[]
 if(entries.length===1)actions.push('open')
 if(entries.length){actions.push('copy');if(capabilities.cut)actions.push('cut');if(entries.length===1&&capabilities.write&&kind!=='archive')actions.push('rename');if(entries.length===1&&entries[0]!.kind!=='folder')actions.push('download');actions.push('path');if(capabilities.write&&kind!=='archive')actions.push('delete')}
 if(capabilities.write){actions.push('mkdir','upload')}
 return actions
}
export type TaskAction='pause'|'resume'|'cancel'|'clear'
export const taskLabels:Record<TaskAction,string>={pause:'暂停',resume:'继续／重试',cancel:'取消',clear:'清除记录'}
export const finished=(task:Task)=>['completed','cancelled'].includes(task.status)
export const attention=(task:Task)=>['paused','failed'].includes(task.status)
export const activeTask=(task:Task)=>!finished(task)&&!attention(task)
export function taskActions(task:Task):TaskAction[]{return finished(task)?['clear']:task.status==='failed'?['resume','cancel','clear']:task.status==='paused'?['resume','cancel']:['pause','cancel']}
export function initialTaskFilter(tasks:Task[]){return tasks.some(activeTask)?'active':tasks.some(attention)?'attention':'done'}
export function taskTitle(task:Task){return task.entries.length===1?task.entries[0]!.name:task.name||`${task.entries.length} 项文件`}
export async function runTaskBatch(tasks:Task[],action:TaskAction,pending:Set<string>,send:(id:string,action:TaskAction)=>Promise<unknown>){
 const eligible=tasks.filter(task=>taskActions(task).includes(action)&&!pending.has(task.id))
 eligible.forEach(task=>pending.add(task.id))
 const succeeded:string[]=[],failed:string[]=[]
 for(const task of eligible){try{await send(task.id,action);succeeded.push(task.id)}catch{failed.push(task.id)}finally{pending.delete(task.id)}}
 return {succeeded,failed}
}
export function taskFailure(task:Task){const error=task.error||'';if(/permission|access.*denied|权限/i.test(error))return '没有文件访问权限，请检查来源和目标权限后重试。';if(/no space|disk full|空间不足/i.test(error))return '目标空间不足，请释放空间后重试。';if(/unauthorized|authentication|credential|401|403/i.test(error))return '连接凭证已失效，请在设置中更新后重试。';if(/timeout|connection|network|dial tcp|resolve/i.test(error))return '无法连接到存储位置，请检查连接后重试。';return '任务未能完成，可查看详情并重试。'}
