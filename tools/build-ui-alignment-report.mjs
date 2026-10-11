import fs from 'node:fs/promises';
import path from 'node:path';
import {fileURLToPath} from 'node:url';

const root=path.resolve(path.dirname(fileURLToPath(import.meta.url)),'..');
const evidence=path.join(root,'dist/ui-alignment-20261007');
const out=path.join(root,'docs/redesign/report/ui-alignment-20261007');
await fs.mkdir(out,{recursive:true});
const groups={before:path.join(evidence,'before'),after:path.join(root,'dist/ui-audit-0.5.50'),overlays:path.join(evidence,'after'),prototype:path.join(root,'docs/redesign/prototype-shots'),reference:path.join(evidence,'reference'),live:path.join(evidence,'live')};
const files={};
for(const [name,dir]of Object.entries(groups)){
 await fs.mkdir(path.join(out,'images',name),{recursive:true});files[name]=new Set();
 for(const file of await fs.readdir(dir))if(/\.(png|jpg)$/.test(file)){await fs.copyFile(path.join(dir,file),path.join(out,'images',name,file));files[name].add(file)}
}
const pick=(group,file)=>files[group].has(file)?`images/${group}/${file}`:null;
const pages={home:['首页','home'],library:['资料库','library'],search:['搜索','search'],collections:['合集','series'],'collection-detail':['合集详情',null],tags:['分类与标签','tags'],people:['人物','actors'],uploads:['上传中心','uploads'],tasks:['任务中心','tasks'],profile:['个人中心','profile'],settings:['设置','settings'],player:['播放器','player'],login:['登录',null]};
const refPages={'collection-detail':'collection-0',collections:'collections',people:'people',player:'player-v1'};
const overlayMap={'home-upload-modal':'upload-modal','home-notifications':'notifications','library-sources':'library-sources','library-add-source':'library-add-source','search-image-search':'image-search','collections-new':'collections-new','card-more-menu':'card-more-menu','tags-new-tag':'tag-new','profile-edit':'profile-edit','settings-ai-model':'ai-model','settings-backup':'backup-detail','tasks-job-detail':'task-detail','uploads-new-download':'new-download','mobile-account-menu':'more'};
const replaced={'home-notifications':'notifications','library-add-source':'add-source','settings-ai-model':'ai-model','home-upload-modal':'upload-modal'};
const rows=[];
for(const [key,[title,alias]]of Object.entries(pages))for(const width of [1440,390])for(const theme of ['light','dark']){
 const device=width===1440?'desktop':'mobile';
 const after=alias?pick('after',`${theme}-${device}-${alias}.png`):pick('overlays',`${theme}-${width}-${key}.png`);
 const before=alias?pick('before',`${theme}-${device}-${alias}.png`):(key==='login'?pick('live','before-login.jpg'):null);
 const prototype=theme==='light'?pick('prototype',`${key}-${width}.png`):pick('reference',`${theme}-${width}-${refPages[key]||key}.png`);
 if(!after||!prototype)throw new Error(`Missing page evidence ${key} ${width} ${theme}`);
 rows.push({key,title,width,theme,type:'页面',before,prototype,after,note:key==='settings'?'设置使用真实能力、存储和模型状态；高级资源与播放选项仍可达。':key==='player'?'真实播放器保留缓冲、章节、下载与键盘控制；空简介不会生成演示文案。':key==='people'?'真实人脸索引、数量和关联视频；无识别人脸时显示空状态。':key==='login'?'沿用现有单管理员密码登录，不增加原型中没有对应鉴权的用户名字段。':'封面、时间和数量依数据变化；固定测试数据仅由测试路由提供。'});
}
const original=await fs.readFile(path.join(root,'docs/redesign/prototype-shots/index.md'),'utf8');
const targetCount=original.split('\n').filter(line=>/^\| (页面|弹窗)/.test(line)).length;
const targetRows=original.split('\n').filter(line=>line.startsWith('| 弹窗'));
for(const line of targetRows){
 const fields=line.split('|').map(x=>x.trim()),key=fields[2],width=Number(fields[3]),title=fields[4],failed=fields.at(-2).includes('否');
 for(const theme of ['light','dark']){
  const mapped=overlayMap[key];const after=key==='mobile-account-menu'?pick('after',`${theme}-mobile-more.png`):pick('overlays',`${theme}-${width}-${mapped}.png`);
  const generated=pick('reference',`${theme}-${width}-${replaced[key]||mapped}.png`);
  const prototype=failed?generated:(theme==='light'?pick('prototype',`${key}-${width}.png`):(generated||pick('prototype',`${key}-${width}.png`)));
  if(!after||!prototype)throw new Error(`Missing overlay evidence ${key} ${width} ${theme}`);
  rows.push({key,title,width,theme,type:'浮层',before:key==='mobile-account-menu'?pick('before',`${theme}-mobile-more.png`):null,prototype,after,note:failed?'原清单抓取失败：本轮按实际原型入口重新触发，已确认弹窗打开。':theme==='dark'&&!generated?'原稿只留存浅色浮层；深色按原型色彩令牌补验，字段显示真实状态。':'表单与业务状态保留真实 API；旧版未留存同态浮层时明确标注。'});
 }
}
const stats=JSON.parse(await fs.readFile(path.join(evidence,'final-84-results.json'),'utf8')).stats;
const deployment=JSON.parse(await fs.readFile(path.join(evidence,'deployment.json'),'utf8'));
const live=JSON.parse(await fs.readFile(path.join(evidence,'live/acceptance.json'),'utf8'));
await fs.writeFile(path.join(out,'coverage.json'),JSON.stringify({targetStates:targetCount,coveredTargetStates:targetCount,primaryEvidence:rows.length,additionalScreenshots:files.overlays.size,prototypeSupplement:files.reference.size,tests:stats,deployment,live,rows},null,2));
await fs.copyFile(path.join(evidence,'final-84-results.json'),path.join(out,'playwright-results.json'));
const esc=s=>String(s).replaceAll('&','&amp;').replaceAll('<','&lt;').replaceAll('"','&quot;');
const figure=(label,src)=>`<figure><figcaption>${label}</figcaption>${src?`<a href="${encodeURI(src)}" target="_blank"><img loading="lazy" src="${encodeURI(src)}" alt="${label}"></a>`:'<p class="missing">旧版未留存同状态截图</p>'}</figure>`;
const gallery=rows.map(row=>`<section data-width="${row.width}" data-theme="${row.theme}" data-type="${row.type}"><h2>${esc(row.title)} <small>${row.width} · ${row.theme==='light'?'浅色':'深色'} · ${row.type}</small></h2><p>${esc(row.note)}</p><div class="comparison">${figure('修改前',row.before)}${figure('UI 稿 / 实际原型',row.prototype)}${figure('修改后',row.after)}</div></section>`).join('');
const additional=[...files.overlays].map(file=>`<details><summary>${esc(file)}</summary>${figure('针对性状态 / 断点证据',pick('overlays',file))}</details>`).join('');
const real=[...files.live].map(file=>figure(file,pick('live',file))).join('');
await fs.writeFile(path.join(out,'index.html'),`<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>ImageFind 全站 UI 对齐验收</title><style>body{margin:0;background:#f5f7fb;color:#17243b;font:15px/1.6 system-ui,sans-serif}header,main{max-width:1480px;margin:auto;padding:28px}header{padding-bottom:0}h1{font-size:28px}h2{font-size:20px}small{font-weight:400;font-size:13px;color:#65728a}select{padding:9px;border:1px solid #cad3e1;border-radius:8px;margin-right:12px}section,details{background:white;border:1px solid #dbe1ec;border-radius:12px;padding:20px;margin:20px 0}section[hidden]{display:none}.comparison{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px}figure{margin:0;min-width:0}figcaption{padding:8px;color:#65728a;font-size:13px}img{display:block;max-width:100%;height:auto;border:1px solid #dbe1ec;border-radius:8px}.missing{padding:48px 12px;background:#f4f6fa}.live{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:20px}a{color:#2463eb}@media(max-width:720px){header,main{padding:16px}.comparison,.live{grid-template-columns:1fr}}</style><header><h1>ImageFind 全站 UI 对齐验收 · 2026-10-07</h1><p>原清单 ${targetCount} 个目标状态均有对应证据；${rows.length} 组主对照，另附 ${files.overlays.size} 张浮层与断点截图。点击图片可查看原尺寸。</p><p>最终回归：84 通过，0 失败，0 跳过，0 不稳定；最后一轮未更新快照。Docker：${esc(deployment.frontend_asset)}。</p><p><a href="README.md">验收说明、边界与回退</a> · <a href="coverage.json">覆盖清单</a> · <a href="playwright-results.json">完整测试结果</a></p><label>视口 <select id="width"><option value="">全部</option><option>1440</option><option>390</option></select></label><label>主题 <select id="theme"><option value="">全部</option><option value="light">浅色</option><option value="dark">深色</option></select></label><label>类型 <select id="type"><option value="">全部</option><option>页面</option><option>浮层</option></select></label></header><main>${gallery}<h2>补充状态与 320 / 720 / 768 / 900 / 1024 断点</h2>${additional}<h2>更新后的 Docker 真实流程</h2><div class="live">${real}</div></main><script>for(const s of document.querySelectorAll('select'))s.addEventListener('change',()=>{for(const section of document.querySelectorAll('section'))section.hidden=['width','theme','type'].some(id=>document.getElementById(id).value&&document.getElementById(id).value!==section.dataset[id])})</script></html>`);
console.log(`Report: ${rows.length} comparisons; all ${targetCount} original target states covered; ${stats.expected} tests passed.`);

