---
name: ImageFind 私人媒体空间原型
description: 清爽浅色、蓝色点缀、摄影封面优先的私人媒体库
colors:
  bg: "#f8fafc"
  surface: "#fff"
  soft: "#f0f3f7"
  text: "#182132"
  muted: "#657184"
  line: "#e7ebf0"
  brand: "#2463eb"
  brand-soft: "#eaf0fe"
  green: "#18785b"
  amber: "#956119"
  red: "#b93d4d"
  dark-bg: "#10151e"
  dark-surface: "#181f2b"
  dark-soft: "#222c3a"
  dark-text: "#edf2f9"
  dark-muted: "#a0adc0"
  dark-line: "#2b3646"
  dark-brand: "#80a8ff"
  dark-brand-soft: "#243653"
  dark-green: "#7cd7b1"
  dark-amber: "#efc77f"
  dark-red: "#ff9aa8"
typography:
  headline:
    fontFamily: '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
    fontSize: "28px"
    fontWeight: 650
    lineHeight: 1.35
    letterSpacing: "-.03em"
  title:
    fontSize: "19px"
    fontWeight: 650
    lineHeight: 1.4
    letterSpacing: "-.02em"
  body:
    fontFamily: '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
    fontSize: "14px"
    lineHeight: 1.6
  feature:
    fontSize: "32px"
    fontWeight: 550
    lineHeight: 1.4
    letterSpacing: ".06em"
rounded:
  field: "8px"
  button: "9px"
  cover: "10px"
  panel: "12px"
  feature: "14px"
  dialog: "16px"
spacing:
  control-gap: "8px"
  inline-gap: "12px"
  grid-gap: "18px"
  stack-gap: "20px"
  panel-padding: "24px"
components:
  button-primary:
    backgroundColor: "{colors.brand}"
    textColor: "{colors.surface}"
    rounded: "{rounded.button}"
    padding: "9px 16px"
  panel:
    backgroundColor: "{colors.surface}"
    rounded: "{rounded.panel}"
    padding: "24px"
  nav-active:
    backgroundColor: "{colors.brand-soft}"
    textColor: "{colors.brand}"
    rounded: "{rounded.button}"
    padding: "10px 14px"
---

# Design System: ImageFind 私人媒体空间原型

## Overview

本文件只约束 `prototype/web-redesign` 独立原型。依据本目录 `styles.css`、`controls.css`、`app.js`、`controls.js`、`index.html`、`README.md` 与仓库 `PRODUCT.md` 提取；前端代码是实际呈现的依据，不代表生产系统已经采用此设计。

已批准方向为清爽、可信、私密的媒体应用：浅色蓝色品牌，摄影封面承担主要色彩；浏览、播放、搜索优先，管理入口按组收拢。首页以一张宽幅继续观看卡和两张小卡为核心，桌面和手机均作为完整体验设计。使用原生 HTML/CSS/JavaScript 实现，无 ImageGen 效果图、外部字体或运行依赖。

## Colors

`--bg` 是冷浅灰页面底，`--surface` 是内容与导航白色表面，`--soft` 用于输入、弱按钮和占位。正文、辅助文字、分隔线分别使用 `--text`、`--muted`、`--line`。`--brand` 与 `--brand-soft` 表示链接、选中导航、标签及进度；完成、等待、失败对应 green、amber、red，始终伴随文字状态。

深色通过 `:root[data-theme=dark]` 同名变量覆盖，前置 token 中 `dark-` 为文档映射名。设置页支持浅色、深色、跟随系统；跟随系统监听媒体查询变化。实心主按钮、上传图标与开关轨道实际固定为浅色品牌蓝配白字，不跟随深色 `--brand` 变浅。

摄影文字采用白色和局部深色渐变遮罩。渐变只服务封面可读性，不铺满管理页面。

## Typography

系统无衬线字体栈见 frontmatter，无外部字体请求。标题使用 650，普通卡片标题多用 550；正文遵循浏览器正常字重。字号按场景选取，代码没有统一比例字号系统。

| 用途 | 桌面 | ≤720px |
| --- | --- | --- |
| 页面 h1 | 28px / 1.35 | 25px；极窄页面头 23px |
| 分区 h2 | 19px / 1.4 | 18px |
| 首页封面标题 | 32px / 550 | 30px；≤359px 为 27px |
| 媒体卡标题 | 14px / 550 | 14px |
| 正文 | 14px / 1.6 | 14px |
| 媒体卡辅助信息 | 12px | 11px |
| 表单、筛选、按钮 | 12–14px | 主要操作 12–14px |

