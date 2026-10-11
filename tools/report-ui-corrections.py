from pathlib import Path
import json, shutil, html
from datetime import datetime

root = Path(__file__).resolve().parents[1]
out = root / 'docs/redesign/report/ui-corrections-20261007'
stage = root / 'dist/ui-corrections-20261007'
started = datetime.fromisoformat(json.loads((stage/'playwright-results.json').read_text(encoding='utf-8-sig'))['stats']['startTime'].replace('Z','+00:00')).timestamp()
sources = {'after': stage/'after', 'live': stage/'live', 'pages': root/'dist/ui-audit-0.5.50', 'overlays': root/'dist/ui-alignment-20261007/after'}
for name, source in sources.items():
    target = out/'images'/name
    target.mkdir(parents=True, exist_ok=True)
    for file in source.glob('*.png'):
        if file.stat().st_mtime < started:
            continue
        shutil.copy2(file, target/file.name)
for source in [stage/'playwright-results.json', stage/'icon-verification.json', stage/'live/acceptance.json', root/'dist/ui-alignment-20261007/deployment.json']:
    shutil.copy2(source, out/source.name)
tests = json.loads((out/'playwright-results.json').read_text(encoding='utf-8-sig'))['stats']
live = json.loads((out/'acceptance.json').read_text())
deployment = json.loads((out/'deployment.json').read_text(encoding='utf-8-sig'))
groups = [
    ('侧栏', 'user-1.png', 'light-1440-search.png', '删除用户行及分隔线；顶栏账户菜单保留。低高度窗口导航可滚动到设置。'),
    ('滚动条', 'user-4.png', 'light-1440-profile-edit-scrolled.png', '共用滚动条宽 6px，透明轨道、圆角滑块、无上下箭头；浅深主题与原型隐藏频道分别处理。'),
    ('搜索控件', 'user-2.png', 'light-1440-search.png', '推荐词背景、6px 圆角、8px 间距；图片按钮移除原生边框与背景，手机触控区域 44px。'),
    ('上传与任务', 'user-3.png', 'light-1440-uploads.png', '移除页面级依赖/让行大块提示；aria2 缺失说明进入新建下载窗口，失败和等待原因进入行与详情。工具栏中心线和共享表头列宽有断言。手动恢复队列位于更多筛选。'),
    ('全部弹窗', 'user-4.png', 'light-1440-profile-edit.png', '普通桌面弹窗 520px、28px 内边距、16px 圆角；专属宽弹窗保持尺寸。共用弹窗外层不滚动，内部正文单独滚动，无额外右侧占位；Esc 和焦点返回通过断言。'),
    ('图标', 'user-2.png', 'light-1440-search.png', '统一 React 图标组件；68 个导出中 51 个直接映射原型路径，其余高级操作共用 24px 画布、1.7 线宽及圆角端点。生产页面不再直接导入 Lucide。'),
]
inventory = {name: sorted(p.name for p in (out/'images'/name).glob('*.png')) for name in ['before', *sources]}
(out/'coverage.json').write_text(json.dumps({'groups':groups,'inventory':inventory,'stats':tests,'live':live},ensure_ascii=False,indent=2),encoding='utf8')
readme = f'''# ImageFind 六项 UI 差异修正 · 2026-10-07

本轮六项修正已部署到 http://127.0.0.1:8765 。生产前端沿用现有 API 与数据，未修改后端接口或数据模型；保留工作区原有改动。

- 构建、Lint 通过。最终完整 UI 回归：{tests['expected']} 通过，{tests['unexpected']} 失败，{tests['skipped']} 跳过；结果见 playwright-results.json。
- 首轮回归 81/85 通过。四项差异分别为手机控件布局快照、上传/任务表头零高度占位的旧断言，以及手动暂停操作移动后的旧断言。已核对截图、改正行为断言，针对性复测 5/5，再执行完整不更新快照确认。仅更新了已解释的手机上传/搜索 Windows 基线。
- 真实 Docker 登录及 {len(live['results'])} 张截图验收，无接口模拟；包括浅深主题、1440×900/390×844、真实 aria2 缺失、长表单滚动、低高度窗口。主题验收后恢复跟随系统。
- 独立 API 测试数据截图覆盖任务失败及内存让行原因，包含详情与重试/取消入口。测试数据不进入正式页面。
- 320/720/768/900/1024px 断点有溢出断言和截图。全页与浮层清单见 coverage.json 和 index.html。
- Docker 数据卷 imagefind-local-data、环境变量、配置及 127.0.0.1:8765 保留；当前资源 {deployment['frontend_asset']}。上一版 UI 镜像 imagefind-local:before-controls-20261007、原镜像 imagefind-local:rollback-ui-20261007 及旧容器 {deployment['rollback_container']} 保留供回退。

## 六项证据

'''
for title, before, after, detail in groups:
    readme += f'### {title}\n\n{detail}\n\n修正前：images/before/{before}；真实页面修正后：images/live/{after}。\n\n'
