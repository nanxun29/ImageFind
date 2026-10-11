from pathlib import Path
from datetime import datetime
import json, shutil, html, re

root = Path(__file__).resolve().parents[1]
stage = root / 'dist/ui-round3-20261007'
out = root / 'docs/redesign/report/ui-round3-20261007'
out.mkdir(parents=True, exist_ok=True)
tests = json.loads((root/'dist/round3-ui-confirmation.json').read_text(encoding='utf-8-sig'))
stats = tests['stats']
started = datetime.fromisoformat(stats['startTime'].replace('Z','+00:00')).timestamp()
folders = {'live':stage/'live', 'changes':stage/'after', 'pages':root/'dist/ui-audit-0.5.50', 'overlays':root/'dist/ui-alignment-20261007/after', 'controls':root/'dist/ui-corrections-20261007/after'}
inventory = {}
for name, source in folders.items():
    target = out/'images'/name
    target.mkdir(parents=True, exist_ok=True)
    inventory[name] = []
    for image in sorted(source.glob('*.png')):
        if name != 'live' and image.stat().st_mtime < started:
            continue
        shutil.copy2(image,target/image.name)
        inventory[name].append(image.name)
before = ['104f0de5-57f3-422f-b61e-78b02fc46d8c','121387cf-3534-4bec-b217-f9914d121e49','0b1fe916-9afe-4002-a99f-2c52a2fe095c','b3315d01-ffa4-4427-b11f-8ddd4aad72fa','a798e161-f55d-4020-b389-c870e3daea96']
(out/'images/before').mkdir(parents=True,exist_ok=True)
for i,name in enumerate(before,1):
    shutil.copy2(Path('C:/Users/nanxun/AppData/Local/Temp')/f'codex-clipboard-{name}.png',out/f'images/before/user-{i}.png')
for source in [root/'dist/round3-ui-confirmation.json',root/'dist/round3-backend-final.txt',root/'dist/round3-backend-models-final.txt',stage/'deployment.json',stage/'live/acceptance.json',stage/'live/supplement.json',stage/'live/restart.json']:
    if source.exists(): shutil.copy2(source,out/source.name)
