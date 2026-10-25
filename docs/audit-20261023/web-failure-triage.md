# Web 失败分诊

原始结果：57 失败、182 通过、1 跳过。编号对应 web-failures.json，完整复现信息见 web-failure-evidence/。这些是测试失败数，不是独立产品缺陷数。

|编号|测试|初步分类|证据/后续|
|---|---|---|---|
|1|tests/library-workflows.spec.ts:11:39 › mobile header keeps touch targets separate at 320|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|2|tests/media-player-fixes.spec.ts:70:39 › player fixes: menus, source switch and picture fit at 320px|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|3|tests/media-player-fixes.spec.ts:70:39 › player fixes: menus, source switch and picture fit at 390px|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|4|tests/library-workflows.spec.ts:52:1 › example tag can choose frames and preview without applying tags|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|5|tests/media-player-fixes.spec.ts:70:39 › player fixes: menus, source switch and picture fit at 768px|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|6|tests/media-player-fixes.spec.ts:70:39 › player fixes: menus, source switch and picture fit at 1440px|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|7|tests/media-player-fixes.spec.ts:91:31 › player fixes: return preserves long feed and keeps loading at 1440px|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|8|tests/media-player-fixes.spec.ts:184:41 › search keeps results and retries submitted conditions at 320|产品反馈重复 + 定位器歧义|搜索错误同时渲染两个重试入口，见 F09。|
|9|tests/media-player-fixes.spec.ts:184:41 › search keeps results and retries submitted conditions at 390|产品反馈重复 + 定位器歧义|搜索错误同时渲染两个重试入口，见 F09。|
|10|tests/media-player-fixes.spec.ts:184:41 › search keeps results and retries submitted conditions at 768|产品反馈重复 + 定位器歧义|搜索错误同时渲染两个重试入口，见 F09。|
|11|tests/media-player-fixes.spec.ts:184:41 › search keeps results and retries submitted conditions at 1440|产品反馈重复 + 定位器歧义|搜索错误同时渲染两个重试入口，见 F09。|
|12|tests/media-player-fixes.spec.ts:234:42 › compact footer touch targets and settings at 844px|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|13|tests/ui-hardening.spec.ts:15:67 › portrait controls remain usable on short screen 844|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|14|tests/ui-hardening.spec.ts:15:67 › portrait controls remain usable on short screen 640|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|15|tests/player-visible-frame.spec.ts:5:66 › decoded frame stays visible after rotation 1440 portrait=false|真实解码等待超时，根因未定|桌面 VP8 requestVideoFrameCallback 超时；手机同组通过，需单独排查录制样本和浏览器媒体状态。|
|16|tests/ui.spec.ts:557:1 › desktop home and tag management visual contract|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|17|tests/ui.spec.ts:630:1 › home shelves open bounded browse views and preserve browser navigation|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|18|tests/player-visible-frame.spec.ts:5:66 › decoded frame stays visible after rotation 1440 portrait=true|真实解码等待超时，根因未定|桌面 VP8 requestVideoFrameCallback 超时；手机同组通过，需单独排查录制样本和浏览器媒体状态。|
|19|tests/ui.spec.ts:693:1 › mobile navigation keeps every page reachable|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|20|tests/ui.spec.ts:736:1 › mobile app hierarchy uses immersive secondary screens and system history|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|21|tests/ui.spec.ts:830:3 › settings and icons stay usable at 320px|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|22|tests/ui.spec.ts:830:3 › settings and icons stay usable at 390px|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|23|tests/ui.spec.ts:830:3 › settings and icons stay usable at 768px|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|24|tests/ui.spec.ts:830:3 › settings and icons stay usable at 1024px|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|25|tests/ui.spec.ts:830:3 › settings and icons stay usable at 1440px|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|26|tests/ux-refinement.spec.ts:27:1 › closing while compatibility is preparing releases its lease|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|27|tests/ui.spec.ts:1245:1 › mobile account menu covers content and management entries and closes every way|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|28|tests/ui.spec.ts:1456:1 › appearance follows the system and allows an explicit override|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|29|tests/ui.spec.ts:1483:1 › appearance shortcut controls theme and cover privacy on desktop and mobile|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|30|tests/ui.spec.ts:1527:1 › mobile account menu uses the dark app palette when following the system|视觉基线差异|需要逐项比较 actual JSON 与原基线；不可批量覆盖快照。|
|31|tests/ui.spec.ts:1543:1 › profile, collections, upload state and settings sections work on mobile|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|32|tests/ui.spec.ts:1720:1 › resource panel explains and manually verifies legacy rclone processes|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|33|tests/ui.spec.ts:1740:1 › storage page separates AI, rclone and OpenList temporary usage|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|34|tests/ui.spec.ts:1758:1 › remote source capacity supports a truthful manual override when OpenList omits quota|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|35|tests/ui.spec.ts:1781:1 › upload completion stays on the current page and exposes WebDAV transfer stages|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|36|tests/ui.spec.ts:1873:1 › mobile upload records clean noisy names, expose status hierarchy and stay contained|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|37|tests/ui.spec.ts:2247:1 › continue watching covers use gateway media auth and loading indicators stay centered|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|38|tests/ui.spec.ts:2351:1 › task centre owns only ai and scan lanes and keeps every count honest|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|39|tests/ui.spec.ts:2569:1 › custom player exposes Quark-style controls, keyboard seeking and touch fast play|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|40|tests/ui.spec.ts:2754:1 › writes a complete light and dark UI audit for desktop and mobile|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|41|tests/ui.spec.ts:2820:1 › redesign overlays, details and breakpoints have review evidence|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|42|tests/ui.spec.ts:2924:1 › form controls are self-drawn and icons stay on the UI scale|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|43|tests/ui.spec.ts:2977:1 › no page renders its eyebrow twice and grouped pages name their navigation group|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|44|tests/ui.spec.ts:3161:1 › task centre announces a paused queue and offers the symmetric resume|已核对的测试契约漂移|当前组件/文案与旧断言不同；修复断言后继续执行后半段，不能据此宣称整条流程通过。|
|45|tests/ui.spec.ts:3292:1 › settings storage reconciles categories and reports what cleanup actually freed|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|46|tests/ui.spec.ts:3341:1 › task centre cleanup purges on the server and never claims to free disk space|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|47|tests/ui.spec.ts:3378:1 › settings renders its shell before models and storage arrive|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|48|tests/ui.spec.ts:3403:1 › redesigned library uses real filters, keeps independent views and reports partial favorites|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|49|tests/ui.spec.ts:3424:1 › expanded controls fit every breakpoint and restore keyboard focus|待复核|保留原始失败；尚未证明是产品缺陷或环境影响。|
|50|tests/ui.spec.ts:3558:5 › mobile single navigation offset direct 360|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|51|tests/ui.spec.ts:3558:5 › mobile single navigation offset direct 390|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|52|tests/ui.spec.ts:3558:5 › mobile single navigation offset direct 720|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|53|tests/ui.spec.ts:3558:5 › mobile single navigation offset gateway 360|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|54|tests/ui.spec.ts:3558:5 › mobile single navigation offset gateway 390|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|55|tests/ui.spec.ts:3558:5 › mobile single navigation offset gateway 720|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|56|tests/ui.spec.ts:3605:3 › auth successful transition restores mobile shell login|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
|57|tests/ui.spec.ts:3605:3 › auth successful transition restores mobile shell setup|已核对的测试契约漂移|旧辅助函数只查 content 的直接 page 子元素；RetainedPage 包装导致 child=null，未进入后续布局断言。|
