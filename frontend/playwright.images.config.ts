import {defineConfig} from '@playwright/test';
export default defineConfig({testDir:'./tests',testMatch:'image-media.spec.ts',timeout:45000,expect:{timeout:10000},use:{baseURL:'http://127.0.0.1:4187',viewport:{width:1440,height:900}},webServer:{command:'npx vite preview --host 127.0.0.1 --port 4187',url:'http://127.0.0.1:4187',timeout:30000,reuseExistingServer:false}});