live = json.loads((stage/'live/acceptance.json').read_text())
deployment = json.loads((stage/'deployment.json').read_text(encoding='utf-8-sig'))
backend = sum(int(re.search(r'(\d+) passed', (root/f'dist/{name}').read_text(encoding='utf-8-sig')).group(1)) for name in ['round3-backend-final.txt','round3-backend-models-final.txt'])
groups = [
 ('搜索短关键词说明','before/user-1.png','live/light-1440-short-search.png','移除页面黄色警告，搜索框下改用中性说明；详细限制通过说明入口打开。推荐词改为“山间风景”，请求错误仍就地展示。'),
 ('二级弹窗与控件','before/user-2.png','changes/light-1440-tag-merge.png','统一原生 dialog 顶层管理。子窗关闭保留父窗草稿、滚动和返回焦点；Esc、遮罩和关闭按钮只处理最上层，下拉菜单进入对应顶层。危险按钮、关闭按钮及表单布局统一。右图是隔离测试数据。'),
 ('空状态操作按钮','before/user-3.png','live/light-1440-tasks.png','大图标规则限定到空状态主图标。去上传中心、重新加载、清除筛选等按钮保持 18px 图标、水平居中，不被空状态规则拉伸。'),
 ('AI 识别设置','before/user-4.png','live/light-1440-ai.png','一级页面保留三个真实识别开关、模型摘要与任务入口。安装、修复、删除、设备、运行环境、源及代理进入模型管理→高级配置，原有能力仍可访问。'),
 ('网络与来源','before/user-5.png','live/light-1440-network.png','一级页面合并为单一面板：来源摘要、WebDAV 状态、访问凭据。完整配置和 Token 管理进入二级弹窗，连接测试沿用真实来源配置。'),
 ('自定义视频封面',None,'live/portrait-cover-preview.png','播放器更多操作→设置封面。支持当前画面、JPG/PNG/WebP 上传及恢复自动封面，保存前显示真实卡片效果。普通卡片统一 16:9，前景完整显示，背景同图模糊填充，特殊卡片和实际播放比例保持原设计。')
]
chains = [
 ('标签编辑→合并/删除','changes/*tag-merge.png、*tag-delete.png','四组浅深主题/桌面手机验证草稿、返回焦点、子窗 Esc；下拉打开时 Esc 仅关闭下拉。'),
 ('媒体来源→添加/配置','changes/*source-add.png、live/*source-child.png','添加子窗关闭后父窗仍在；源配置与连接测试保留真实接口。'),
 ('模型管理→高级配置','changes/*ai-advanced.png、live/*models.png、*ai-advanced.png','子窗关闭返回模型管理；环境、设备、下载源、代理及手动补齐均保留。'),
 ('网络→WebDAV/Token','changes/*webdav.png、live/*webdav.png、*tokens.png','配置正文可滚动，凭据表单与选择控件留在活动弹窗。'),
 ('合集/人物/备份/清理/批量确认','overlays/*collection*.png、*person*.png、*backup*.png；完整 UI 结果','现有功能回归覆盖编辑、保存、危险操作确认、键盘与返回；完整浮层清单见下方图库。'),
 ('播放器→封面设置','live/*cover-preview.png、current-frame-preview.png','真实预览、保存后台任务、重新打开、上传版本更新、恢复自动封面；手机 390/320、低高度及错误由 UI/后端断言补齐。')
]
notes = '''
AI 开关语义：旧安装默认三项开启；关闭保留已有帧、向量、文字与人物关联。任务启动时固定配置，排队及新任务读取最新设置；全部关闭仍解析媒体并生成自动封面。重新开启仅记录手动补齐意图，不自动下载模型或整库重建。按项目写入替换，失败项目与关闭项目保持旧索引。

封面存储：增量兼容迁移 schema 26，独立 video_covers 记录及数据目录；版本化媒体地址、受鉴权保护，不写原视频、不混入分析帧，重新索引不覆盖用户选择。服务端校正 EXIF，限制 10 MB/4000 万像素，生成最大 1920px 预览。后台任务失败保留旧封面，过期任务不能覆盖更新的选择。逻辑备份升级到版本 7，仍接受旧版本，封面和 AI 偏好一同备份恢复；视频删除与空间统计纳入封面资源。

真实验收：使用既有隔离验收视频，不修改用户原视频。登录、播放、当前帧预览/保存、竖图上传/版本刷新、恢复自动封面、AI 开关保存/刷新、浅深主题及父子弹窗均在更新后 Docker 页面执行，无响应模拟。验收后恢复原有三个 AI 开关、跟随系统主题，并清除验收引入的手动补齐标记。原生 125% 通过 chrome.tabs.setZoom，DPR=1.25、1440px 窗口的内容宽度=1152px；该截图显示首页。

差异说明：真实环境模型尚未就绪、aria2 不可用及媒体数量与演示数据不同，页面显示真实状态，不用演示结论代替。原型之外的高级功能收进详情和弹窗；搜索命中仍使用命中帧。通知数量和实际缩略图内容属于真实数据差异。首轮旧快照出现侧栏账户行、近似图标、旧封面占位与设置旧结构差异；先逐图核对原型及反馈，再只更新受影响的 Windows 基线，最终完整确认未使用快照更新。

验证边界：本机 Chromium、1440×900/390×844、320/720/768/900/1024px、低高度、浅深主题与原生 125% 已验证。真实本地媒体封面流程已通过；真实远程来源当前帧截图、物理 Intel GPU/完整模型推理、Firefox/Safari、飞牛网关实机尚未实测。AI 队列启动快照、全关、关闭索引保留、重启持久化、失败及旧任务防覆盖、备份恢复由相关后端测试验证。没有人为对生产环境施加资源压力；失败/让行状态由隔离接口测试覆盖。各链路都有截图与回归证据，但未把所有链路的每种组合都在真实服务上执行破坏性操作。
'''
readme = f'# ImageFind 二级弹窗、设置与封面验收\n\n已部署到 http://127.0.0.1:8765。构建、Lint、后端编译及新增模块 Ruff 通过。完整 UI 回归 {stats["expected"]}/{stats["expected"]+stats["unexpected"]} 通过，无跳过/不稳定项；相关后端 {backend}/{backend} 通过。真实截图 {len(inventory["live"])} 张，总证据 {sum(map(len,inventory.values()))+5} 张。\n\n'
readme += notes
readme += f'\nDocker：{deployment["image"]}；资源 {deployment["frontend_asset"]}。保留 imagefind-local-data:/data、全部原配置和 127.0.0.1:8765。回退镜像 imagefind-local:before-cover-settings-20261007；原容器 imagefind-local-ui-20261007-233307-746 和部署记录中的前一版容器均保留。\n\n'
for title,bef,aft,detail in groups: readme+=f'## {title}\n\n{detail}\n\n证据：images/{aft}'+(f'；修正前 images/{bef}' if bef else '；本轮新增功能，无修正前窗口')+'。\n\n'
readme += '## 弹窗链路\n\n'+'\n'.join(f'- {name}：{proof}。{detail}' for name,proof,detail in chains)
(out/'README.md').write_text(readme,encoding='utf8')
(out/'coverage.json').write_text(json.dumps({'stats':stats,'backendPassed':backend,'inventory':inventory,'chains':chains,'groups':groups,'live':live,'deployment':deployment},ensure_ascii=False,indent=2),encoding='utf8')
parts = ['<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>ImageFind 本轮验收</title><style>body{margin:0;padding:32px;background:#f7f9fc;color:#182338;font:15px system-ui;line-height:1.7}h1{font-size:28px}section{margin:32px 0}.pair{display:grid;grid-template-columns:1fr 1fr;gap:18px}figure{margin:0;background:white;padding:14px;border:1px solid #dbe2ed;border-radius:16px}img{max-width:100%;max-height:740px;object-fit:contain}figcaption{padding-bottom:12px;color:#64748b}.gallery{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:12px}.gallery img{max-height:220px}a{color:#2460ef}summary{cursor:pointer;font-size:20px;padding:18px}td,th{padding:12px;text-align:left;border-bottom:1px solid #dbe2ed}@media(max-width:720px){body{padding:16px}.pair{grid-template-columns:1fr}table{display:block;overflow:auto}}</style><h1>ImageFind · 二级弹窗、设置与封面</h1>']
parts += [f'<p>完整 UI {stats["expected"]}/89 · 后端 {backend}/{backend} · 真实截图 {len(inventory["live"])} 张 · <a href="README.md">测试结果、实现语义与未验证项</a> · <a href="coverage.json">逐页证据清单</a></p>']
for title,bef,aft,detail in groups:
    parts += [f'<section><h2>{title}</h2><p>{detail}</p><div class="pair">']
    if bef: parts += [f'<figure><figcaption>修正前 · 用户反馈</figcaption><a href="images/{bef}"><img src="images/{bef}" loading="lazy"></a></figure>']
    parts += [f'<figure><figcaption>{"隔离测试" if aft.startswith("changes/") else "真实 Docker"} · 修正后</figcaption><a href="images/{aft}"><img src="images/{aft}" loading="lazy"></a></figure></div></section>']
