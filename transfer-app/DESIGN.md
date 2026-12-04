# Transfer app design system

This document records the independent native Flutter transfer app as reviewed on 2026-10-16. Its visual authority is the established ImageFind palette and standard Material 3 controls. It is an operating interface for configuring connections, browsing library folders, and monitoring video transfer tasks.

## Direction and composition

The active folder owns the upload action. File transfer and subsequent system parsing remain separate states. Setup explains the two independent logins and requires library-directory verification. The first file viewport shows either folder contents or the truthful connection setup prompt.

Use native app bars and three stable bottom destinations: 文件, 传输, 设置. Keep bottom navigation full width. Center the working content within a maximum width of 680 logical pixels on wider screens; use available width on phones. Settings uses a vertically scrolling form, files a directory list, and transfers a task list with separators. Avoid marketing panels or decorative cards.

## Color and surfaces

Source: `lib/src/theme.dart`.

| Role | Light | Dark |
| --- | --- | --- |
| Primary | #176FE8 | #76A5FF |
| Canvas | #F7F7F4 | #111318 |
| Surface | #FFFFFF | #191C22 |
| Error | #CC3F4D | #FF7B86 |

Material ColorScheme derives complementary semantic colors from the primary seed. Surfaces are flat, with zero card and app-bar elevation. Dividers provide separation. Cards use 16-pixel radii, buttons 12, inputs 14, and bottom sheets 22 at their top corners. Light and dark theme definitions exist; this finish review inspected light screenshots only.

## Typography and controls

Use platform-native UI typography with Chinese glyph support and Material icons. Headline medium is 25 pixels, title large 20, title medium 16, body large 16, body medium 14, and body small 12. Headings use clear weight steps rather than decorative lettering. Body line height is approximately 1.4–1.5. Theme fonts remain system-derived; Chinese screenshot fonts are rendering evidence, not a bundled-font guarantee.

Use standard Material text fields, filled primary buttons, outlined secondary buttons, dropdowns, switches, popup menus, progress indicators, and banners. Android button minimum height is 48 logical pixels; the adaptive Apple theme uses 44. Settings has 20-pixel horizontal padding, 12–16-pixel field spacing, and 20–28-pixel section separation. Bottom navigation is 68 pixels high.

## State and language

Unbound settings say 尚未选择目录. Selection does not imply verified binding. Connection changes that invalidate the binding reset its directory label. Empty files explain setup and provide 设置连接. Loading, directory errors, retry, and empty folders use explicit native states.

Task rows show direction, filename, transfer status, byte counts, optional speed, and applicable progress. Uploaded/registered state and system parsing state are separate labels; completion must not imply indexing. Deduplicated items explain their existing location. Show overflow only when an action exists. Active tasks can expose pause/resume or retry, network policy, and eligible cancellation; completed downloads can expose saving to a phone directory.

Illustrative screenshot task names contain 演示. Do not turn demonstration progress or filenames into product claims. Errors should state the problem and a recoverable next action where available.

## Finish evidence and limits

### 黑屏挂机

传输页标题栏提供低亮度图标入口。挂机界面使用纯黑背景和低亮度灰色文字，仅保留上传/下载速度、剩余文件数、整体进度和必要状态。信息块每 30 秒换位置；未知大小显示进度未知。单击短暂提示双击退出，双击或系统返回恢复原页面。挂机模式独立保持前台亮屏，即使暂停、断网或任务结束也不自动退出。仅调整当前窗口亮度和系统栏，切后台释放窗口效果，返回恢复挂机，退出恢复原亮度及常亮规则，不改系统亮度或用户常亮设置。

Reviewed Flutter-rendered screenshots: `../dist/transfer-app-ui/{files,transfers,settings}-{320,390,840}.png`.

| Material finding | Final verdict | Visible evidence |
| --- | --- | --- |
| Misleading unbound directory label | Resolved | Settings shows 尚未选择目录 when unbound. |
| Empty finished-task action menu | Resolved | Deduplicated task has no overflow control; active task retains its menu. |
| Tablet stretching | Resolved | Wider settings and transfer screens have a centered bounded working column and full-width navigation. |

Final UI disposition: ship. No material findings remain from the bounded review; no regressions were visible in the fix batch. The screenshots show readable narrow layouts.

This record describes UI evidence and source tokens. It does not certify device behavior, screen-reader output, enlarged text, production authentication, transfer reliability, encryption, cloud services, or backend indexing. Dark-mode rendering was not visually reviewed. No production API or device validation is claimed.
