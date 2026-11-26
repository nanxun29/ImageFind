<script setup lang="ts">
import {onMounted,ref,watch} from 'vue'
import {FolderOpened,Switch,Setting,Sunny,Moon,SwitchButton} from '@element-plus/icons-vue'
import {ElMessage} from 'element-plus'
import {useWorkspace} from './store'
const ws=useWorkspace(),password=ref(''),busy=ref(false),error=ref('')
const theme=ref(localStorage.getItem('transfer-theme')||'system')
function applyTheme(){document.documentElement.classList.toggle('dark',theme.value==='dark'||theme.value==='system'&&matchMedia('(prefers-color-scheme: dark)').matches);localStorage.setItem('transfer-theme',theme.value)}
watch(theme,applyTheme);onMounted(()=>{applyTheme();matchMedia('(prefers-color-scheme: dark)').addEventListener('change',applyTheme);ws.boot()})
async function login(){busy.value=true;error.value='';try{await ws.login(password.value);password.value=''}catch(e){error.value=(e as Error).message}finally{busy.value=false}}
async function logout(){try{await ws.logout()}catch(e){ElMessage.error((e as Error).message)}}
</script>
<template>
 <div v-if="!ws.ready" class="startup" role="status">正在连接传输服务…</div>
 <main v-else-if="!ws.authed" class="login-page"><form class="login-form" @submit.prevent="login"><h1>ImageFind 传输</h1><label for="admin-password">管理员密码</label><el-input id="admin-password" v-model="password" type="password" show-password autocomplete="current-password" size="large"/><p v-if="error" class="error" role="alert">{{error}}</p><el-button type="primary" native-type="submit" size="large" :loading="busy">登录控制台</el-button></form></main>
 <div v-else class="app-shell"><aside class="sidebar"><router-link class="brand" to="/">ImageFind <span>传输</span></router-link><nav aria-label="主导航"><router-link to="/" exact-active-class="active"><el-icon><FolderOpened/></el-icon>文件</router-link><router-link to="/tasks" active-class="active"><el-icon><Switch/></el-icon>传输<span class="nav-count">{{ws.tasks.filter(t=>!['completed','cancelled'].includes(t.status)).length||''}}</span></router-link><router-link to="/settings" active-class="active"><el-icon><Setting/></el-icon>设置</router-link></nav><div class="sidebar-bottom"><span class="muted small">Linux · {{ws.version}}</span><div class="shell-controls"><el-button :icon="theme==='dark'?Moon:Sunny" aria-label="切换深浅主题" title="切换深浅主题" @click="theme=theme==='dark'?'light':'dark'"/><el-button :icon="SwitchButton" aria-label="退出登录" title="退出登录" @click="logout"/></div></div></aside><div class="workspace"><div v-if="ws.eventError" class="connection-notice" role="status">进度连接暂时中断，正在自动重连；后台任务继续运行。</div><router-view/></div></div>
</template>