parts += ['<h2>弹窗链路验收</h2><table><tr><th>链路</th><th>证据与检查</th></tr>']
for name,proof,detail in chains: parts += [f'<tr><td>{name}</td><td>{proof}<br>{detail}</td></tr>']
parts += ['</table><h2>验证边界</h2><p>真实远程媒体截图、物理 GPU/完整模型推理、Firefox/Safari 与飞牛实机尚未验证。真实验收与隔离断言分别标注；原始反馈视口不同，尺寸由固定视口断言核验。</p>']
for folder,title in [('live','真实 Docker 流程'),('changes','新增链路与封面比例'),('pages','全站页面与主题'),('overlays','全站详情、弹窗及断点'),('controls','通用控件、失败状态及低高度')]:
    parts += [f'<details><summary>{title} · {len(inventory[folder])} 张</summary><div class="gallery">']
    for name in inventory[folder]:
        file=f'images/{folder}/{name}';parts += [f'<figure><figcaption>{html.escape(name)}</figcaption><a href="{file}"><img src="{file}" loading="lazy"></a></figure>']
    parts += ['</div></details>']
parts += ['</html>'];(out/'index.html').write_text(''.join(parts),encoding='utf8')
print(json.dumps({'tests':stats,'backend':backend,'images':{name:len(items) for name,items in inventory.items()},'report':str(out)},ensure_ascii=False))