封面标题在 ≤1180px 为 28px，721–900px 为 25px；移动断点再次覆写。登录摄影标题为 40px，手机 26px。视频描述最大 65ch，行高 1.9。时长使用等宽数字。细小的时间、角标和底栏标签允许 10–11px，不宜扩展到主要功能正文。

## Layout

| 视口 | 实际布局 |
| --- | --- |
| 默认桌面 | 固定侧栏 218px；顶栏高 80px；内容最大宽 1660px，内边距 32px 40px 28px |
| ≥1600px | 内容内边距 40px 56px；首页主卡最小高 370px；媒体列间距 26px |
| ≤1180px | 侧栏 190px；内容 28px 26px；媒体 3 列；播放器侧栏移到下方 |
| 721–900px | 侧栏收为 76px 图标轨道；内容 25px 22px；设置导航横排 |
| ≤720px | 隐藏侧栏；顶栏 65px；内容 25px 20px 100px；媒体 2 列；合集 1 列 |
| ≤359px | 内容左右 15px；播放器控制条换行，隐藏后退十秒按钮 |

桌面继续观看为 `1.75fr 1fr`、间距 18px，右侧两张小卡竖排；中等宽度改 `1.5fr 1fr`。手机主卡独占一行，下方两张小卡并排。默认媒体网格四列，间距 23px 18px；封面 16:10，≥1600px 为 16:9，手机为 1.38。合集默认三列，播放器默认主区加 270px 侧区。

手机底栏固定五项：首页、搜索、中央上传、我的、更多。高度为 `69px + safe-area-inset-bottom`，内容预留底部空间；Toast 与演示控制器上移到 86px。列表、任务和搜索结果在手机重新排布，避免沿用桌面五列表格。桌面分组为主要浏览、我的内容、管理。

## Elevation & Depth

常规卡片和面板以底色、留白及细分隔线构成层次，默认无阴影。弹窗和演示控制器使用 `--shadow`：浅色 `0 20px 70px #14243c24`，深色 `0 20px 70px #0008`；Toast 为 `0 5px 20px #0002`。弹窗遮罩为 `#111c2d70`。

按钮和链接颜色过渡 180ms，媒体图片缩放 350ms，主封面 800ms；页面进入 220ms，Toast 200ms，骨架呼吸 1.4s。系统减少动画偏好关闭动画与过渡；设置中的减少动画开关也关闭动画与过渡。

## Shapes

形状柔和但克制：输入 8px、按钮 9px、封面 10px、面板 12px、主封面 14px、弹窗 16px。手机主封面 12px、封面 9px、弹窗 14px。人物头像为圆形，普通面板避免胶囊化。SVG 使用 24×24 viewBox，默认显示 20px，描边 1.7、圆端点与圆连接。

## Components

