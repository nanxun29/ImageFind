<script setup lang="ts">
import {computed,ref} from 'vue'
import {ElMessage,ElMessageBox} from 'element-plus'
import {Plus,Edit,Link,Folder,ArrowUp,QuestionFilled} from '@element-plus/icons-vue'
import {useWorkspace} from '../store'
import {api,ApiError,parent,type Connection,type Entry} from '../api'
const ws=useWorkspace(),dialog=ref(false),busy=ref(false),error=ref(''),form=ref<any>({}),password=ref(''),privateKey=ref(''),passphrase=ref(''),authorization=ref(''),credentialsOnly=ref(false),help=ref(false),passwordDialog=ref(false),confirmPassword=ref('')
const bindingDialog=ref(false),bindForm=ref({id:'',source_id:'',cloud_connection_id:'',cloud_root_path:''}),libraries=ref<any[]>([]),cloudFolders=ref<Entry[]>([]),cloudPath=ref(''),picker=ref(false),oldPassword=ref(''),newPassword=ref('')
const clouds=computed(()=>ws.connections.filter(c=>c.type==='cloud139'))
function edit(c?:Connection,credentials=false){credentialsOnly.value=credentials;Object.keys(form.value).forEach(k=>delete form.value[k]);Object.assign(form.value,c?JSON.parse(JSON.stringify(c)):{type:'webdav',name:'',url:'https://',username:'',encrypt:false});password.value='';privateKey.value='';passphrase.value='';authorization.value='';error.value='';dialog.value=true}
async function save(){if(password.value&&privateKey.value){error.value='密码和私钥请选择一种更新';return}if(credentialsOnly.value&&!password.value&&!privateKey.value&&!passphrase.value&&!authorization.value){error.value='请输入新的凭证';return}busy.value=true;error.value='';try{const secrets:Record<string,string>={};if(password.value){secrets.password=password.value;if(form.value.type==='sftp'){secrets.private_key='';secrets.passphrase=''}}if(privateKey.value){secrets.private_key=privateKey.value;secrets.password='';secrets.passphrase=passphrase.value}if(passphrase.value)secrets.passphrase=passphrase.value;if(authorization.value)secrets.authorization=authorization.value;const data={...form.value,...(Object.keys(secrets).length?{secrets}:{})};if(form.value.type==='cloud139')data.url='https://yun.139.com';await api('connections','POST',data);dialog.value=false;password.value='';privateKey.value='';passphrase.value='';authorization.value='';await ws.refreshLocations();ElMessage.success(credentialsOnly.value?'凭证已更新':'连接已保存')}catch(e){if(e instanceof ApiError&&e.data.host_key){try{await ElMessageBox.confirm(`请与服务器管理员核对指纹：\n${e.data.host_key}\n确认后才会建立 SSH 连接。`,'确认 SSH 主机指纹',{type:'warning',confirmButtonText:'信任此指纹',cancelButtonText:'取消'});form.value.host_key=String(e.data.host_key);busy.value=false;await save();return}catch{}}error.value=(e as Error).message}finally{busy.value=false}}
function hostname(value:string){try{return new URL(value).host}catch{return value}}
async function remove(c:Connection){try{await ElMessageBox.confirm(`删除连接“${c.name}”？`,'删除连接',{type:'warning'});await api(`connections/${c.id}`,'DELETE');await ws.refreshLocations()}catch(e){if(e!=='cancel'&&e!=='close')ElMessage.error((e as Error).message)}}
async function openBinding(c:Connection){busy.value=true;try{const value=await api(`connections/${c.id}/libraries`);libraries.value=Array.isArray(value)?value:value.libraries||value.items||[];Object.assign(bindForm.value,{id:c.id,source_id:c.settings?.source_id||'',cloud_connection_id:c.settings?.cloud_connection_id||clouds.value[0]?.id||'',cloud_root_path:c.settings?.cloud_root_path||''});bindingDialog.value=true}catch(e){ElMessage.error((e as Error).message)}finally{busy.value=false}}
async function bind(){busy.value=true;try{await api(`connections/${bindForm.value.id}/binding`,'POST',bindForm.value);await ws.refreshLocations();bindingDialog.value=false;ElMessage.success('目录绑定已验证')}catch(e){ElMessage.error((e as Error).message)}finally{busy.value=false}}
async function loadCloud(){if(!bindForm.value.cloud_connection_id)return;busy.value=true;try{const data=await api('entries?'+new URLSearchParams({location:JSON.stringify({kind:'remote',connection_id:bindForm.value.cloud_connection_id,path:cloudPath.value}),limit:'1000'}));cloudFolders.value=data.items.filter((e:Entry)=>e.kind==='folder')}catch(e){ElMessage.error((e as Error).message)}finally{busy.value=false}}
async function chooseFolder(){cloudPath.value=bindForm.value.cloud_root_path;picker.value=true;await loadCloud()}
async function changePassword(){if(newPassword.value!==confirmPassword.value){ElMessage.error('两次输入的密码不一致');return}busy.value=true;try{await api('auth/password','POST',{old:oldPassword.value,new:newPassword.value});oldPassword.value='';newPassword.value='';ElMessage.success('密码已修改，请重新登录');location.reload()}catch(e){ElMessage.error((e as Error).message)}finally{busy.value=false}}
</script>
<template>
 <main class="standard-page settings-page">
  <header class="page-heading"><h1>设置</h1><el-button :icon="QuestionFilled" text @click="help=true">帮助</el-button></header>
  <section class="settings-section">
   <div class="settings-section-heading"><h2>连接</h2><el-button type="primary" :icon="Plus" @click="edit()">添加连接</el-button></div>
   <div v-if="!ws.connections.length" class="empty-inline">暂无连接</div>
   <article v-for="c in ws.connections" :key="c.id" class="connection-row">
    <el-icon :size="22"><Link/></el-icon>
    <div class="connection-description"><strong>{{c.name}}</strong><p class="muted small">{{c.type==='cloud139'?'移动云盘':c.type==='library'?'ImageFind 媒体库':c.type.toUpperCase()}} · {{c.username||hostname(c.url)}}</p><p v-if="c.type==='library'" class="small">{{c.settings?.binding_id?'目录已绑定':'未绑定目录'}}<span v-if="c.settings?.cloud_root_path"> · {{c.settings.cloud_root_path}}</span></p></div>
    <div class="connection-actions">
     <el-button v-if="c.type==='library'" :disabled="busy||!clouds.length" @click="openBinding(c)">{{c.settings?.binding_id?'修改目录':'绑定目录'}}</el-button>
     <el-button :disabled="busy" @click="edit(c,true)">修改凭证</el-button>
     <el-dropdown @command="(command:string)=>command==='edit'?edit(c):remove(c)"><el-button :icon="Edit" :aria-label="'管理连接 '+c.name">管理</el-button><template #dropdown><el-dropdown-menu><el-dropdown-item command="edit">编辑连接</el-dropdown-item><el-dropdown-item command="delete" divided>删除连接</el-dropdown-item></el-dropdown-menu></template></el-dropdown>
    </div>
   </article>
  </section>
  <section class="settings-section"><h2>主机目录</h2><div v-for="root in ws.roots" :key="root.id" class="settings-row"><el-icon><Folder/></el-icon><strong>{{root.name}}</strong></div><p v-if="!ws.roots.length" class="muted">暂无目录</p></section>
  <section class="settings-section"><h2>登录与安全</h2><div class="settings-row"><span>控制台密码</span><el-button @click="oldPassword='';newPassword='';confirmPassword='';passwordDialog=true">修改登录密码</el-button></div></section>
  <footer class="settings-version muted small">ImageFind 传输 {{ws.version}}</footer>
  <el-dialog v-model="dialog" :title="credentialsOnly?'修改凭证 · '+form.name:form.id?'编辑连接':'添加连接'" width="min(560px,94vw)" :close-on-click-modal="!busy" @closed="password='';privateKey='';passphrase='';authorization='';error=''">
   <el-form label-position="top" @submit.prevent="save">
    <template v-if="!credentialsOnly">
     <el-form-item label="连接类型"><el-select v-model="form.type" :disabled="!!form.id||busy" @change="form.url=form.type==='cloud139'?'https://yun.139.com':form.type==='smb'?'smb://':form.type==='sftp'?'sftp://':'https://'"><el-option label="WebDAV" value="webdav"/><el-option label="SMB" value="smb"/><el-option label="SFTP" value="sftp"/><el-option label="移动云盘" value="cloud139"/><el-option label="ImageFind 媒体库" value="library"/></el-select></el-form-item>
     <el-form-item label="连接名称"><el-input v-model="form.name" :disabled="busy"/></el-form-item>
     <el-form-item v-if="form.type!=='cloud139'" label="地址"><el-input v-model="form.url" :disabled="busy" :placeholder="form.type==='smb'?'smb://主机/共享':form.type==='sftp'?'sftp://主机/目录':'https://主机/路径'"/></el-form-item>
     <el-form-item v-if="!['cloud139','library'].includes(form.type)" label="用户名"><el-input v-model="form.username" :disabled="busy" autocomplete="off"/></el-form-item>
    </template>
    <p v-else class="muted credential-target">{{form.type==='cloud139'?'移动云盘':form.url}}</p>
    <el-form-item v-if="credentialsOnly&&!['cloud139','library'].includes(form.type)" label="用户名"><el-input v-model="form.username" :disabled="busy" autocomplete="username"/></el-form-item>
    <el-form-item v-if="form.type==='cloud139'" label="新的 Authorization"><el-input v-model="authorization" type="password" show-password autocomplete="off" placeholder="粘贴授权" :disabled="busy"/></el-form-item>
    <el-form-item v-else :label="credentialsOnly?'新密码':'密码'"><el-input v-model="password" type="password" show-password autocomplete="new-password" :placeholder="form.id?'留空保持不变':''" :disabled="busy"/></el-form-item>
    <template v-if="form.type==='smb'&&!credentialsOnly"><el-form-item label="域（可选）"><el-input v-model="form.domain"/></el-form-item><el-checkbox v-model="form.encrypt">SMB3 加密</el-checkbox></template>
    <template v-if="form.type==='sftp'"><el-form-item label="或使用新的 SSH 私钥"><el-input v-model="privateKey" type="textarea" :rows="4" autocomplete="off" placeholder="留空保持不变" :disabled="busy"/></el-form-item><el-form-item label="私钥口令"><el-input v-model="passphrase" type="password" show-password autocomplete="new-password" :disabled="busy"/></el-form-item><p v-if="form.host_key&&!credentialsOnly" class="small fingerprint">{{form.host_key}}</p></template>
    <p v-if="error" class="error" role="alert">{{error}}</p>
   </el-form>
   <template #footer><el-button :disabled="busy" @click="dialog=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">{{credentialsOnly?'验证并更新':'连接并保存'}}</el-button></template>
  </el-dialog>
  <el-dialog v-model="passwordDialog" title="修改登录密码" width="min(440px,94vw)" @closed="oldPassword='';newPassword='';confirmPassword=''">
   <el-form label-position="top" @submit.prevent="changePassword"><el-form-item label="当前密码"><el-input v-model="oldPassword" type="password" show-password autocomplete="current-password"/></el-form-item><el-form-item label="新密码"><el-input v-model="newPassword" type="password" show-password autocomplete="new-password" placeholder="至少 12 个字符"/></el-form-item><el-form-item label="确认新密码"><el-input v-model="confirmPassword" type="password" show-password autocomplete="new-password"/></el-form-item></el-form>
   <template #footer><el-button @click="passwordDialog=false">取消</el-button><el-button type="primary" :disabled="newPassword.length<12||!oldPassword||newPassword!==confirmPassword" :loading="busy" @click="changePassword">保存密码</el-button></template>
  </el-dialog>
  <el-dialog v-model="bindingDialog" title="绑定媒体库目录" width="min(560px,94vw)"><el-form label-position="top"><el-form-item label="媒体库数据源"><el-select v-model="bindForm.source_id"><el-option v-for="l in libraries" :key="l.id||l.source_id" :label="l.name||l.label||l.id" :value="l.id||l.source_id"/></el-select></el-form-item><el-form-item label="移动云盘"><el-select v-model="bindForm.cloud_connection_id"><el-option v-for="c in clouds" :key="c.id" :label="c.name" :value="c.id"/></el-select></el-form-item><el-form-item label="云盘目录"><el-input v-model="bindForm.cloud_root_path" placeholder="根目录"/><el-button @click="chooseFolder">浏览</el-button></el-form-item></el-form><template #footer><el-button @click="bindingDialog=false">取消</el-button><el-button type="primary" :loading="busy" :disabled="!bindForm.source_id||!bindForm.cloud_connection_id" @click="bind">验证并绑定</el-button></template></el-dialog>
  <el-dialog v-model="picker" title="选择云盘目录" width="min(560px,94vw)"><div class="cloud-picker-path"><el-button :icon="ArrowUp" aria-label="上一级" :disabled="!cloudPath" @click="cloudPath=parent(cloudPath);loadCloud()"/><span>{{cloudPath||'根目录'}}</span></div><div v-for="folder in cloudFolders" :key="folder.path" class="folder-choice"><el-button text :icon="Folder" @click="cloudPath=folder.path;loadCloud()">{{folder.name}}</el-button></div><p v-if="!cloudFolders.length&&!busy" class="muted">没有子目录</p><template #footer><el-button type="primary" :loading="busy" @click="bindForm.cloud_root_path=cloudPath;picker=false">选择此目录</el-button></template></el-dialog>
  <el-drawer v-model="help" title="使用帮助" size="min(440px,100vw)"><h3>连接与凭证</h3><p>在连接旁选择“修改凭证”可更换密码、私钥或云盘授权。未填写的凭证保持不变。</p><h3>主机目录</h3><p>主机目录由服务器配置。添加目录或修改访问权限，请联系部署管理员。</p><h3>上传与恢复</h3><p>文件收齐后可关闭网页；未收齐的上传可在传输页重新选择原文件继续。</p><h3>备份</h3><p>备份完整数据卷，保留数据库与凭据密钥。</p></el-drawer>
 </main>
</template>
