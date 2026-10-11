# 正式前端迁移基线（迁移开始前记录）

记录时间：迁移实施开始前，Windows 开发机，仓库 `imagefind`，分支 `main`。

## 1. 构建基线

命令：`cd frontend && npm run build`（`tsc -b && vite build`）

结果：**通过**

```
dist/index.html                   1.21 kB │ gzip:   0.59 kB
dist/assets/index-VdGC4dc7.css  272.34 kB │ gzip:  47.86 kB
dist/assets/index-DwKix6zF.js   493.46 kB │ gzip: 141.72 kB
dist/assets/hls-CgexCc5Z.js     508.81 kB │ gzip: 157.31 kB
✓ built in 1.70s
```

已知既有告警（非本次引入，不阻塞）：

- `(!) Some chunks are larger than 500 kB after minification` — 主包 493 kB 接近阈值，hls 分包 508 kB 超阈值。
- PowerShell 把 Vite 写入 stderr 的 reporter 文本包装成 `NativeCommandError` 显示；进程退出码为 0。

## 2. Lint 基线

命令：`cd frontend && npm run lint`（`eslint .`）

结果：**通过，无告警**（exit code 0）。

## 3. UI 测试基线

命令：`cd frontend && npm run test:ui`（`playwright test`）

结果：**67 passed / 11 failed，耗时 4.1 分钟**

失败的全部 11 项均为同一类原因：**缺少本机平台（win32）视觉快照**，不是断言或功能失败。测试按 Playwright 的 `toMatchSnapshot` 命名规则查找 `<name>-<platform>.<ext>`，仓库内只提交了 `-linux` 快照（CI 在 Linux 上生成），因此本地首次运行时 11 项写入 actual 并报 `A snapshot doesn't exist at ...-win32.json`。

失败的 11 项：

| 测试 | 缺失快照 |
| --- | --- |
| desktop home and tag management visual contract | `desktop-home-win32`, `desktop-tags-win32` |
| mobile navigation keeps every page reachable | `mobile-home-win32`, `mobile-more-win32`, `mobile-library-win32` |
| mobile app hierarchy uses immersive secondary screens and system history | `mobile-series-win32`, `mobile-uploads-win32`, `mobile-tags-win32`, `mobile-actors-win32`, `mobile-search-win32`, `mobile-player-win32` |
| settings and icons stay usable at 320/390/768/1024/1440px | `settings-<width>-win32` |
| appearance follows the system and allows an explicit override | `settings-dark-1024-win32` |
| mobile more uses the dark app palette when following the system | `mobile-more-dark-win32` |
| profile, collections, upload state and settings sections work on mobile | `mobile-profile-win32` |

运行同时生成 64 个未跟踪的 `frontend/tests/ui.spec.ts-snapshots/*-win32.{json,png}` 文件，作为本机视觉基线保留。

**结论：迁移前无真实测试失败。** 后续回归只以「非快照缺失类失败」为新增问题，并以这 64 个 win32 快照作为本机视觉比较基准。

## 4. 迁移前已存在的工作区改动

迁移开始前工作区已包含大量未提交改动（后端、fnos、文档、前端），其中与本轮直接相关的是：

- `frontend/src/App.tsx`、`frontend/src/api.ts`、`frontend/src/styles.css`（已修改）
- `frontend/package.json`、`frontend/package-lock.json`、`frontend/playwright.config.ts`（已修改）
- `frontend/tests/ui.spec.ts`、`frontend/tests/fnos.spec.ts` 及 12 个 `*-linux` 快照（已修改；快照差异为页面高度等尺寸变化）

本轮实施保留以上全部改动，不做回退。

## 5. 代码规模基线

| 文件 | 行数 | 字节 |
| --- | --- | --- |
| `frontend/src/App.tsx` | 2327 | 371,563 |
| `frontend/src/styles.css` | 1443（格式密集） | 288,644 |
| `frontend/src/api.ts` | 178 | 7,630 |
| `frontend/tests/ui.spec.ts` | 约 4600 | 213,280 |

## 6. 环境边界（未验证的环境能力）

以下能力在本地开发机无法端到端验证，后续交付需明确标注，不以模拟测试替代：

- 真实 NAS / fnOS 环境下的网关子路径部署与媒体鉴权（仅能通过 mock 验证请求形态）。
- 真实 GPU 推理、真实视频转码与长时上传的端到端表现。
- Linux 平台视觉快照（本机只能生成 win32 快照；`-linux` 快照需在 CI 复核）。