- **按钮与筛选：** 常规按钮最小高 42px，手机 44px，内边距 9px 16px；主按钮蓝底白字，弱按钮 soft 底，描边按钮 1px line。悬停亮度 .97，按下下移 1px，禁用透明度 .45。筛选采用普通按钮组与 `aria-pressed`，不是 ARIA tabs 键盘模型。
- **媒体卡：** 图片裁切 `object-fit:cover`，时长叠于右下，标题在图下，更多操作独立。悬停缩放 1.04，播放提示也在 `focus-within` 出现；缺图显示“暂无封面”。首页主卡缩放 1.025。
- **单列媒体卡：** 每行一个上图下文的大卡片，最大宽度 960px 居中，16:9 封面占满卡片宽度，卡片间距 36px／手机 24px。图下内容内边距 24px 28px／手机 18px。标题桌面 22px、手机 18px；简介桌面 15px、手机 14px，最多两行；元信息包括分类、日期、时长、4K。播放、收藏与更多操作独立显示，批量选择叠在封面左上。网格仍保持原密度。
- **自绘选择器：** 隐藏原生 select 仅保留表单值；可见组件是 `combobox` 与 `listbox`，支持选中、悬停、禁用和浅深主题。触发器至少 44px；菜单桌面行高至少 42px、手机 44px，最大高度 280px，边缘自动向上展开、宽度不超出屏幕。弹窗内菜单加入同一原生 dialog 顶层以避免遮罩和裁切。鼠标点击无外扩蓝框；键盘 `focus-visible` 使用 2px brand 焦点环。
- **文件与批量选择：** 文件 input 隐藏，设计后的 44px 按钮打开系统文件选择器，摘要使用 `aria-live`。批量 checkbox 保留真实输入的键盘和选择语义，外观由描边方框与 SVG 勾构成，44px 命中区；没有残留系统按钮或方框。
- **上传入口：** 上传中心删除重复引导卡；桌面保留标题右侧上传按钮且隐藏同页顶栏按钮，手机只保留底栏上传。正常与空状态均遵守唯一入口，新建下载是独立操作。
- **输入与搜索：** 表单字段最小高 44px，bg 底与 1px line，聚焦字段边框转 brand。搜索表单支持 Enter 提交，`Ctrl+K` / `⌘K` 聚焦搜索；手机跳到搜索页后聚焦输入。
- **导航：** 选中项 brand-soft 底配 brand 字；桌面链接使用 `aria-current=page`，收窄时保留 title。Hash 路由支持前进、后退；二级页有返回链接。路由变化更新文档标题并滚到顶部。
- **播放器：** 照片、计时器、自绘 range 时间轴、章节跳转、1/1.5/2 倍速、静音状态与浏览器全屏。时间轴保留真实 range 的键盘操作，44px 命中高度、4px 轨道、14px 白色手柄与品牌蓝已播放段，兼容 WebKit／Firefox 的伪元素。播放器空白区域 Space 切换播放；输入、链接、按钮和弹窗内不触发该快捷键。
- **弹窗与反馈：** 原生 `dialog.showModal()`、标题关联，Esc 和遮罩外点击关闭；关闭时在原触发节点仍存在的情况下恢复焦点。Toast 使用 `role=status` 与 `aria-live=polite`。状态用颜色、文字、进度共同表达。
- **可访问性记录：** 提供跳到内容链接、图标按钮标签、图片替代文字、选择态与开关语义；通用焦点为 2px brand、偏移 4px。搜索使用整个容器的 `:focus-within` 焦点环，2px brand、偏移 3px。此为实现描述，不是 WCAG 合规认证；路由重绘未主动把焦点移到 main，应在后续可访问性检查中关注。
- **原型边界：** 不连接后端或 NAS，不上传文件，不运行识别，不播放真实视频或音轨。关键词搜本地示例，图片匹配固定；文件选择仅取名称/大小，地址不被访问。主题、收藏、喜欢、名称尝试保存 localStorage；合集、来源、标签、人物与任务仅当前会话。导出仅产生原型偏好 JSON。演示控制器提供正常、加载、空、错误状态。照片来源与启动方式见 README。

## Do's and Don'ts

- **Do** 保持内容先于管理，用真实照片资产的离线副本构成封面，并明确演示数据。
- **Do** 沿用语义色变量和桌面分组导航；≤720px 使用顶部导航与频道，无底栏。移动端以双列封面与两行标题呈现浏览内容，管理功能通过头像菜单及底部面板进入。
- **Do** 让操作具备可见状态、文字反馈和键盘入口；新增流程继续校验焦点、200% 缩放与减少动画。
- **Don't** 把存储路径、服务端参数或模型细节放在首页主视觉位置。
- **Don't** 将照片标题解读为真实地点识别、把模拟连接写成真实服务成功，或宣称原型实现了后端能力。
- **Don't** 将本文件的原型约定自动覆盖仓库级设计系统或生产代码。

## 移动端结构（最新修订）

`mobile.js` 与 `mobile.css` 仅在 ≤720px 启用移动呈现。首页使用 52px 顶栏、44px 频道，内容左右 12px、列间距 10px、16:9 封面，标题 14px。单列标题 18px，详细信息在播放器展示。手机与桌面分别保存视图偏好。

二级页提供紧凑返回顶栏。搜索框嵌入顶栏；播放简介、章节及目录使用 details/summary；任务仅呈现名称、状态、进度、必要操作和失败原因。设置分类拥有 Hash 子路由。复杂管理操作使用底部 dialog 面板，保持自绘菜单及真实表单语义。关闭重绘后的面板时按原操作标识恢复焦点。

头像菜单包含原型说明和演示状态入口。移动端不呈现宣传页脚、概览统计及重复上传入口。截图与回归记录见 `review/mobile-final/`。
