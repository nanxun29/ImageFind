import {createApp} from 'vue'
import {createPinia} from 'pinia'
import {createRouter,createWebHistory} from 'vue-router'
import ElementPlus from 'element-plus'
import zhCn from 'element-plus/es/locale/lang/zh-cn'
import 'element-plus/dist/index.css'
import 'element-plus/theme-chalk/dark/css-vars.css'
import './style.css'
import App from './App.vue'
import Files from './views/Files.vue'
import Tasks from './views/Tasks.vue'
import Settings from './views/Settings.vue'
const router=createRouter({history:createWebHistory(import.meta.env.BASE_URL),routes:[{path:'/',component:Files},{path:'/tasks',component:Tasks},{path:'/settings',component:Settings}]})
createApp(App).use(createPinia()).use(router).use(ElementPlus,{locale:zhCn}).mount('#app')