readme += '''## 验证边界

- 125% 使用 CSS zoom=1.25 检查桌面溢出并留图；未验证浏览器设置中的原生 125% 缩放。
- 真实 Docker 环境验证了 aria2 缺失；失败/内存让行状态使用与现有 API 格式一致的隔离响应，未人为制造生产磁盘或内存压力。
- 本轮真实 Docker 流程覆盖登录、页面导航、主题保存、下载不可用反馈、图片搜索窗口和个人资料长表单；播放/上传/续传/合集编辑等完整业务由 UI 回归覆盖，前一轮真实流程证据保留在 ../ui-alignment-20261007/。
- 本机 Chromium 已验证；Firefox/Safari、原生移动 App、飞牛网关实机不在本轮真实环境验证范围。
- 原始反馈截图视口不同，左右对照用于缺陷定位；布局尺寸通过固定视口断言核验。部分真实媒体/数据数量不同，不作为样式对照基准。原型内容条件通过独立 fixtures 对齐；报告把真实截图与隔离测试截图分开标注。
'''
(out/'README.md').write_text(readme,encoding='utf8')
parts = ['<!doctype html><html lang="zh-CN"><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title>ImageFind 六项修正验收</title><style>body{margin:0;padding:32px;background:#f7f9fc;color:#182338;font:15px system-ui}h1{font-size:28px}section{margin:32px 0}.pair{display:grid;grid-template-columns:1fr 1fr;gap:18px}figure{margin:0;background:white;padding:14px;border:1px solid #dbe2ed;border-radius:16px}img{max-width:100%;max-height:740px;object-fit:contain}figcaption{padding-bottom:12px;color:#64748b}.gallery{display:grid;grid-template-columns:repeat(auto-fit,minmax(260px,1fr));gap:12px}.gallery img{max-height:220px}a{color:#2460ef}summary{cursor:pointer;font-size:20px;padding:18px}@media(max-width:720px){body{padding:16px}.pair{grid-template-columns:1fr}}</style><h1>ImageFind · 六项 UI 修正验收</h1>']
parts += [f'<p>完整回归 {tests["expected"]}/85 通过 · 真实 Docker 截图 {len(live["results"])} 张 · <a href="README.md">结果与验证边界</a></p>']
for title,before,after,detail in groups:
    parts += [f'<section><h2>{title}</h2><p>{detail}</p><div class="pair">']
    for label, file in [('修正前 · 用户反馈',f'images/before/{before}'),('修正后 · 真实 Docker',f'images/live/{after}')]:
        parts += [f'<figure><figcaption>{label}</figcaption><a href="{file}"><img loading="lazy" src="{file}"></a></figure>']
    parts += ['</div></section>']
for folder,title in [('live','真实 Docker 验收'),('after','六项断言与状态截图（隔离数据）'),('pages','全站浅深主题页面（隔离数据）'),('overlays','全站弹窗、详情及断点（隔离数据）')]:
    parts += [f'<details><summary>{title} · {len(inventory[folder])} 张</summary><div class="gallery">']
    for name in inventory[folder]:
        file=f'images/{folder}/{name}'
        parts += [f'<figure><figcaption>{html.escape(name)}</figcaption><a href="{file}"><img loading="lazy" src="{file}"></a></figure>']
    parts += ['</div></details>']
parts += ['</html>']
(out/'index.html').write_text(''.join(parts),encoding='utf8')
print(json.dumps({'tests':tests,'images':{k:len(v) for k,v in inventory.items()},'report':str(out)},ensure_ascii=False))
