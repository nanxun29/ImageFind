# UI test contract inventory — `frontend/tests/ui.spec.ts`

> **What this document is.** A literal, exhaustive inventory of every DOM contract the Playwright UI suite
> depends on, so `frontend/src/App.tsx` can be refactored and restyled without silently breaking tests, and so
> the tests that *must* be rewritten can be picked deliberately instead of discovered by a red build.
>
> **Source of truth.** `frontend/tests/ui.spec.ts` — 2 822 lines, 213 KB, **74 `test(...)` declarations**
> (one of them is parametrised over 5 widths, so 78 test instances at runtime). Every line number below refers
> to that file at the revision analysed here. Test names are quoted verbatim.
>
> **How the inventory was produced.** Programmatically: every `locator(...)`, `querySelector(...)`,
> `querySelectorAll(...)`, `closest(...)`, `getByRole/getByText/getByLabel/getByPlaceholder/getByTitle`,
> `rect(...)` argument in the file was extracted with its line number, mapped to the enclosing test, and
> deduplicated. The tables are therefore complete for this file, not samples. Selectors in **root-level
> fixtures** (lines 1–242) are attributed to `<preamble/fixtures>`, `<helper mockApi>`,
> `<helper visualSnapshot>`, `<helper openSettings>`, `<helper openAuditPage>`.
>
> **Vocabulary.** "contract" = something the tests read from the DOM and assert on. Restyling is safe as long
> as a contract is preserved; renaming/removing/moving the element that carries it is a breaking change.

---

## 0. Harness facts that bound everything else

| fact | value |
|---|---|
| config | `frontend/playwright.config.ts` |
| `testDir` | `./tests` (ui.spec.ts only; `fnos.spec.ts` is ignored) |
| `baseURL` | `http://127.0.0.1:${PLAYWRIGHT_PORT \|\| 4173}` |
| `webServer` | `npm run dev -- --host 127.0.0.1 --port <port>` (Vite dev server; `reuseExistingServer` outside CI) |
| `use.locale` | `zh-CN` (all Chinese name strings below are matched against this locale) |
| `use.timezoneId` | `Asia/Shanghai` |
| `use.colorScheme` | `light` |
| `use.viewport` | **not set** → the framework default 1280×720 is never relied upon: *every* test calls `page.setViewportSize` itself |
| `use.storageState` | **not set** → no cookie/localStorage seeding |
| `timeout` | 90 000 ms per test (`writes a complete light and dark UI audit…` raises it to 600 000 ms) |
| `expect.timeout` | 30 000 ms |
| `expect.toHaveScreenshot` | `{ animations: "disabled", maxDiffPixelRatio: 0.01 }` |
| snapshot dir | `frontend/tests/ui.spec.ts-snapshots/`, one `-linux` and one `-win32` variant per snapshot |
| output dir | `../.playwright-results` |

Viewports actually used, and where (set with `page.setViewportSize`):

| width × height | used by |
|---|---|
| 320×780 | `video covers…` (L342), `mobile more closes on browser back…` (L525), `mobile controls meet touch sizing…` (L966), `backup restore shows a short authentication error…` (L797), `failed upload status…` (L2302), `settings and icons stay usable at 320px` (L486) |
| 390×844 | `search focus…` (L285), `home shelves…` (L304), `mobile navigation keeps every page reachable` (L366), `mobile app hierarchy…` (L403), `mobile home syncs its column layout…` (L445), `mobile bottom bar has five destinations…` (L820), gateway tests (L898, L937, L1011), `appearance shortcut…` (L1107), `mobile more uses the dark app palette…` (L1123), `profile, collections, upload state…` (L1134), storage tests (L1279, L1315, L1333), upload tests (L1356, L1440), `recycle bin…` (L1588), `search supports five recognition types…` (L1665), thumbnails (L1705), `continue watching covers…` (L1763), `player attempts compatible HLS…` (L1833), profile cleanup (L2046), `mobile player contains long curated titles…` (L2118), player collection (L2138), task centre mobile pass (L2023) |
| 390×844 + `isMobile:true, hasTouch:true` | `mobile touch taps reach player controls…` (L2162, own `browser.newContext`) |
| 390×780 | `settings and icons stay usable at 390px` (L486) |
| 390×700 | gateway viewport probe (L1040) |
| 412 | `critical pages stay horizontally contained…` (L2338, loop) |
| 768×900 | settings loop (L486) |
| 1024×800 | upload/collection/player/WebDAV/settings/`AI status` tests |
| 1024×900 | `backup download and restore…` (L764), settings loop (L486) |
| 1024×768 | gateway test desktop pass (L1053) |
| 1024×820 | eyebrow test desktop pass (L2408) |
| 1280×900 | last 9 task/upload/storage tests (L2486 … L2803) |
| 1440×900 | `desktop home and tag management…` (L245), `search focus…` (L278), `source, search and recommendation cards…` (L981), `desktop primary text…` (L1697), `upload cards keep selection…` (L1484), `form controls are self-drawn…` (L2350), settings loop (L486), audit desktop pass (L2266) |

### 0.1 Test index

| # | declaration line | test title | old-mobile-shell coupling |
|---|---|---|---|
| 1 | L244 | `desktop home and tag management visual contract` | — |
| 2 | L277 | `search focus and mobile filters remain contained` | Tier B (navigation path) |
| 3 | L303 | `home shelves open bounded browse views and preserve browser navigation` | — |
| 4 | L341 | `video covers summarize classification tags without crowding mobile cards` | — |
| 5 | L365 | `mobile navigation keeps every page reachable` | **Tier A** (hard conflict) |
| 6 | L402 | `mobile app hierarchy uses immersive secondary screens and system history` | **Tier A** (hard conflict) |
| 7 | L444 | `mobile home syncs its column layout and keeps actions in video details` | — |
| 8 | L485 | `settings and icons stay usable at ${width}px` | **Tier A** (hard conflict) |
| 9 | L524 | `mobile more closes on browser back and keeps each item centered` | **Tier A** (hard conflict) |
| 10 | L554 | `upload picker appends and removes multiple files` | — |
| 11 | L573 | `upload batch metadata survives closing the dialog while chunks continue` | — |
| 12 | L615 | `collection default categories can be saved and propagated` | — |
| 13 | L640 | `nested collection directories stay usable on mobile` | Tier B (navigation path) |
| 14 | L670 | `player time markers stay inside the player and support complete editing` | — |
| 15 | L704 | `WebDAV settings expose the write target and save without storing credentials` | — |
| 16 | L730 | `WebDAV address stays on the native port when the page uses the gateway` | — |
| 17 | L744 | `mobile home pull gesture refreshes all visible dashboard resources` | — |
| 18 | L763 | `backup download and restore stay usable on desktop and mobile` | — |
| 19 | L796 | `backup restore shows a short authentication error without retaining the password` | Tier B (navigation path) |
| 20 | L819 | `mobile bottom bar has five destinations and more supports every close method` | **Tier A** (hard conflict) |
| 21 | L897 | `gateway SSO recovers without a cookie and persists its scoped session header` | **Tier A** (hard conflict) |
| 22 | L936 | `concurrent gateway 401 responses share one session renewal` | — |
| 23 | L965 | `mobile controls meet touch sizing and video cards support keyboard activation` | Tier B (navigation path) |
| 24 | L980 | `source, search and recommendation cards support keyboard activation` | — |
| 25 | L1010 | `gateway subpath prefixes API and media URLs without adding fnOS close actions` | Tier B (navigation path) |
| 26 | L1058 | `appearance follows the system and allows an explicit override` | — |
| 27 | L1084 | `appearance shortcut controls theme and cover privacy on desktop and mobile` | — |
| 28 | L1122 | `mobile more uses the dark app palette when following the system` | **Tier A** (hard conflict) |
| 29 | L1133 | `profile, collections, upload state and settings sections work on mobile` | Tier B (navigation path) |
| 30 | L1203 | `settings installs each AI model independently and keeps progress on its row` | — |
| 31 | L1245 | `settings repairs an installed model whose runtime is unavailable` | — |
| 32 | L1278 | `settings exposes domestic pip source and an independent proxy switch` | Tier B (navigation path) |
| 33 | L1294 | `resource panel explains and manually verifies legacy rclone processes` | — |
| 34 | L1314 | `storage page separates AI, rclone and OpenList temporary usage` | Tier B (navigation path) |
| 35 | L1332 | `remote source capacity supports a truthful manual override when OpenList omits quota` | Tier B (navigation path) |
| 36 | L1355 | `upload completion stays on the current page and exposes WebDAV transfer stages` | — |
| 37 | L1394 | `upload center paginates history while global state keeps resumable tasks` | — |
| 38 | L1439 | `mobile upload records clean noisy names, expose status hierarchy and stay contained` | Tier B (navigation path) |
| 39 | L1483 | `upload cards keep selection, status, content and actions in stable columns` | — |
| 40 | L1539 | `upload filters keep the list, summary and pagination on the same result set` | — |
| 41 | L1563 | `multi-file upload keeps an independent optional title for every video` | — |
| 42 | L1587 | `recycle bin has loading, empty, restore and permanent-delete states` | Tier B (navigation path) |
| 43 | L1634 | `AI status never renders placeholder conclusions before the response arrives` | — |
| 44 | L1651 | `AI status retains the last verified device after a model is unloaded` | — |
| 45 | L1664 | `search supports five recognition types, timed subtitle excerpts and image filter correction` | — |
| 46 | L1696 | `desktop primary text does not regress to undersized labels` | — |
| 47 | L1704 | `thumbnails expose loading, missing and error placeholders without broken images` | — |
| 48 | L1725 | `player deletion chooses source handling and requires a second confirmation` | — |
| 49 | L1743 | `transfer center exposes upload and system aria2 download flows` | — |
| 50 | L1762 | `continue watching covers use gateway media auth and loading indicators stay centered` | — |
| 51 | L1832 | `player attempts compatible HLS only once after native playback fails` | — |
| 52 | L1850 | `desktop upload center opens the task list while the top action opens the picker` | — |
| 53 | L1861 | `task centre owns only ai and scan lanes and keeps every count honest` | — |
| 54 | L2045 | `profile collections support multi-select cleanup without deleting videos` | — |
| 55 | L2074 | `custom player exposes Quark-style controls, keyboard seeking and touch fast play` | — |
| 56 | L2117 | `mobile player contains long curated titles and control intrinsic widths` | — |
| 57 | L2137 | `player can create a collection and add the current video` | — |
| 58 | L2161 | `mobile touch taps reach player controls instead of the gesture surface` | — |
| 59 | L2231 | `model health is shown on its component and shared runtime is summarized once` | — |
| 60 | L2251 | `writes a complete light and dark UI audit for desktop and mobile` | **Tier A** (hard conflict) |
| 61 | L2301 | `failed upload status is accessible, capped at 99+ and respects reduced motion` | **Tier A** (hard conflict) |
| 62 | L2334 | `critical pages stay horizontally contained across supported viewports` | Tier B (navigation path) |
| 63 | L2349 | `form controls are self-drawn and icons stay on the UI scale` | — |
| 64 | L2401 | `no page renders its eyebrow twice and grouped pages name their navigation group` | Tier B (navigation path) |
| 65 | L2435 | `task centre sidebar badge names its own subject and stays separate from upload failures` | — |
| 66 | L2485 | `task centre searches, sorts and cancels in bulk on the server` | — |
| 67 | L2539 | `identical failures collapse into one group row that can expand` | — |
| 68 | L2588 | `task centre announces a paused queue and offers the symmetric resume` | — |
| 69 | L2622 | `task centre defers to the resource endpoint when a running row is a leftover` | — |
| 70 | L2645 | `upload centre previews its cleanup and deletes exactly what it announced` | — |
| 71 | L2695 | `upload centre batch mode can discard the selected records` | — |
| 72 | L2716 | `settings storage reconciles categories and reports what cleanup actually freed` | — |
| 73 | L2765 | `task centre cleanup purges on the server and never claims to free disk space` | — |
| 74 | L2802 | `settings renders its shell before models and storage arrive` | — |

---

## 1. Locator inventory

### 1.1 ARIA role + accessible name

Every `getByRole` in the suite, with the exact accessible-name source text (Chinese literals preserved).
`exact` shows the `{ exact: … }` option when present (`—` = option absent, i.e. Playwright's default
substring/anchored matching for that role).

Counts by role: `button` ×173, `heading` ×54, `alertdialog` ×14, `dialog` ×10, `switch` ×6, `radio` ×4,
`status` ×3, `navigation` ×3, `tab` ×2, `menuitem` ×2, `form` ×2, `checkbox` ×1, `combobox` ×1, `group` ×1,
`radiogroup` ×1, `slider` ×1.

| role | accessible name (literal source text) | `exact` | test(s) (line) | source line |
|---|---|---|---|---|
| `alertdialog` | `*(no name given)*` | — | player time markers stay inside the player and support complete editing (L695)<br>player time markers stay inside the player and support complete editing (L700)<br>recycle bin has loading, empty, restore and permanent-delete states (L1627)<br>player deletion chooses source handling and requires a second confirmation (L1732)<br>player deletion chooses source handling and requires a second confirmation (L1735)<br>task centre owns only ai and scan lanes and keeps every count honest (L1999)<br>profile collections support multi-select cleanup without deleting videos (L2067)<br>profile collections support multi-select cleanup without deleting videos (L2068)<br>task centre searches, sorts and cancels in bulk on the server (L2534)<br>identical failures collapse into one group row that can expand (L2584)<br>upload centre previews its cleanup and deletes exactly what it announced (L2682)<br>upload centre batch mode can discard the selected records (L2711)<br>settings storage reconciles categories and reports what cleanup actually freed (L2752)<br>task centre cleanup purges on the server and never claims to free disk space (L2796) | const rename=page.getByRole("alertdialog"); |
| `button` | `"AI 与网络"` | — | profile, collections, upload state and settings sections work on mobile (L1191) | await page.getByRole("button", { name: "AI 与网络" }).click(); |
| `button` | `"安装或修复缺失组件"` | — | settings installs each AI model independently and keeps progress on its row (L1240) | const installMissing=page.getByRole("button",{name:"安装或修复缺失组件"}); |
| `button` | `"保存 WebDAV 设置"` | — | WebDAV settings expose the write target and save without storing credentials (L722) | await panel.getByRole("button",{name:"保存 WebDAV 设置"}).click(); |
| `button` | `"保存并应用"` | — | collection default categories can be saved and propagated (L635) | await rules.getByRole("button",{name:"保存并应用"}).click(); |
| `button` | `"保存容量"` | — | remote source capacity supports a truthful manual override when OpenList omits quota (L1348) | await capacity.getByRole("button",{name:"保存容量"}).click(); |
| `button` | `"备份恢复"` | — | backup download and restore stay usable on desktop and mobile (L768)<br>backup restore shows a short authentication error without retaining the password (L806) | await page.getByRole("button", { name: "备份恢复" }).click(); |
| `button` | `"编辑时间点"` | — | player time markers stay inside the player and support complete editing (L694) | await added.getByRole("button",{name:"编辑时间点"}).click(); |
| `button` | `"标记当前位置"` | — | player time markers stay inside the player and support complete editing (L691) | await markerPanel.getByRole("button",{name:"标记当前位置"}).click(); |
| `button` | `"播放与资源"` | — | appearance follows the system and allows an explicit override (L1065)<br>resource panel explains and manually verifies legacy rclone processes (L1299)<br>writes a complete light and dark UI audit for desktop and mobile (L2285) | await page.getByRole("button",{name:"播放与资源"}).click(); |
| `button` | `"创建并加入"` | — | player can create a collection and add the current video (L2156) | await page.getByRole("dialog",{name:"加入合集"}).getByRole("button",{name:"创建并加入"}).click(); |
| `button` | `"创建专用 WebDAV Token"` | — | WebDAV settings expose the write target and save without storing credentials (L725) | await panel.getByRole("button",{name:"创建专用 WebDAV Token"}).click(); |
| `button` | `"存储"` | true | profile, collections, upload state and settings sections work on mobile (L1188)<br>storage page separates AI, rclone and OpenList temporary usage (L1320)<br>remote source capacity supports a truthful manual override when OpenList omits quota (L1341) | await page.getByRole("button", { name: "存储", exact: true }).click(); |
| `button` | `"存储"` | — | settings storage reconciles categories and reports what cleanup actually freed (L2740)<br>settings renders its shell before models and storage arrive (L2817) | await page.locator(".settings-segments").getByRole("button",{name:"存储"}).click(); |
| `button` | `"单列显示"` | — | desktop home and tag management visual contract (L254)<br>desktop home and tag management visual contract (L261)<br>mobile home syncs its column layout and keeps actions in video details (L466) | await expect(page.locator(".home-feed").getByRole("button",{name:"单列显示"})).toHaveCount(0); |
| `button` | `"分类与标签"` | — | desktop home and tag management visual contract (L271)<br>mobile navigation keeps every page reachable (L378)<br>mobile navigation keeps every page reachable (L388) | await page.getByRole("button", { name: "分类与标签" }).click({ force: true }); |
| `button` | `"个人中心"` | — | <helper openAuditPage> (L228)<br>mobile navigation keeps every page reachable (L379)<br>mobile bottom bar has five destinations and more supports every close method (L873) | else{await page.locator(".avatar").click();await page.locator(".account-popover").getByRole("button",{name:"个人中心"}).click()} |
| `button` | `"个人资料"` | — | profile, collections, upload state and settings sections work on mobile (L1155)<br>writes a complete light and dark UI audit for desktop and mobile (L2276) | await page.getByRole("button", { name: "个人资料" }).click(); |
| `button` | `"更多"` | — | <helper openSettings> (L208)<br><helper openAuditPage> (L232)<br>mobile navigation keeps every page reachable (L376)<br>mobile navigation keeps every page reachable (L387)<br>mobile app hierarchy uses immersive secondary screens and system history (L413)<br>mobile more closes on browser back and keeps each item centered (L528)<br>mobile more closes on browser back and keeps each item centered (L532)<br>nested collection directories stay usable on mobile (L655)<br>gateway SSO recovers without a cookie and persists its scoped session header (L922)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1035)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1050)<br>mobile more uses the dark app palette when following the system (L1127)<br>profile, collections, upload state and settings sections work on mobile (L1164)<br>profile, collections, upload state and settings sections work on mobile (L1185)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1474)<br>recycle bin has loading, empty, restore and permanent-delete states (L1609)<br>writes a complete light and dark UI audit for desktop and mobile (L2293)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2326) | await page.getByRole("button", { name: "更多" }).click(); |
| `button` | `"关闭"` | — | upload center paginates history while global state keeps resumable tasks (L1428) | await page.getByRole("button",{name:"关闭"}).click(); |
| `button` | `"关闭回收站"` | — | recycle bin has loading, empty, restore and permanent-delete states (L1629) | await dialog.getByRole("button",{name:"关闭回收站"}).click(); |
| `button` | `"管理"` | true | profile collections support multi-select cleanup without deleting videos (L2063) | await page.locator(".profile-videos").getByRole("button",{name:"管理",exact:true}).click(); |
| `button` | `"管理"` | — | writes a complete light and dark UI audit for desktop and mobile (L2281) | await page.locator(".profile-videos").getByRole("button",{name:"管理"}).click(); |
| `button` | `"管理合集"` | — | collection default categories can be saved and propagated (L628)<br>nested collection directories stay usable on mobile (L657)<br>profile, collections, upload state and settings sections work on mobile (L1171) | await page.getByRole("button",{name:"管理合集"}).click(); |
| `button` | `"后台继续"` | true | upload batch metadata survives closing the dialog while chunks continue (L606)<br>upload batch metadata survives closing the dialog while chunks continue (L607) | await expect(page.getByRole("button",{name:"后台继续",exact:true})).toBeVisible(); |
| `button` | `"后台生成备份"` | — | backup download and restore stay usable on desktop and mobile (L772) | await page.getByRole("button", { name: "后台生成备份" }).click(); |
| `button` | `"画面语义"` | — | search supports five recognition types, timed subtitle excerpts and image filter correction (L1691) | await expect(recognition.getByRole("button",{name:"画面语义"})).toHaveAttribute("aria-pressed","true"); |
| `button` | `"恢复"` | true | recycle bin has loading, empty, restore and permanent-delete states (L1622) | await dialog.getByRole("button",{name:"恢复",exact:true}).click(); |
| `button` | `"恢复"` | — | task centre announces a paused queue and offers the symmetric resume (L2617) | await banner.getByRole("button",{name:"恢复"}).click(); |
| `button` | `"回收站"` | true | recycle bin has loading, empty, restore and permanent-delete states (L1611) | await page.getByRole("button",{name:"回收站",exact:true}).click(); |
| `button` | `"继续"` | — | player time markers stay inside the player and support complete editing (L700)<br>storage page separates AI, rclone and OpenList temporary usage (L1327)<br>recycle bin has loading, empty, restore and permanent-delete states (L1627)<br>player deletion chooses source handling and requires a second confirmation (L1738)<br>task centre owns only ai and scan lanes and keeps every count honest (L2001)<br>profile collections support multi-select cleanup without deleting videos (L2068)<br>task centre searches, sorts and cancels in bulk on the server (L2534)<br>identical failures collapse into one group row that can expand (L2584)<br>upload centre previews its cleanup and deletes exactly what it announced (L2682)<br>upload centre batch mode can discard the selected records (L2711)<br>settings storage reconciles categories and reports what cleanup actually freed (L2752)<br>task centre cleanup purges on the server and never claims to free disk space (L2796) | await page.getByRole("alertdialog").getByRole("button",{name:"继续"}).click(); |
| `button` | `"继续上传"` | — | profile, collections, upload state and settings sections work on mobile (L1145)<br>upload center paginates history while global state keeps resumable tasks (L1425) | await expect(page.getByRole("button", { name: "继续上传" })).toBeVisible(); |
| `button` | `"加载更多"` | — | home shelves open bounded browse views and preserve browser navigation (L324) | await page.getByRole("button",{name:"加载更多"}).click(); |
| `button` | `"仅移出媒体库"` | — | player deletion chooses source handling and requires a second confirmation (L1734) | await choice.getByRole("button",{name:"仅移出媒体库"}).click(); |
| `button` | `"开始上传"` | — | upload batch metadata survives closing the dialog while chunks continue (L604)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1369)<br>multi-file upload keeps an independent optional title for every video (L1582) | await page.getByRole("button",{name:"开始上传"}).click(); |
| `button` | `"快进 10 秒"` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2098) | await expect(page.getByRole("button",{name:"快进 10 秒"})).toBeVisible(); |
| `button` | `"快退 10 秒"` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2097) | await expect(page.getByRole("button",{name:"快退 10 秒"})).toBeVisible(); |
| `button` | `"立即安全核验"` | — | resource panel explains and manually verifies legacy rclone processes (L1309) | await page.getByRole("button",{name:"立即安全核验"}).click(); |
| `button` | `"默认分类"` | — | collection default categories can be saved and propagated (L631) | await page.getByRole("button",{name:"默认分类"}).click(); |
| `button` | `"批量取消"` | — | task centre searches, sorts and cancels in bulk on the server (L2533) | await bar.getByRole("button",{name:"批量取消"}).click(); |
| `button` | `"清理旧 rclone 缓存"` | — | storage page separates AI, rclone and OpenList temporary usage (L1326) | await page.getByRole("button",{name:"清理旧 rclone 缓存"}).click(); |
| `button` | `"去任务中心处理"` | — | task centre sidebar badge names its own subject and stays separate from upload failures (L2477) | const taskButton=summary.getByRole("button",{name:"去任务中心处理"}); |
| `button` | `"去上传中心处理"` | — | task centre sidebar badge names its own subject and stays separate from upload failures (L2476) | const summaryButton=summary.getByRole("button",{name:"去上传中心处理"}); |
| `button` | `"全屏"` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2114) | await expect(page.getByRole("button",{name:"全屏"})).toBeVisible(); |
| `button` | `"确定"` | — | player time markers stay inside the player and support complete editing (L697) | await rename.getByRole("button",{name:"确定"}).click(); |
| `button` | `"确认恢复"` | — | backup download and restore stay usable on desktop and mobile (L787)<br>backup restore shows a short authentication error without retaining the password (L812) | await page.getByRole("button", { name: "确认恢复" }).click(); |
| `button` | `"删除时间点"` | — | player time markers stay inside the player and support complete editing (L699) | await added.getByRole("button",{name:"删除时间点"}).click(); |
| `button` | `"删除视频"` | — | player deletion chooses source handling and requires a second confirmation (L1730)<br>player deletion chooses source handling and requires a second confirmation (L1731) | await expect(page.getByRole("button",{name:"删除视频"})).toBeVisible(); |
| `button` | `"设置"` | — | <helper openSettings> (L209)<br>mobile navigation keeps every page reachable (L377)<br>mobile more closes on browser back and keeps each item centered (L533)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1475) | await page.locator(".mobile-more-menu").getByRole("button", { name: "设置" }).click(); |
| `button` | `"设置容量"` | — | remote source capacity supports a truthful manual override when OpenList omits quota (L1344) | await capacity.getByRole("button",{name:"设置容量"}).click(); |
| `button` | `"视频时间点"` | — | player time markers stay inside the player and support complete editing (L685)<br>mobile touch taps reach player controls instead of the gesture surface (L2226) | await page.getByRole("button",{name:"视频时间点"}).click(); |
| `button` | `"收藏"` | true | writes a complete light and dark UI audit for desktop and mobile (L2280) | await page.locator(".profile-page>.segment-nav").getByRole("button",{name:"收藏",exact:true}).click(); |
| `button` | `"首页"` | true | settings and icons stay usable at ${width}px (L494) | await expect(page.getByRole("button",{name:"首页",exact:true})).toBeVisible(); |
| `button` | `"刷新"` | true | upload center paginates history while global state keeps resumable tasks (L1422) | await page.getByRole("button",{name:"刷新",exact:true}).click(); |
| `button` | `"刷新"` | — | recycle bin has loading, empty, restore and permanent-delete states (L1620)<br>recycle bin has loading, empty, restore and permanent-delete states (L1625) | items=[deleted];await dialog.getByRole("button",{name:"刷新"}).click(); |
| `button` | `"双列显示"` | — | desktop home and tag management visual contract (L255)<br>desktop home and tag management visual contract (L266) | await expect(page.locator(".home-feed").getByRole("button",{name:"双列显示"})).toHaveCount(0); |
| `button` | `"搜索"` | — | search supports five recognition types, timed subtitle excerpts and image filter correction (L1678) | await page.getByRole("button",{name:"搜索"}).click(); |
| `button` | `"搜索"` | true | <helper openAuditPage> (L225)<br>search focus and mobile filters remain contained (L286)<br>mobile app hierarchy uses immersive secondary screens and system history (L424)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1470)<br>search supports five recognition types, timed subtitle excerpts and image filter correction (L1685) | if(destination==="search")await page.getByRole("button",{name:"搜索",exact:true}).first().click(); |
| `button` | `"搜索后台任务"` | — | task centre searches, sorts and cancels in bulk on the server (L2521) | await page.locator(".task-search").getByRole("button",{name:"搜索后台任务"}).click(); |
| `button` | `"卧室"` | — | collection default categories can be saved and propagated (L633) | await expect(rules.getByRole("button",{name:"卧室"})).toHaveAttribute("aria-pressed","true"); |
| `button` | `"下一页"` | — | upload center paginates history while global state keeps resumable tasks (L1417)<br>task centre owns only ai and scan lanes and keeps every count honest (L2014) | await page.locator(".transfer-pagination").getByRole("button",{name:"下一页"}).click(); |
| `button` | `"下载"` | — | backup download and restore stay usable on desktop and mobile (L776) | await page.locator(".backup-history").getByRole("button",{name:"下载"}).click(); |
| `button` | `"新建下载"` | — | transfer center exposes upload and system aria2 download flows (L1756) | await page.getByRole("button",{name:"新建下载"}).click(); |
| `button` | `"修复"` | — | settings repairs an installed model whose runtime is unavailable (L1273) | await visual.getByRole("button",{name:"修复"}).click(); |
| `button` | `"选择 .torrent 文件"` | — | transfer center exposes upload and system aria2 download flows (L1759) | await expect(page.getByRole("button",{name:"选择 .torrent 文件"})).toBeVisible(); |
| `button` | `"移出"` | — | profile, collections, upload state and settings sections work on mobile (L1173) | const removeCollection=page.locator(".collection-row-actions").first().getByRole("button",{name:"移出"}); |
| `button` | `"移除 second.mkv"` | — | upload picker appends and removes multiple files (L567) | await page.getByRole("button", { name: "移除 second.mkv" }).click(); |
| `button` | `"移动"` | true | nested collection directories stay usable on mobile (L662) | await videoRow.getByRole("button",{name:"移动",exact:true}).click(); |
| `button` | `"永久删除"` | true | recycle bin has loading, empty, restore and permanent-delete states (L1626) | await dialog.getByRole("button",{name:"永久删除",exact:true}).click(); |
| `button` | `"浴室"` | — | upload batch metadata survives closing the dialog while chunks continue (L602)<br>collection default categories can be saved and propagated (L634) | await page.locator(".upload-tag-groups").getByRole("button",{name:"浴室"}).click(); |
| `button` | `"账户与 API"` | — | WebDAV settings expose the write target and save without storing credentials (L715)<br>WebDAV address stays on the native port when the page uses the gateway (L737) | await page.getByRole("button",{name:"账户与 API"}).click(); |
| `button` | `"重试"` | — | settings installs each AI model independently and keeps progress on its row (L1239) | await expect(faces.getByRole("button",{name:"重试"})).toBeVisible(); |
| `button` | `"重试全部失败 (1)"` | — | task centre owns only ai and scan lanes and keeps every count honest (L1997)<br>task centre owns only ai and scan lanes and keeps every count honest (L1998) | await expect(page.getByRole("button",{name:"重试全部失败 (1)"})).toBeVisible(); |
| `button` | `"资料库"` | — | recycle bin has loading, empty, restore and permanent-delete states (L1610) | await page.locator(".mobile-more-menu").getByRole("button",{name:"资料库"}).click(); |
| `button` | `"资料库"` | true | mobile navigation keeps every page reachable (L381) | await page.locator(".mobile-more-menu").getByRole("button", { name: "资料库",exact:true }).click(); |
| `button` | `"字幕"` | — | search supports five recognition types, timed subtitle excerpts and image filter correction (L1683)<br>search supports five recognition types, timed subtitle excerpts and image filter correction (L1692) | await recognition.getByRole("button",{name:"字幕"}).click(); |
| `button` | `*(no name given)*` | — | source, search and recommendation cards support keyboard activation (L1002)<br>search supports five recognition types, timed subtitle excerpts and image filter correction (L1681) | const recommendation=page.locator(".player-recommendations-list").getByRole("button").first(); |
| `button` | `/^清理这 9 条/` | — | identical failures collapse into one group row that can expand (L2583) | await page.locator(".task-group-summary").getByRole("button",{name:/^清理这 9 条/}).click(); |
| `button` | `/^取消解析视频资料/` | — | task centre owns only ai and scan lanes and keeps every count honest (L2007) | await page.getByRole("button",{name:/^取消解析视频资料/}).click(); |
| `button` | `/^删除 12 条$/` | — | task centre cleanup purges on the server and never claims to free disk space (L2795) | await dialog.getByRole("button",{name:/^删除 12 条$/}).click(); |
| `button` | `/^删除 4 条$/` | — | upload centre previews its cleanup and deletes exactly what it announced (L2678) | const confirm=dialog.getByRole("button",{name:/^删除 4 条$/}); |
| `button` | `/^重试解析视频资料/` | — | task centre owns only ai and scan lanes and keeps every count honest (L2004) | await page.getByRole("button",{name:/^重试解析视频资料/}).click(); |
| `button` | `/^重试这 9 条/` | — | identical failures collapse into one group row that can expand (L2581) | await page.locator(".task-group-summary").getByRole("button",{name:/^重试这 9 条/}).click(); |
| `button` | `/播放 示例影片/` | — | mobile controls meet touch sizing and video cards support keyboard activation (L969) | await expect(page.locator(".home-rail-track").first().getByRole("button",{name:/播放 示例影片/})).toHaveCount(1); |
| `button` | `/播放 示例影片：已整理的私人收藏/` | — | source, search and recommendation cards support keyboard activation (L996) | const result=page.getByRole("button",{name:/播放 示例影片：已整理的私人收藏/}); |
| `button` | `/查看全部/` | — | desktop home and tag management visual contract (L257)<br>home shelves open bounded browse views and preserve browser navigation (L321)<br>home shelves open bounded browse views and preserve browser navigation (L336)<br>mobile home syncs its column layout and keeps actions in video details (L462) | await recentSection.getByRole("button",{name:/查看全部/}).click(); |
| `button` | `/单列|双列/` | — | mobile home syncs its column layout and keeps actions in video details (L460) | await expect(page.locator(".home-feed").getByRole("button",{name:/单列\\|双列/})).toHaveCount(0); |
| `button` | `/后台下载/` | — | transfer center exposes upload and system aria2 download flows (L1754) | await page.locator(".transfer-tabs").getByRole("button",{name:/后台下载/}).click(); |
| `button` | `/精彩片段/` | — | player time markers stay inside the player and support complete editing (L688) | await markerPanel.getByRole("button",{name:/精彩片段/}).click(); |
| `button` | `/取消/` | — | task centre owns only ai and scan lanes and keeps every count honest (L2040) | const cancelButton=await page.getByRole("button",{name:/取消/}).first().boundingBox(); |
| `button` | `/删除所选/` | — | upload centre batch mode can discard the selected records (L2710) | await bar.getByRole("button",{name:/删除所选/}).click(); |
| `button` | `/示例合集/` | — | collection default categories can be saved and propagated (L629)<br>nested collection directories stay usable on mobile (L658)<br>nested collection directories stay usable on mobile (L665)<br>profile, collections, upload state and settings sections work on mobile (L1168)<br>player can create a collection and add the current video (L2153) | await page.locator(".collection-list").getByRole("button",{name:/示例合集/}).click(); |
| `button` | `/添加时间点/` | — | player time markers stay inside the player and support complete editing (L684) | await expect(page.locator(".player-actions").getByRole("button",{name:/添加时间点/})).toHaveCount(0); |
| `button` | `/吞吐/` | — | resource panel explains and manually verifies legacy rclone processes (L1304) | await page.locator(".gpu-mode-panel").getByRole("button",{name:/吞吐/}).click(); |
| `button` | `/外观与隐私：/` | — | appearance shortcut controls theme and cover privacy on desktop and mobile (L1088) | const trigger=page.getByRole("button",{name:/外观与隐私：/}); |
| `button` | `/重试全部失败/` | — | task centre owns only ai and scan lanes and keeps every count honest (L2022) | await expect(page.getByRole("button",{name:/重试全部失败/})).toHaveCount(0); |
| `button` | `item.button` | — | profile collections support multi-select cleanup without deleting videos (L2066) | await page.locator(".profile-selection-bar").getByRole("button",{name:item.button}).click(); |
| `button` | `item.tab` | true | profile collections support multi-select cleanup without deleting videos (L2061) | await page.locator(".segment-nav").getByRole("button",{name:item.tab,exact:true}).click(); |
| `button` | `new RegExp(auditMenuNames[destination]||destination)` | — | <helper openAuditPage> (L234)<br>no page renders its eyebrow twice and grouped pages name their navigation group (L2414) | await page.locator(".mobile-more-menu").getByRole("button",{name:new RegExp(auditMenuNames[destination]\\|\\|destination)}).fir... |
| `button` | `new RegExp(menuName)` | — | mobile app hierarchy uses immersive secondary screens and system history (L414) | await page.locator(".mobile-more-list").getByRole("button",{name:new RegExp(menuName)}).first().click(); |
| `button` | `new RegExp(name)` | — | mobile bottom bar has five destinations and more supports every close method (L871) | await expect(page.locator(".mobile-more-menu").getByRole("button", { name: new RegExp(name) }).first()).toBeVisible(); |
| `checkbox` | `"同时删除恢复副本"` | — | upload centre previews its cleanup and deletes exactly what it announced (L2672) | await expect(dialog.getByRole("checkbox",{name:"同时删除恢复副本"})).toBeChecked(); |
| `combobox` | `*(no name given)*` | — | task centre cleanup purges on the server and never claims to free disk space (L2788) | await dialog.getByRole("combobox").selectOption("terminal"); |
| `dialog` | `"回收站"` | — | recycle bin has loading, empty, restore and permanent-delete states (L1612) | const dialog=page.getByRole("dialog",{name:"回收站"}); |
| `dialog` | `"加入合集"` | — | player can create a collection and add the current video (L2154)<br>player can create a collection and add the current video (L2155)<br>player can create a collection and add the current video (L2156)<br>player can create a collection and add the current video (L2158) | await expect(page.getByRole("dialog",{name:"加入合集"})).toBeVisible(); |
| `dialog` | `"清理任务记录"` | — | task centre cleanup purges on the server and never claims to free disk space (L2785) | const dialog=page.getByRole("dialog",{name:"清理任务记录"}); |
| `dialog` | `"清理上传记录"` | — | upload centre previews its cleanup and deletes exactly what it announced (L2668)<br>upload centre previews its cleanup and deletes exactly what it announced (L2692) | const dialog=page.getByRole("dialog",{name:"清理上传记录"}); |
| `dialog` | `"外观与隐私快捷设置"` | — | appearance shortcut controls theme and cover privacy on desktop and mobile (L1094) | const panel=page.getByRole("dialog",{name:"外观与隐私快捷设置"}); |
| `dialog` | `*(no name given)*` | — | nested collection directories stay usable on mobile (L663) | const dialog=page.getByRole("dialog"); |
| `form` | `"移动端搜索"` | — | mobile app hierarchy uses immersive secondary screens and system history (L425)<br>search supports five recognition types, timed subtitle excerpts and image filter correction (L1685) | await expect(page.getByRole("form",{name:"移动端搜索"})).toBeVisible(); |
| `group` | `"识别类型"` | — | search supports five recognition types, timed subtitle excerpts and image filter correction (L1679) | const recognition=page.getByRole("group",{name:"识别类型"}); |
| `heading` | `"播放与隐私"` | — | writes a complete light and dark UI audit for desktop and mobile (L2277) | await expect(page.getByRole("heading",{name:"播放与隐私"})).toBeVisible(); |
| `heading` | `"分类与标签"` | — | desktop home and tag management visual contract (L272)<br>mobile navigation keeps every page reachable (L389) | await expect(page.getByRole("heading", { name: "分类与标签" })).toBeVisible(); |
| `heading` | `"管理员"` | — | mobile bottom bar has five destinations and more supports every close method (L835)<br>profile, collections, upload state and settings sections work on mobile (L1150)<br>profile, collections, upload state and settings sections work on mobile (L1184) | await expect(page.getByRole("heading", { name: "管理员" })).toBeVisible(); |
| `heading` | `"合集"` | — | home shelves open bounded browse views and preserve browser navigation (L335) | const collectionsRail=page.locator(".home-content-rail").filter({has:page.getByRole("heading",{name:"合集"})}); |
| `heading` | `"合集"` | true | profile, collections, upload state and settings sections work on mobile (L1166) | await expect(page.getByRole("heading", { name: "合集",exact:true })).toBeVisible(); |
| `heading` | `"回收站是空的"` | — | recycle bin has loading, empty, restore and permanent-delete states (L1616)<br>recycle bin has loading, empty, restore and permanent-delete states (L1623)<br>recycle bin has loading, empty, restore and permanent-delete states (L1628) | await expect(dialog.getByRole("heading",{name:"回收站是空的"})).toBeVisible(); |
| `heading` | `"媒体资料库"` | — | mobile navigation keeps every page reachable (L382) | await expect(page.getByRole("heading", { name: "媒体资料库" })).toBeVisible(); |
| `heading` | `"任务中心"` | — | task centre owns only ai and scan lanes and keeps every count honest (L1900)<br>task centre searches, sorts and cancels in bulk on the server (L2508)<br>identical failures collapse into one group row that can expand (L2563) | await expect(page.getByRole("heading",{name:"任务中心"})).toBeVisible(); |
| `heading` | `"上传到私有媒体库"` | — | upload batch metadata survives closing the dialog while chunks continue (L608)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1373)<br>desktop upload center opens the task list while the top action opens the picker (L1856)<br>desktop upload center opens the task list while the top action opens the picker (L1858) | await expect(page.getByRole("heading",{name:"上传到私有媒体库"})).toBeHidden(); |
| `heading` | `"上传中心"` | — | profile, collections, upload state and settings sections work on mobile (L1144)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1372)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1384)<br>transfer center exposes upload and system aria2 download flows (L1753)<br>desktop upload center opens the task list while the top action opens the picker (L1855)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2331)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2482)<br>upload centre previews its cleanup and deletes exactly what it announced (L2663) | await expect(page.getByRole("heading", { name: "上传中心" })).toBeVisible(); |
| `heading` | `"设置"` | — | <helper openSettings> (L214)<br>mobile more closes on browser back and keeps each item centered (L548)<br>settings renders its shell before models and storage arrive (L2812) | await expect(page.getByRole("heading", { name: "设置" })).toBeVisible(); |
| `heading` | `"示例合集"` | — | home shelves open bounded browse views and preserve browser navigation (L331)<br>collection default categories can be saved and propagated (L630) | await expect(page.getByRole("heading",{name:"示例合集"})).toBeVisible(); |
| `heading` | `"系统备份与恢复"` | — | backup download and restore stay usable on desktop and mobile (L769) | await expect(page.getByRole("heading", { name: "系统备份与恢复" })).toBeVisible(); |
| `heading` | `"新建后台下载"` | — | transfer center exposes upload and system aria2 download flows (L1757) | await expect(page.getByRole("heading",{name:"新建后台下载"})).toBeVisible(); |
| `heading` | `"最近新增"` | — | desktop home and tag management visual contract (L248)<br>desktop home and tag management visual contract (L256)<br>home shelves open bounded browse views and preserve browser navigation (L319)<br>mobile navigation keeps every page reachable (L369)<br>mobile navigation keeps every page reachable (L386)<br>mobile app hierarchy uses immersive secondary screens and system history (L420)<br>mobile app hierarchy uses immersive secondary screens and system history (L429)<br>mobile app hierarchy uses immersive secondary screens and system history (L440)<br>mobile home syncs its column layout and keeps actions in video details (L461)<br>mobile more closes on browser back and keeps each item centered (L551)<br>mobile home pull gesture refreshes all visible dashboard resources (L750)<br>mobile bottom bar has five destinations and more supports every close method (L824)<br>gateway SSO recovers without a cookie and persists its scoped session header (L907)<br>gateway SSO recovers without a cookie and persists its scoped session header (L918)<br>concurrent gateway 401 responses share one session renewal (L958)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1017)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1371)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1469) | await expect(page.getByRole("heading", { name: "最近新增" })).toBeVisible(); |
| `heading` | `auditHeadings[destination]!` | — | <helper openAuditPage> (L241) | else await expect(page.getByRole("heading",{name:auditHeadings[destination]!,exact:destination!=="profile"}).first()).toBeVisib... |
| `heading` | `heading` | — | mobile app hierarchy uses immersive secondary screens and system history (L415) | await expect(page.getByRole("heading",{name:heading}).first()).toBeVisible(); |
| `menuitem` | `"1.25×"` | — | mobile touch taps reach player controls instead of the gesture surface (L2181) | await page.getByRole("menuitem",{name:"1.25×"}).tap(); |
| `menuitem` | `"1.5×"` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2106) | await page.getByRole("menuitem",{name:"1.5×"}).click(); |
| `navigation` | `"任务分页"` | — | task centre owns only ai and scan lanes and keeps every count honest (L2011)<br>task centre owns only ai and scan lanes and keeps every count honest (L2013)<br>task centre owns only ai and scan lanes and keeps every count honest (L2014) | await expect(page.getByRole("navigation",{name:"任务分页"})).toHaveCount(0); |
| `radio` | `"跟随系统"` | — | appearance follows the system and allows an explicit override (L1067)<br>appearance follows the system and allows an explicit override (L1072) | await expect(theme.getByRole("radio",{name:"跟随系统"})).toHaveAttribute("aria-checked","true"); |
| `radio` | `"浅色"` | — | appearance follows the system and allows an explicit override (L1069) | await theme.getByRole("radio",{name:"浅色"}).click(); |
| `radio` | `"深色"` | — | appearance shortcut controls theme and cover privacy on desktop and mobile (L1102) | await panel.getByRole("radio",{name:"深色"}).click(); |
| `radiogroup` | `"外观主题"` | — | appearance follows the system and allows an explicit override (L1066) | const theme=page.getByRole("radiogroup",{name:"外观主题"}); |
| `slider` | `"播放进度"` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2096) | await expect(page.getByRole("slider",{name:"播放进度"})).toBeVisible(); |
| `status` | `*(no name given)*` | — | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2094)<br>custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2103)<br>custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2110) | await expect(page.getByRole("status").filter({hasText:/正在缓冲 \d+%/})).toBeVisible(); |
| `switch` | `"默认遮罩封面"` | — | profile, collections, upload state and settings sections work on mobile (L1158) | const coverMask=page.getByRole("switch",{name:"默认遮罩封面"}); |
| `switch` | `"启用 WebDAV 入口"` | — | WebDAV settings expose the write target and save without storing credentials (L720) | await panel.getByRole("switch",{name:"启用 WebDAV 入口"}).click(); |
| `switch` | `"使用下载代理"` | — | profile, collections, upload state and settings sections work on mobile (L1194)<br>settings exposes domestic pip source and an independent proxy switch (L1285) | const proxySwitch=page.getByRole("switch",{name:"使用下载代理"}); |
| `switch` | `"遮罩媒体封面"` | — | appearance shortcut controls theme and cover privacy on desktop and mobile (L1098) | await panel.getByRole("switch",{name:"遮罩媒体封面"}).click(); |
| `switch` | `"自动播放下一部"` | — | profile, collections, upload state and settings sections work on mobile (L1157) | const autoplay=page.getByRole("switch",{name:"自动播放下一部"}); |
| `tab` | `"来源扫描"` | — | task centre owns only ai and scan lanes and keeps every count honest (L2018) | await page.locator(".job-lane-filters").getByRole("tab",{name:"来源扫描"}).click(); |
| `tab` | `"全部"` | — | task centre owns only ai and scan lanes and keeps every count honest (L2037) | await page.locator(".job-lane-filters").getByRole("tab",{name:"全部"}).click(); |

#### 1.1.1 Role/name contracts that *changed recently* and are load-bearing

These are called out because they are the strings most likely to be "harmlessly" reworded:

* `alertdialog` — matched **without a name** in 14 places (`player time markers…`, `recycle bin…`,
  `player deletion…`, `task centre owns only ai and scan lanes…`, `profile collections support multi-select…`,
  `task centre searches…`, `identical failures collapse…`, `upload centre previews its cleanup…`,
  `upload centre batch mode…`, `settings storage reconciles…`, `task centre cleanup purges…`).
  Every confirmation dialog must keep `role="alertdialog"` and expose a button named exactly `继续`
  (13 occurrences), except the marker-rename dialog which uses `确定`.
* `status` — three notifications in the player are matched as `getByRole("status")` filtered by text
  `/正在缓冲 \d+%/`, `快进 5 秒`, `2× 快速播放`. The `role="status"` attribute is the contract, not the class.
* `navigation` named exactly `任务分页` (task pagination) — matched 3× including
  `getByRole("navigation",{name:"任务分页"}).getByRole("button",{name:"下一页"})`.
* `form` named exactly `移动端搜索` (mobile search) — matched 2×; the mobile search screen must be a `<form>`
  with that accessible name.
* `group` named exactly `识别类型` (recognition types) wrapping 5 buttons
  `画面语义`, `OCR 文字`, `人物识别`, `字幕`, `影片资料`, each carrying `aria-pressed`.
* `radiogroup` named exactly `外观主题` with radios `跟随系统`, `浅色`, `深色`, each carrying `aria-checked`.

### 1.2 `getByText` / `getByLabel` / `getByPlaceholder` / `getByTitle`

`getByTitle` is **never used**. `getByPlaceholder` is used **once**. `getByText` is used 46×, `getByLabel` 25×.

| call | string literal | options | test (line) | source line |
|---|---|---|---|---|
| `getByText` | `你的私有媒体空间` |  | desktop home and tag management visual contract (L249) | await expect(page.getByText("你的私有媒体空间")).toHaveCount(0); |
| `getByText` | `继续观看` | , { exact: true } | desktop home and tag management visual contract (L252) | await expect(page.getByText("继续观看", { exact: true })).toHaveCount(0); |
| `getByText` | `画面识别 ≥ 0.28` |  | desktop home and tag management visual contract (L273) | await expect(page.getByText("画面识别 ≥ 0.28")).toBeVisible(); |
| `getByText` | `你的私有媒体空间` |  | mobile navigation keeps every page reachable (L370) | await expect(page.getByText("你的私有媒体空间")).toHaveCount(0); |
| `getByText` | `继续观看` | , { exact: true } | mobile navigation keeps every page reachable (L371) | await expect(page.getByText("继续观看", { exact: true })).toHaveCount(0); |
| `getByText` | `全部模型下载地址` |  | settings and icons stay usable at ${width}px (L490) | await expect(page.getByText("全部模型下载地址")).toBeVisible(); |
| `getByText` | `first.mp4` |  | upload picker appends and removes multiple files (L569) | await expect(page.getByText("first.mp4")).toBeVisible(); |
| `getByText` | `third.mp4` |  | upload picker appends and removes multiple files (L570) | await expect(page.getByText("third.mp4")).toBeVisible(); |
| `getByText` | `合集` | ,{exact:true} | nested collection directories stay usable on mobile (L656) | await page.locator(".mobile-more-menu").getByText("合集",{exact:true}).click(); |
| `getByText` | `精彩片段` |  | player time markers stay inside the player and support complete editing (L687) | await expect(markerPanel.getByText("精彩片段")).toBeVisible(); |
| `getByText` | `片尾彩蛋` |  | player time markers stay inside the player and support complete editing (L698) | await expect(added.getByText("片尾彩蛋")).toBeVisible(); |
| `getByText` | `等待后台任务开始` |  | backup download and restore stay usable on desktop and mobile (L773) | await expect(page.getByText("等待后台任务开始")).toBeVisible(); |
| `getByText` | `imagefind-backup-20260728-full.ifbackup` |  | backup download and restore stay usable on desktop and mobile (L774) | await expect(page.getByText("imagefind-backup-20260728-full.ifbackup")).toBeVisible(); |
| `getByText` | `恢复完成 · 完整备份` |  | backup download and restore stay usable on desktop and mobile (L788) | await expect(page.getByText("恢复完成 · 完整备份")).toBeVisible(); |
| `getByText` | `已创建 2 个来源扫描任务` |  | backup download and restore stay usable on desktop and mobile (L789) | await expect(page.getByText("已创建 2 个来源扫描任务")).toBeVisible(); |
| `getByText` | `备份文件无效、已被篡改或密码错误` |  | backup restore shows a short authentication error without retaining the password (L813) | await expect(page.getByText("备份文件无效、已被篡改或密码错误")).toBeVisible(); |
| `getByText` | `飞牛管理员会话需要重新建立` |  | gateway SSO recovers without a cookie and persists its scoped session header (L933) | await expect(page.getByText("飞牛管理员会话需要重新建立")).toHaveCount(0); |
| `getByText` | `退出登录` | ,{exact:true} | gateway subpath prefixes API and media URLs without adding fnOS close actions (L1051) | await expect(page.locator(".mobile-more-menu").getByText("退出登录",{exact:true})).toHaveCount(0); |
| `getByText` | `退出登录` | ,{exact:true} | gateway subpath prefixes API and media URLs without adding fnOS close actions (L1055) | await expect(page.locator(".account-popover").getByText("退出登录",{exact:true})).toHaveCount(0); |
| `getByText` | `合集` | , { exact: true } | profile, collections, upload state and settings sections work on mobile (L1165) | await page.locator(".mobile-more-menu").getByText("合集", { exact: true }).click(); |
| `getByText` | `设置` | , { exact: true } | profile, collections, upload state and settings sections work on mobile (L1186) | await page.locator(".mobile-more-menu").getByText("设置", { exact: true }).click(); |
| `getByText` | `NAS 本地暂存 / 缓存` |  | profile, collections, upload state and settings sections work on mobile (L1189) | await expect(page.locator(".storage-panel-v2").getByText("NAS 本地暂存 / 缓存")).toBeVisible(); |
| `getByText` | `AI 索引` | , { exact: true } | profile, collections, upload state and settings sections work on mobile (L1190) | await expect(page.locator(".storage-panel-v2").getByText("AI 索引", { exact: true })).toBeVisible(); |
| `getByText` | `HTTP/HTTPS 下载代理` |  | profile, collections, upload state and settings sections work on mobile (L1192) | await expect(page.getByText("HTTP/HTTPS 下载代理")).toBeVisible(); |
| `getByText` | `已启用：用于 OpenVINO 等非国内镜像来源` |  | profile, collections, upload state and settings sections work on mobile (L1198) | await expect(page.getByText("已启用：用于 OpenVINO 等非国内镜像来源")).toBeVisible(); |
| `getByText` | `已关闭：AI 下载直接连接目标站点` |  | settings exposes domestic pip source and an independent proxy switch (L1287) | await expect(page.getByText("已关闭：AI 下载直接连接目标站点")).toBeVisible(); |
| `getByText` | `已启用：用于 OpenVINO 等非国内镜像来源` |  | settings exposes domestic pip source and an independent proxy switch (L1290) | await expect(page.getByText("已启用：用于 OpenVINO 等非国内镜像来源")).toBeVisible(); |
| `getByText` | `AI 远程媒体` | ,{exact:true} | storage page separates AI, rclone and OpenList temporary usage (L1321) | await expect(page.getByText("AI 远程媒体",{exact:true})).toBeVisible(); |
| `getByText` | `rclone VFS 缓存` | ,{exact:true} | storage page separates AI, rclone and OpenList temporary usage (L1322) | await expect(page.getByText("rclone VFS 缓存",{exact:true})).toBeVisible(); |
| `getByText` | `OpenList 本地中转` | ,{exact:true} | storage page separates AI, rclone and OpenList temporary usage (L1323) | await expect(page.getByText("OpenList 本地中转",{exact:true})).toBeVisible(); |
| `getByText` | `1 个 OpenList 中转路径` |  | storage page separates AI, rclone and OpenList temporary usage (L1324) | await expect(page.getByText("1 个 OpenList 中转路径")).toBeVisible(); |
| `getByText` | `正在读取回收站…` |  | recycle bin has loading, empty, restore and permanent-delete states (L1614) | await expect(dialog.getByText("正在读取回收站…")).toBeVisible(); |
| `getByText` | `private/movie.mp4` |  | recycle bin has loading, empty, restore and permanent-delete states (L1621) | await expect(dialog.getByText("private/movie.mp4")).toBeVisible(); |
| `getByText` | `未安装` | ,{exact:true} | AI status never renders placeholder conclusions before the response arrives (L1643) | await expect(page.locator(".model-panel").getByText("未安装",{exact:true})).toHaveCount(0); |
| `getByText` | `CPU 回退` | ,{exact:true} | AI status never renders placeholder conclusions before the response arrives (L1644) | await expect(page.locator(".model-panel").getByText("CPU 回退",{exact:true})).toHaveCount(0); |
| `getByText` | `3 部` | ,{exact:true} | AI status never renders placeholder conclusions before the response arrives (L1648) | await expect(page.getByText("3 部",{exact:true})).toBeVisible(); |
| `getByText` | `封面加载中` |  | thumbnails expose loading, missing and error placeholders without broken images (L1718) | await expect(page.locator(".video-card").nth(0).getByText("封面加载中")).toBeVisible(); |
| `getByText` | `封面加载失败` |  | thumbnails expose loading, missing and error placeholders without broken images (L1719) | await expect(page.locator(".video-card").nth(1).getByText("封面加载失败")).toBeVisible(); |
| `getByText` | `暂无封面` |  | thumbnails expose loading, missing and error placeholders without broken images (L1720) | await expect(page.locator(".video-card").nth(2).getByText("暂无封面")).toBeVisible(); |
| `getByText` | `AI 识别与来源扫描各自单并发；前台访问优先，上传与下载的进度在上传中心。` |  | task centre owns only ai and scan lanes and keeps every count honest (L1901) | await expect(page.getByText("AI 识别与来源扫描各自单并发；前台访问优先，上传与下载的进度在上传中心。")).toBeVisible(); |
| `getByText` | `云盘校验失败，恢复副本已保留` |  | task centre owns only ai and scan lanes and keeps every count honest (L1923) | await expect(page.getByText("云盘校验失败，恢复副本已保留")).toHaveCount(0); |
| `getByText` | `18 MB/s · 还剩 5 分钟` |  | task centre owns only ai and scan lanes and keeps every count honest (L1924) | await expect(page.getByText("18 MB/s · 还剩 5 分钟")).toHaveCount(0); |
| `getByText` | `第 2 / 2 页` |  | task centre owns only ai and scan lanes and keeps every count honest (L2015) | await expect(page.getByText("第 2 / 2 页")).toBeVisible(); |
| `getByText` | `已选择 1 部` |  | profile collections support multi-select cleanup without deleting videos (L2065) | await expect(page.getByText("已选择 1 部")).toBeVisible(); |
| `getByLabel` | `搜索内容` |  | search focus and mobile filters remain contained (L287) | const mobileInput=page.getByLabel("搜索内容"); |
| `getByLabel` | `加入合集` |  | upload batch metadata survives closing the dialog while chunks continue (L601) | await page.getByLabel("加入合集").selectOption("collection-1"); |
| `getByLabel` | `请输入` |  | player time markers stay inside the player and support complete editing (L696) | await rename.getByLabel("请输入").fill("片尾彩蛋"); |
| `getByLabel` | `目标基础目录（可选）` |  | WebDAV settings expose the write target and save without storing credentials (L721) | await panel.getByLabel("目标基础目录（可选）").fill("手机上传"); |
| `getByLabel` | `独立备份密码` |  | backup download and restore stay usable on desktop and mobile (L770) | await page.getByLabel("独立备份密码").fill("portable backup password"); |
| `getByLabel` | `确认备份密码` |  | backup download and restore stay usable on desktop and mobile (L771) | await page.getByLabel("确认备份密码").fill("portable backup password"); |
| `getByLabel` | `独立备份密码` |  | backup download and restore stay usable on desktop and mobile (L779) | await expect(page.getByLabel("独立备份密码")).toHaveValue(""); |
| `getByLabel` | `备份密码` | , { exact: true } | backup download and restore stay usable on desktop and mobile (L785) | await page.getByLabel("备份密码", { exact: true }).fill("portable backup password"); |
| `getByLabel` | `我确认恢复到空系统` |  | backup download and restore stay usable on desktop and mobile (L786) | await page.getByLabel("我确认恢复到空系统").check(); |
| `getByLabel` | `备份密码` | , { exact: true } | backup download and restore stay usable on desktop and mobile (L791) | await expect(page.getByLabel("备份密码", { exact: true })).toHaveValue(""); |
| `getByLabel` | `备份密码` | , { exact: true } | backup restore shows a short authentication error without retaining the password (L810) | await page.getByLabel("备份密码", { exact: true }).fill("incorrect backup password"); |
| `getByLabel` | `我确认恢复到空系统` |  | backup restore shows a short authentication error without retaining the password (L811) | await page.getByLabel("我确认恢复到空系统").check(); |
| `getByLabel` | `备份密码` | , { exact: true } | backup restore shows a short authentication error without retaining the password (L814) | await expect(page.getByLabel("备份密码", { exact: true })).toHaveValue(""); |
| `getByLabel` | `关闭更多菜单` |  | mobile bottom bar has five destinations and more supports every close method (L884) | const backdrop=page.getByLabel("关闭更多菜单");const backdropBox=await backdrop.boundingBox(); |
| `getByLabel` | `昵称` |  | profile, collections, upload state and settings sections work on mobile (L1156) | await expect(page.getByLabel("昵称")).toHaveValue("管理员"); |
| `getByLabel` | `PyPI 主镜像` |  | profile, collections, upload state and settings sections work on mobile (L1193) | await expect(page.getByLabel("PyPI 主镜像")).toHaveValue("https://pypi.tuna.tsinghua.edu.cn/simple"); |
| `getByLabel` | `PyPI 主镜像` |  | settings exposes domestic pip source and an independent proxy switch (L1283) | await expect(page.getByLabel("PyPI 主镜像")).toHaveValue("https://pypi.tuna.tsinghua.edu.cn/simple"); |
| `getByLabel` | `PyTorch CPU 轮子源（可留空）` |  | settings exposes domestic pip source and an independent proxy switch (L1284) | await expect(page.getByLabel("PyTorch CPU 轮子源（可留空）")).toHaveValue("https://download.pytorch.org/whl/cpu"); |
| `getByLabel` | `总容量（TiB）` |  | remote source capacity supports a truthful manual override when OpenList omits quota (L1345) | await capacity.getByLabel("总容量（TiB）").fill("8"); |
| `getByLabel` | `可用容量（TiB）` |  | remote source capacity supports a truthful manual override when OpenList omits quota (L1346) | await capacity.getByLabel("可用容量（TiB）").fill("6"); |
| `getByLabel` | `视频标题（可选）` |  | upload center paginates history while global state keeps resumable tasks (L1427) | await expect(page.getByLabel("视频标题（可选）")).toHaveValue("断点任务"); |
| `getByLabel` | `视频标题（可选）` |  | multi-file upload keeps an independent optional title for every video (L1578) | const titles=page.getByLabel("视频标题（可选）"); |
| `getByLabel` | `搜索内容` |  | search supports five recognition types, timed subtitle excerpts and image filter correction (L1684) | await page.getByLabel("搜索内容").fill("海浪声音"); |
| `getByLabel` | `新建合集` |  | player can create a collection and add the current video (L2155) | await page.getByRole("dialog",{name:"加入合集"}).getByLabel("新建合集").fill("稍后观看"); |
| `getByLabel` | `任务排序` |  | task centre searches, sorts and cancels in bulk on the server (L2517) | await page.getByLabel("任务排序").selectOption("failed_first"); |
| `getByPlaceholder` | `https://…、ftp://… 或 magnet:?…` |  | transfer center exposes upload and system aria2 download flows (L1758) | await expect(page.getByPlaceholder("https://…、ftp://… 或 magnet:?…")).toBeVisible(); |

Notable **negative** text contracts (assertions that a string must be absent):

| assertion | test (line) |
|---|---|
| `getByText("你的私有媒体空间")` count 0 | `desktop home and tag management visual contract` (L249), `mobile navigation keeps every page reachable` (L370) |
| `getByText("继续观看", {exact:true})` count 0 | same two tests (L252, L371) |
| `getByText("飞牛管理员会话需要重新建立")` count 0 | `gateway SSO recovers without a cookie…` (L933) |
| `getByText("退出登录",{exact:true})` count 0 inside `.mobile-more-menu` and inside `.account-popover` | `gateway subpath prefixes…` (L1051, L1055) |
| `getByText("未安装",{exact:true})` / `getByText("CPU 回退",{exact:true})` count 0 inside `.model-panel` while loading | `AI status never renders placeholder conclusions…` (L1643, L1644) |
| `getByText("云盘校验失败，恢复副本已保留")` / `getByText("18 MB/s · 还剩 5 分钟")` count 0 | `task centre owns only ai and scan lanes…` (L1923, L1924) |
| `dialog` must not contain `0 B` | `task centre cleanup purges…` (L2793) |
| `.transfer-list` must not contain `8951e586f4d7aebf41f43fac535449c8` | `mobile upload records clean noisy names…` (L1454) |
| `.video-card` must not contain the source name `私有影片` | `mobile home syncs its column layout…` (L455) |

### 1.3 CSS class selectors

**Every distinct class name referenced by a selector in the suite** (173 classes). The "full selector
literal(s)" column shows the complete selector string(s) the class appeared in, so you can see the
combinators and descendant requirements. Classes reachable only through a template literal
(`` `${scope} svg` `` at L2382, `scope ∈ {".transfer-table", ".sidebar nav", ".task-filters"}`) make
`.task-filters` appear in this list even though it is not written out literally.

Two classes are **created by a test**, not read from the app, and then asserted on:
`appearance shortcut controls theme and cover privacy on desktop and mobile` (L1096) does
`image.className="thumb-image"` and appends it to `.home-collection-card>span`, then asserts
`.home-collection-card .thumb-image` has `filter` matching `/blur\(22px\)/` (L1101).

| class | full selector literal(s) containing it | test(s) (line) | source line that uses it |
|---|---|---|---|
| `.accelerator-card` | .accelerator-card | AI status never renders placeholder conclusions before the response arrives (L1647)<br>AI status retains the last verified device after a model is unloaded (L1658) | await expect(page.locator(".accelerator-card")).toContainText("Intel GPU"); |
| `.account-popover` | .account-popover | <helper openAuditPage> (L228)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1055) | else{await page.locator(".avatar").click();await page.locator(".account-popover").getByRole("button",{name:"个人中心"}).click()} |
| `.action` | a.action &nbsp;•&nbsp; button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible &nbsp;•&nbsp; .player-actions a.action | gateway SSO recovers without a cookie and persists its scoped session header (L929)<br>mobile controls meet touch sizing and video cards support keyboard activation (L970)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1046)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1047) | const downloadHref=await page.locator("a.action").filter({hasText:"下载"}).getAttribute("href"); |
| `.appearance-toolbar` | .top-actions>.appearance-toolbar | appearance shortcut controls theme and cover privacy on desktop and mobile (L1090) | await expect(page.locator(".top-actions>.appearance-toolbar")).toHaveCount(1); |
| `.appearance-trigger` | .appearance-trigger,.notification-button,.avatar | appearance shortcut controls theme and cover privacy on desktop and mobile (L1109) | const mobileCenters=await page.locator(".top-actions").evaluate(actions=>[...actions.querySelectorAll<HTMLElement>(".appearance... |
| `.app-shell` | .app-shell | gateway subpath prefixes API and media URLs without adding fnOS close actions (L1018)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1020)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1100) | await expect(page.locator(".app-shell")).toHaveClass(/access-gateway/); |
| `.avatar` | .avatar &nbsp;•&nbsp; .appearance-trigger,.notification-button,.avatar | <helper openAuditPage> (L228)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1054)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1109) | else{await page.locator(".avatar").click();await page.locator(".account-popover").getByRole("button",{name:"个人中心"}).click()} |
| `.backup-file-picker` | .backup-file-picker input[type="file"] | backup download and restore stay usable on desktop and mobile (L782)<br>backup restore shows a short authentication error without retaining the password (L807) | await page.locator('.backup-file-picker input[type="file"]').setInputFiles({ |
| `.backup-history` | .backup-history | backup download and restore stay usable on desktop and mobile (L776) | await page.locator(".backup-history").getByRole("button",{name:"下载"}).click(); |
| `.card-menu-wrap` | .library-avatar,.source-badge,.card-menu-wrap | mobile home syncs its column layout and keeps actions in video details (L451) | await expect(firstCard.locator(".library-avatar,.source-badge,.card-menu-wrap")).toHaveCount(0); |
| `.cell-actions` | .cell-actions button | upload cards keep selection, status, content and actions in stable columns (L1510) | const actionTexts=await row.locator(".cell-actions button").evaluateAll(nodes=>nodes.map(node=>node.textContent?.trim()\|\|"")); |
| `.cell-bar` | .cell-bar &nbsp;•&nbsp; .cell-status .cell-bar | mobile upload records clean noisy names, expose status hierarchy and stay contained (L1462)<br>task centre owns only ai and scan lanes and keeps every count honest (L1947)<br>task centre owns only ai and scan lanes and keeps every count honest (L1948)<br>task centre defers to the resource endpoint when a running row is a leftover (L2641) | await expect(page.locator(".transfer-row").filter({hasText:"ssnn3"}).locator(".cell-bar")).toHaveCount(0); |
| `.cell-name` | .cell-name>span &nbsp;•&nbsp; .cell-name strong &nbsp;•&nbsp; .task-row .cell-name strong &nbsp;•&nbsp; .task-row .cell-name>span &nbsp;•&nbsp; .task-group-summary .cell-name strong &nbsp;•&nbsp; .task-group-summary .cell-name>span &nbsp;•&nbsp; .task-row:visible .cell-name strong | upload completion stays on the current page and exposes WebDAV transfer stages (L1391)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1451)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1452)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1455)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1461)<br>task centre owns only ai and scan lanes and keeps every count honest (L1909)<br>task centre searches, sorts and cancels in bulk on the server (L2511)<br>task centre searches, sorts and cancels in bulk on the server (L2512)<br>identical failures collapse into one group row that can expand (L2566)<br>identical failures collapse into one group row that can expand (L2567)<br>identical failures collapse into one group row that can expand (L2571)<br>identical failures collapse into one group row that can expand (L2576) | await expect(stageRow.locator(".cell-name>span")).toHaveText("已传输 5 B / 5 B"); // 副行只说额外信息，不复述状态 |
| `.cell-percent` | .cell-percent | upload completion stays on the current page and exposes WebDAV transfer stages (L1390) | await expect(stageRow.locator(".cell-percent")).toHaveText("45%"); |
| `.cell-size` | .transfer-row .cell-size &nbsp;•&nbsp; .cell-size | upload cards keep selection, status, content and actions in stable columns (L1495)<br>task centre owns only ai and scan lanes and keeps every count honest (L1950)<br>task centre owns only ai and scan lanes and keeps every count honest (L1956) | await expect(page.locator(".transfer-row .cell-size")).toHaveCount(0); |
| `.cell-status` | .cell-status .chip &nbsp;•&nbsp; .cell-status .cell-bar | upload completion stays on the current page and exposes WebDAV transfer stages (L1389)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1459)<br>upload cards keep selection, status, content and actions in stable columns (L1519)<br>task centre owns only ai and scan lanes and keeps every count honest (L1946)<br>task centre owns only ai and scan lanes and keeps every count honest (L1948)<br>task centre defers to the resource endpoint when a running row is a leftover (L2640) | await expect(stageRow.locator(".cell-status .chip")).toHaveText("上传中"); // 统一短词表，不再回显 stage_label |
| `.cell-target` | .task-row .cell-target | task centre owns only ai and scan lanes and keeps every count honest (L1936) | await expect(page.locator(".task-row .cell-target")).toHaveCount(0); |
| `.cell-thumb` | .cell-thumb .thumb-glyph &nbsp;•&nbsp; .cell-thumb .thumb-badge &nbsp;•&nbsp; .cell-thumb | upload completion stays on the current page and exposes WebDAV transfer stages (L1388)<br>upload cards keep selection, status, content and actions in stable columns (L1508)<br>task centre owns only ai and scan lanes and keeps every count honest (L1959) | await expect(stageRow.locator(".cell-thumb .thumb-glyph")).toHaveText("③"); |
| `.chip` | .cell-status .chip &nbsp;•&nbsp; .chip | upload completion stays on the current page and exposes WebDAV transfer stages (L1389)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1459)<br>upload cards keep selection, status, content and actions in stable columns (L1518)<br>upload cards keep selection, status, content and actions in stable columns (L1519)<br>task centre owns only ai and scan lanes and keeps every count honest (L1945)<br>task centre owns only ai and scan lanes and keeps every count honest (L1946)<br>task centre defers to the resource endpoint when a running row is a leftover (L2640) | await expect(stageRow.locator(".cell-status .chip")).toHaveText("上传中"); // 统一短词表，不再回显 stage_label |
| `.chip-row` | .video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button | desktop primary text does not regress to undersized labels (L1700) | const undersized=await page.locator(".video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row butto... |
| `.closing` | .mobile-more-menu.closing | <helper visualSnapshot> (L175) | await expect(page.locator(".mobile-more-menu.closing")).toHaveCount(0); |
| `.collection-browser-grid` | .collection-browser-grid .collection-overview-card &nbsp;•&nbsp; .collection-browser-grid | home shelves open bounded browse views and preserve browser navigation (L337)<br>profile, collections, upload state and settings sections work on mobile (L1182) | await expect(page.locator(".collection-browser-grid .collection-overview-card")).toHaveCount(1); |
| `.collection-group-row` | .collection-group-row | nested collection directories stay usable on mobile (L659) | await expect(page.locator(".collection-group-row").filter({hasText:"第一章"})).toBeVisible(); |
| `.collection-list` | .collection-list | collection default categories can be saved and propagated (L629)<br>nested collection directories stay usable on mobile (L658) | await page.locator(".collection-list").getByRole("button",{name:/示例合集/}).click(); |
| `.collection-overview-card` | .collection-browser-grid .collection-overview-card | home shelves open bounded browse views and preserve browser navigation (L337) | await expect(page.locator(".collection-browser-grid .collection-overview-card")).toHaveCount(1); |
| `.collection-preview-directory` | .collection-preview-directory | home shelves open bounded browse views and preserve browser navigation (L332)<br>profile, collections, upload state and settings sections work on mobile (L1180) | await expect(page.locator(".collection-preview-directory")).toBeVisible(); |
| `.collection-preview-video` | .collection-preview-video,.collection-video-row &nbsp;•&nbsp; .collection-preview-video | home shelves open bounded browse views and preserve browser navigation (L338)<br>profile, collections, upload state and settings sections work on mobile (L1169) | await expect(page.locator(".collection-preview-video,.collection-video-row")).toHaveCount(0); |
| `.collection-row-actions` | .collection-row-actions | home shelves open bounded browse views and preserve browser navigation (L333)<br>profile, collections, upload state and settings sections work on mobile (L1170)<br>profile, collections, upload state and settings sections work on mobile (L1173) | await expect(page.locator(".collection-row-actions")).toHaveCount(0); |
| `.collection-tag-rules` | .collection-tag-rules | collection default categories can be saved and propagated (L632) | const rules=page.locator(".collection-tag-rules"); |
| `.collection-video-list` | .collection-video-list > article | profile, collections, upload state and settings sections work on mobile (L1172) | await expect(page.locator(".collection-video-list > article")).toHaveCount(8); |
| `.collection-video-row` | .collection-preview-video,.collection-video-row &nbsp;•&nbsp; .collection-video-row | home shelves open bounded browse views and preserve browser navigation (L338)<br>nested collection directories stay usable on mobile (L660) | await expect(page.locator(".collection-preview-video,.collection-video-row")).toHaveCount(0); |
| `.content` | .content | <helper visualSnapshot> (L197)<br>mobile app hierarchy uses immersive secondary screens and system history (L431)<br>mobile app hierarchy uses immersive secondary screens and system history (L432)<br>mobile app hierarchy uses immersive secondary screens and system history (L441)<br>mobile home pull gesture refreshes all visible dashboard resources (L752)<br>mobile bottom bar has five destinations and more supports every close method (L839)<br>mobile bottom bar has five destinations and more supports every close method (L840)<br>mobile bottom bar has five destinations and more supports every close method (L844)<br>mobile bottom bar has five destinations and more supports every close method (L876)<br>mobile bottom bar has five destinations and more supports every close method (L877)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1020)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1031)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1032)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1034)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1036)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1039)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1463)<br>critical pages stay horizontally contained across supported viewports (L2342) | topbar: rect(".topbar"), sidebar: rect(".sidebar"), content: rect(".content"), page: rect(".page"), |
| `.continue-card` | .profile-continue-grid .continue-card | profile, collections, upload state and settings sections work on mobile (L1153)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1790) | await expect(page.locator(".profile-continue-grid .continue-card")).toHaveCount(8); |
| `.count` | b.count | task centre owns only ai and scan lanes and keeps every count honest (L1983) | const badge=Number(((await button.locator("b.count").innerText())\|\|"0").trim()); |
| `.custom-player` | .custom-player | player attempts compatible HLS only once after native playback fails (L1847)<br>mobile touch taps reach player controls instead of the gesture surface (L2187)<br>mobile touch taps reach player controls instead of the gesture surface (L2191)<br>mobile touch taps reach player controls instead of the gesture surface (L2193)<br>mobile touch taps reach player controls instead of the gesture surface (L2195)<br>mobile touch taps reach player controls instead of the gesture surface (L2217)<br>mobile touch taps reach player controls instead of the gesture surface (L2225) | await expect(page.locator(".custom-player")).toHaveAttribute("data-playback-source","compatible"); |
| `.drop-zone` | .drop-zone input[type=file] | upload picker appends and removes multiple files (L559)<br>upload batch metadata survives closing the dialog while chunks continue (L603)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1368)<br>upload center paginates history while global state keeps resumable tasks (L1426)<br>multi-file upload keeps an independent optional title for every video (L1574) | const picker = page.locator(".drop-zone input[type=file]"); |
| `.duration` | .duration &nbsp;•&nbsp; .video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button | video covers summarize classification tags without crowding mobile cards (L360)<br>mobile home syncs its column layout and keeps actions in video details (L452)<br>desktop primary text does not regress to undersized labels (L1700) | const contained=await first.locator(".video-thumb").evaluate(thumb=>{const cover=thumb.getBoundingClientRect();const tags=thumb... |
| `.ended` | .task-row.ended | task centre owns only ai and scan lanes and keeps every count honest (L1926)<br>task centre owns only ai and scan lanes and keeps every count honest (L1930) | await expect(page.locator(".task-row.ended")).toHaveCount(0); |
| `.eyebrow` | .eyebrow | no page renders its eyebrow twice and grouped pages name their navigation group (L2420) | eyebrow:normalise(node.querySelector(".eyebrow")?.textContent), |
| `.failed` | .task-row.failed | task centre owns only ai and scan lanes and keeps every count honest (L1927)<br>task centre owns only ai and scan lanes and keeps every count honest (L1931) | await expect(page.locator(".task-row.failed")).toHaveCount(1); |
| `.failure-summary` | .failure-summary | task centre sidebar badge names its own subject and stays separate from upload failures (L2466)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2472) | const summary=page.locator(".failure-summary"); |
| `.filter-row` | .filter-row select | search focus and mobile filters remain contained (L298) | const selectStyles=await page.locator(".filter-row select").evaluateAll(elements=>elements.map(element=>({appearance:getCompute... |
| `.global-search` | .global-search>input:not([type=file]) &nbsp;•&nbsp; .global-search input:not([type=file]) | search focus and mobile filters remain contained (L281)<br>source, search and recommendation cards support keyboard activation (L994)<br>source, search and recommendation cards support keyboard activation (L995) | const globalInput=page.locator(".global-search>input:not([type=file])"); |
| `.gpu-mode-panel` | .gpu-mode-panel | resource panel explains and manually verifies legacy rclone processes (L1302)<br>resource panel explains and manually verifies legacy rclone processes (L1304) | await expect(page.locator(".gpu-mode-panel")).toContainText("2 streams · batch 2"); |
| `.hidden` | .panel:not(.hidden) | appearance follows the system and allows an explicit override (L1078) | const palette=await page.evaluate(()=>({background:getComputedStyle(document.body).backgroundColor,surface:getComputedStyle(doc... |
| `.home-collection-card` | .home-collection-card &nbsp;•&nbsp; .home-collection-card>span &nbsp;•&nbsp; .home-collection-card .thumb-image | home shelves open bounded browse views and preserve browser navigation (L330)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1096)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1101) | await page.locator(".home-collection-card").click(); |
| `.home-content-rail` | .home-content-rail | desktop home and tag management visual contract (L250)<br>desktop home and tag management visual contract (L256)<br>home shelves open bounded browse views and preserve browser navigation (L319)<br>home shelves open bounded browse views and preserve browser navigation (L335)<br>mobile home syncs its column layout and keeps actions in video details (L461) | await expect(page.locator(".home-content-rail")).toHaveCount(4); |
| `.home-feed` | .home-feed | desktop home and tag management visual contract (L254)<br>desktop home and tag management visual contract (L255)<br>mobile home syncs its column layout and keeps actions in video details (L460) | await expect(page.locator(".home-feed").getByRole("button",{name:"单列显示"})).toHaveCount(0); |
| `.home-focused-browser` | .home-focused-browser .home-video-grid &nbsp;•&nbsp; .home-focused-browser &nbsp;•&nbsp; .home-focused-browser .video-card | desktop home and tag management visual contract (L258)<br>home shelves open bounded browse views and preserve browser navigation (L322)<br>home shelves open bounded browse views and preserve browser navigation (L323)<br>home shelves open bounded browse views and preserve browser navigation (L325)<br>home shelves open bounded browse views and preserve browser navigation (L329)<br>mobile home syncs its column layout and keeps actions in video details (L463) | const focusedGrid=page.locator(".home-focused-browser .home-video-grid"); |
| `.home-rail-track` | .video-grid,.home-rail-track &nbsp;•&nbsp; .home-rail-track &nbsp;•&nbsp; .home-rail-track .video-card | <helper visualSnapshot> (L198)<br>desktop home and tag management visual contract (L251)<br>desktop home and tag management visual contract (L253)<br>video covers summarize classification tags without crowding mobile cards (L354)<br>video covers summarize classification tags without crowding mobile cards (L359)<br>mobile navigation keeps every page reachable (L372)<br>mobile home syncs its column layout and keeps actions in video details (L448)<br>mobile home syncs its column layout and keeps actions in video details (L475)<br>mobile controls meet touch sizing and video cards support keyboard activation (L969) | videoGrid: rect(".video-grid,.home-rail-track"), tagGroups: rect(".tag-groups"), mobileMore: rect(".mobile-more-menu"), |
| `.home-video-grid` | .home-focused-browser .home-video-grid | desktop home and tag management visual contract (L258)<br>mobile home syncs its column layout and keeps actions in video details (L463) | const focusedGrid=page.locator(".home-focused-browser .home-video-grid"); |
| `.icon-button` | .icon-button &nbsp;•&nbsp; button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible | settings and icons stay usable at ${width}px (L498)<br>mobile controls meet touch sizing and video cards support keyboard activation (L970) | const centers = [...document.querySelectorAll<HTMLElement>(".icon-button")] |
| `.io-overview` | .io-overview | resource panel explains and manually verifies legacy rclone processes (L1300)<br>resource panel explains and manually verifies legacy rclone processes (L1301) | await expect(page.locator(".io-overview")).toContainText("应用数据卷利用率 21.4%"); |
| `.job-cleanup-open` | .job-cleanup-open | task centre cleanup purges on the server and never claims to free disk space (L2784) | await page.locator(".job-cleanup-open").click(); |
| `.job-lane-filters` | .job-lane-filters[role=tablist]>button &nbsp;•&nbsp; .job-lane-filters>button &nbsp;•&nbsp; .job-lane-filters | task centre owns only ai and scan lanes and keeps every count honest (L1913)<br>task centre owns only ai and scan lanes and keeps every count honest (L1914)<br>task centre owns only ai and scan lanes and keeps every count honest (L2018)<br>task centre owns only ai and scan lanes and keeps every count honest (L2024)<br>task centre owns only ai and scan lanes and keeps every count honest (L2034)<br>task centre owns only ai and scan lanes and keeps every count honest (L2037) | await expect(page.locator(".job-lane-filters[role=tablist]>button")).toHaveCount(3); |
| `.job-status-filters` | .job-status-filters[role=tablist]>button &nbsp;•&nbsp; .job-status-filters>button &nbsp;•&nbsp; .job-status-filters button | task centre owns only ai and scan lanes and keeps every count honest (L1915)<br>task centre owns only ai and scan lanes and keeps every count honest (L1916)<br>task centre owns only ai and scan lanes and keeps every count honest (L1928)<br>task centre owns only ai and scan lanes and keeps every count honest (L1933)<br>task centre owns only ai and scan lanes and keeps every count honest (L1962)<br>task centre owns only ai and scan lanes and keeps every count honest (L1974)<br>task centre owns only ai and scan lanes and keeps every count honest (L1982)<br>task centre owns only ai and scan lanes and keeps every count honest (L1995)<br>task centre owns only ai and scan lanes and keeps every count honest (L2012)<br>task centre owns only ai and scan lanes and keeps every count honest (L2029)<br>task centre owns only ai and scan lanes and keeps every count honest (L2038) | await expect(page.locator(".job-status-filters[role=tablist]>button")).toHaveCount(5); |
| `.lane-ai` | .task-row.lane-ai | task centre owns only ai and scan lanes and keeps every count honest (L1966) | const row=[...document.querySelectorAll(".task-row.lane-ai")][0]; |
| `.lane-download` | .task-row.lane-download | task centre owns only ai and scan lanes and keeps every count honest (L1922) | await expect(page.locator(".task-row.lane-download")).toHaveCount(0); |
| `.lane-scan` | .task-row:not(.lane-scan) | task centre owns only ai and scan lanes and keeps every count honest (L2021) | await expect(page.locator(".task-row:not(.lane-scan)")).toHaveCount(0); |
| `.lane-strip` | .lane-strip article | task centre announces a paused queue and offers the symmetric resume (L2615)<br>task centre announces a paused queue and offers the symmetric resume (L2616) | await expect(page.locator(".lane-strip article").first()).toContainText("已暂停"); |
| `.lane-transfer` | .task-row.lane-transfer | task centre owns only ai and scan lanes and keeps every count honest (L1921) | await expect(page.locator(".task-row.lane-transfer")).toHaveCount(0); |
| `.library-avatar` | .library-avatar,.source-badge,.card-menu-wrap | mobile home syncs its column layout and keeps actions in video details (L451) | await expect(firstCard.locator(".library-avatar,.source-badge,.card-menu-wrap")).toHaveCount(0); |
| `.match-excerpt` | .match-excerpt | search supports five recognition types, timed subtitle excerpts and image filter correction (L1686) | await expect(page.locator(".match-excerpt")).toHaveText("远处传来海浪声音"); |
| `.mobile-more-backdrop` | .mobile-more-backdrop &nbsp;•&nbsp; body > .mobile-more-backdrop | mobile more closes on browser back and keeps each item centered (L529)<br>mobile bottom bar has five destinations and more supports every close method (L846)<br>mobile bottom bar has five destinations and more supports every close method (L869) | await expect(page.locator(".mobile-more-backdrop")).toBeVisible(); |
| `.mobile-more-button` | .mobile-more-button | no page renders its eyebrow twice and grouped pages name their navigation group (L2413) | await page.locator(".mobile-more-button").click({force:true}); |
| `.mobile-more-grid` | .mobile-more-grid &nbsp;•&nbsp; .mobile-more-grid>.mobile-more-item | mobile bottom bar has five destinations and more supports every close method (L849)<br>mobile bottom bar has five destinations and more supports every close method (L854)<br>gateway SSO recovers without a cookie and persists its scoped session header (L923) | const grid=document.querySelector<HTMLElement>(".mobile-more-grid")!; |
| `.mobile-more-icon` | .mobile-more-icon | mobile more closes on browser back and keeps each item centered (L536)<br>mobile bottom bar has five destinations and more supports every close method (L856)<br>gateway SSO recovers without a cookie and persists its scoped session header (L923) | const icon=item.querySelector<HTMLElement>(".mobile-more-icon")\|\|item.querySelector<SVGElement>("svg")!; |
| `.mobile-more-item` | .mobile-more-grid>.mobile-more-item &nbsp;•&nbsp; .mobile-more-item | mobile bottom bar has five destinations and more supports every close method (L854)<br>gateway SSO recovers without a cookie and persists its scoped session header (L923)<br>mobile more uses the dark app palette when following the system (L1128) | const itemLayout=await page.locator(".mobile-more-grid>.mobile-more-item").evaluateAll(items=>items.map(item=>{ |
| `.mobile-more-list` | .mobile-more-list | mobile app hierarchy uses immersive secondary screens and system history (L414) | await page.locator(".mobile-more-list").getByRole("button",{name:new RegExp(menuName)}).first().click(); |
| `.mobile-more-menu` | .mobile-more-menu.closing &nbsp;•&nbsp; .mobile-more-menu | <helper visualSnapshot> (L175)<br><helper visualSnapshot> (L198)<br><helper openSettings> (L209)<br><helper openAuditPage> (L234)<br>mobile navigation keeps every page reachable (L379)<br>mobile navigation keeps every page reachable (L381)<br>mobile navigation keeps every page reachable (L388)<br>mobile more closes on browser back and keeps each item centered (L531)<br>mobile more closes on browser back and keeps each item centered (L533)<br>nested collection directories stay usable on mobile (L656)<br>mobile bottom bar has five destinations and more supports every close method (L847)<br>mobile bottom bar has five destinations and more supports every close method (L871)<br>mobile bottom bar has five destinations and more supports every close method (L873)<br>mobile bottom bar has five destinations and more supports every close method (L875)<br>mobile bottom bar has five destinations and more supports every close method (L882)<br>mobile bottom bar has five destinations and more supports every close method (L890)<br>mobile bottom bar has five destinations and more supports every close method (L892)<br>mobile bottom bar has five destinations and more supports every close method (L893)<br>mobile bottom bar has five destinations and more supports every close method (L894)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1038)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1051)<br>mobile more uses the dark app palette when following the system (L1128)<br>profile, collections, upload state and settings sections work on mobile (L1165)<br>profile, collections, upload state and settings sections work on mobile (L1186)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1475)<br>recycle bin has loading, empty, restore and permanent-delete states (L1610)<br>writes a complete light and dark UI audit for desktop and mobile (L2294)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2327)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2329)<br>no page renders its eyebrow twice and grouped pages name their navigation group (L2414) | await expect(page.locator(".mobile-more-menu.closing")).toHaveCount(0); |
| `.mobile-profile-button` | .mobile-profile-button | <helper openAuditPage> (L227)<br>mobile navigation keeps every page reachable (L374)<br>profile, collections, upload state and settings sections work on mobile (L1149)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1788)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1809)<br>profile collections support multi-select cleanup without deleting videos (L2054) | if(mobile)await page.locator(".mobile-profile-button").click(); |
| `.mobile-search-header` | .mobile-search-header | search focus and mobile filters remain contained (L290) | const searchHeaderLayout=await page.locator(".mobile-search-header").evaluate(header=>{const outer=header.getBoundingClientRect... |
| `.model-component` | .model-component &nbsp;•&nbsp; .model-panel .model-components .model-component small &nbsp;•&nbsp; .model-components .model-component &nbsp;•&nbsp; .model-components .model-component small | settings installs each AI model independently and keeps progress on its row (L1231)<br>settings installs each AI model independently and keeps progress on its row (L1232)<br>settings installs each AI model independently and keeps progress on its row (L1233)<br>settings installs each AI model independently and keeps progress on its row (L1234)<br>settings repairs an installed model whose runtime is unavailable (L1271)<br>AI status never renders placeholder conclusions before the response arrives (L1642)<br>AI status never renders placeholder conclusions before the response arrives (L1646)<br>model health is shown on its component and shared runtime is summarized once (L2243)<br>model health is shown on its component and shared runtime is summarized once (L2247)<br>settings renders its shell before models and storage arrive (L2814)<br>settings renders its shell before models and storage arrive (L2816)<br>settings renders its shell before models and storage arrive (L2820) | await expect(page.locator(".model-component")).toHaveCount(3); |
| `.model-components` | .model-components article>button &nbsp;•&nbsp; .model-panel .model-components .model-component small &nbsp;•&nbsp; .model-components .model-component &nbsp;•&nbsp; .model-components .model-component small | mobile upload records clean noisy names, expose status hierarchy and stay contained (L1476)<br>AI status never renders placeholder conclusions before the response arrives (L1642)<br>settings renders its shell before models and storage arrive (L2814)<br>settings renders its shell before models and storage arrive (L2816)<br>settings renders its shell before models and storage arrive (L2820) | const modelActions=page.locator(".model-components article>button"); |
| `.model-install-progress` | .model-install-progress | settings installs each AI model independently and keeps progress on its row (L1235)<br>settings installs each AI model independently and keeps progress on its row (L1236)<br>settings repairs an installed model whose runtime is unavailable (L1275) | await expect(visual.locator(".model-install-progress")).toContainText("等待"); |
| `.model-panel` | .model-panel .model-components .model-component small &nbsp;•&nbsp; .model-panel | AI status never renders placeholder conclusions before the response arrives (L1642)<br>AI status never renders placeholder conclusions before the response arrives (L1643)<br>AI status never renders placeholder conclusions before the response arrives (L1644) | await expect(page.locator(".model-panel .model-components .model-component small").first()).toContainText("正在读取模型、运行环境与推理设备…"); |
| `.nav-count-badge` | .nav-count-badge | task centre sidebar badge names its own subject and stays separate from upload failures (L2455)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2456)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2457) | await expect(taskNav.locator(".nav-count-badge")).toHaveText("68"); |
| `.nav-item-1` | .nav-item-1 | continue watching covers use gateway media auth and loading indicators stay centered (L1808) | await page.locator(".nav-item-1").click(); |
| `.nav-item-2` | .nav-item-2 | source, search and recommendation cards support keyboard activation (L993) | await page.locator(".nav-item-2").click(); |
| `.nav-item-3` | .nav-item-3 | source, search and recommendation cards support keyboard activation (L987) | await page.locator(".nav-item-3").click(); |
| `.nav-item-4` | .nav-item-4 | collection default categories can be saved and propagated (L627) | await page.locator(".nav-item-4").click(); |
| `.nav-item-6` | .nav-item-6 &nbsp;•&nbsp; .sidebar nav > .nav-item-6 | task centre owns only ai and scan lanes and keeps every count honest (L1899)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2454)<br>task centre searches, sorts and cancels in bulk on the server (L2507)<br>identical failures collapse into one group row that can expand (L2562)<br>task centre announces a paused queue and offers the symmetric resume (L2609)<br>task centre defers to the resource endpoint when a running row is a leftover (L2635)<br>task centre cleanup purges on the server and never claims to free disk space (L2783) | await page.locator(".nav-item-6").click(); |
| `.nav-item-9` | .sidebar nav > .nav-item-9 | <helper openSettings> (L212)<br>settings and icons stay usable at ${width}px (L495)<br>settings storage reconciles categories and reports what cleanup actually freed (L2739)<br>settings renders its shell before models and storage arrive (L2810) | await page.locator(".sidebar nav > .nav-item-9").click({ force: true }); |
| `.notification-button` | .appearance-trigger,.notification-button,.avatar | appearance shortcut controls theme and cover privacy on desktop and mobile (L1109) | const mobileCenters=await page.locator(".top-actions").evaluate(actions=>[...actions.querySelectorAll<HTMLElement>(".appearance... |
| `.ok` | .storage-notice.ok | settings storage reconciles categories and reports what cleanup actually freed (L2755) | await expect(page.locator(".storage-notice.ok")).toContainText("已删除 12 条记录，实际释放 1.34 GB"); |
| `.page` | .page | <helper visualSnapshot> (L197)<br>mobile bottom bar has five destinations and more supports every close method (L841)<br>mobile bottom bar has five destinations and more supports every close method (L878)<br>no page renders its eyebrow twice and grouped pages name their navigation group (L2416)<br>no page renders its eyebrow twice and grouped pages name their navigation group (L2419) | topbar: rect(".topbar"), sidebar: rect(".sidebar"), content: rect(".content"), page: rect(".page"), |
| `.panel` | .panel:not(.hidden) | appearance follows the system and allows an explicit override (L1078) | const palette=await page.evaluate(()=>({background:getComputedStyle(document.body).backgroundColor,surface:getComputedStyle(doc... |
| `.player-actions` | .player-actions &nbsp;•&nbsp; .player-actions a.action | player time markers stay inside the player and support complete editing (L684)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1046)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1047)<br>player can create a collection and add the current video (L2153) | await expect(page.locator(".player-actions").getByRole("button",{name:/添加时间点/})).toHaveCount(0); |
| `.player-back` | .player-back | mobile app hierarchy uses immersive secondary screens and system history (L437)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1048) | await expect(page.locator(".player-back")).toBeVisible(); |
| `.player-center-status` | .player-center-status | continue watching covers use gateway media auth and loading indicators stay centered (L1816) | const playerLoading=page.locator(".player-center-status"); |
| `.player-gesture-surface` | .player-gesture-surface | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2108)<br>mobile touch taps reach player controls instead of the gesture surface (L2183) | const gestureSurface=page.locator(".player-gesture-surface"); |
| `.player-marker-drawer` | .player-marker-drawer | player time markers stay inside the player and support complete editing (L686)<br>mobile touch taps reach player controls instead of the gesture surface (L2227) | const markerPanel=page.locator(".player-marker-drawer"); |
| `.player-play` | .player-play | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2099)<br>custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2100)<br>mobile touch taps reach player controls instead of the gesture surface (L2178)<br>mobile touch taps reach player controls instead of the gesture surface (L2179) | await page.locator(".player-play").click(); |
| `.player-progress` | .player-progress | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2090) | const progressGeometry=await page.locator(".player-progress").evaluate(element=>{const range=element.getBoundingClientRect(),wr... |
| `.player-progress-buffer` | .player-progress-buffer>i | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2088) | await expect(page.locator(".player-progress-buffer>i")).toHaveCount(2); |
| `.player-rate` | .player-rate>button | custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2105)<br>mobile touch taps reach player controls instead of the gesture surface (L2180) | await page.locator(".player-rate>button").click(); |
| `.player-recommendations-list` | .player-recommendations-list | source, search and recommendation cards support keyboard activation (L1002) | const recommendation=page.locator(".player-recommendations-list").getByRole("button").first(); |
| `.player-stage` | .player-stage | <helper openAuditPage> (L240)<br>mobile app hierarchy uses immersive secondary screens and system history (L434)<br>mobile home syncs its column layout and keeps actions in video details (L478)<br>mobile controls meet touch sizing and video cards support keyboard activation (L977)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1819) | if(destination==="player")await expect(page.locator(".player-stage")).toBeVisible(); |
| `.player-title` | .player-title h1 | source, search and recommendation cards support keyboard activation (L1000)<br>source, search and recommendation cards support keyboard activation (L1007)<br>mobile player contains long curated titles and control intrinsic widths (L2127) | await expect(page.locator(".player-title h1")).toHaveText("示例影片：已整理的私人收藏"); |
| `.preview-cache-cleanup` | .preview-cache-cleanup | settings storage reconciles categories and reports what cleanup actually freed (L2757) | await page.locator(".preview-cache-cleanup").click(); |
| `.profile-continue-grid` | .profile-continue-grid .continue-card | profile, collections, upload state and settings sections work on mobile (L1153)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1790) | await expect(page.locator(".profile-continue-grid .continue-card")).toHaveCount(8); |
| `.profile-page` | .profile-page>.segment-nav | writes a complete light and dark UI audit for desktop and mobile (L2276)<br>writes a complete light and dark UI audit for desktop and mobile (L2280) | await page.locator(".profile-page>.segment-nav").getByRole("button",{name:"个人资料"}).click(); |
| `.profile-selection-bar` | .profile-selection-bar | profile collections support multi-select cleanup without deleting videos (L2066) | await page.locator(".profile-selection-bar").getByRole("button",{name:item.button}).click(); |
| `.profile-stats` | .profile-stats article | profile, collections, upload state and settings sections work on mobile (L1152) | await expect(page.locator(".profile-stats article")).toHaveCount(4); |
| `.profile-videos` | .profile-videos .video-card &nbsp;•&nbsp; .profile-videos | profile collections support multi-select cleanup without deleting videos (L2062)<br>profile collections support multi-select cleanup without deleting videos (L2063)<br>profile collections support multi-select cleanup without deleting videos (L2064)<br>writes a complete light and dark UI audit for desktop and mobile (L2281)<br>writes a complete light and dark UI audit for desktop and mobile (L2282) | await expect(page.locator(".profile-videos .video-card")).toHaveCount(8); |
| `.pull-refresh` | .pull-refresh | mobile home pull gesture refreshes all visible dashboard resources (L755)<br>mobile home pull gesture refreshes all visible dashboard resources (L756) | await expect(page.locator(".pull-refresh")).toHaveClass(/ready/); |
| `.purge-preview` | .purge-preview | upload centre previews its cleanup and deletes exactly what it announced (L2676)<br>task centre cleanup purges on the server and never claims to free disk space (L2790)<br>task centre cleanup purges on the server and never claims to free disk space (L2791) | await expect(dialog.locator(".purge-preview")).toContainText("跳过 1 条进行中"); |
| `.purge-purgeable` | .purge-purgeable | upload centre previews its cleanup and deletes exactly what it announced (L2670) | await expect(dialog.locator(".purge-purgeable")).toContainText("失败 1"); |
| `.purge-result` | .purge-result | upload centre previews its cleanup and deletes exactly what it announced (L2690)<br>upload centre previews its cleanup and deletes exactly what it announced (L2691)<br>task centre cleanup purges on the server and never claims to free disk space (L2798)<br>task centre cleanup purges on the server and never claims to free disk space (L2799) | await expect(page.locator(".purge-result")).toContainText("上次清理删除 4 条"); |
| `.purge-warning` | .purge-warning | upload centre previews its cleanup and deletes exactly what it announced (L2673) | await expect(dialog.locator(".purge-warning")).toContainText("删除后无法断点续传，只能重新上传"); |
| `.rclone-reconcile` | .rclone-reconcile | resource panel explains and manually verifies legacy rclone processes (L1306)<br>resource panel explains and manually verifies legacy rclone processes (L1307) | await expect(page.locator(".rclone-reconcile")).toContainText("1 个旧实例正在安全核验"); |
| `.recognition-filter` | .recognition-filter button | mobile upload records clean noisy names, expose status hierarchy and stay contained (L1471) | const filterHeights=await page.locator(".recognition-filter button").evaluateAll(buttons=>buttons.map(button=>button.getBoundin... |
| `.recovery-purge` | .recovery-purge | settings storage reconciles categories and reports what cleanup actually freed (L2748)<br>settings storage reconciles categories and reports what cleanup actually freed (L2751) | await page.locator(".recovery-purge").click(); |
| `.resource-panel` | .resource-panel | writes a complete light and dark UI audit for desktop and mobile (L2286) | await expect(page.locator(".resource-panel")).toBeVisible(); |
| `.row-head-line` | .row-head-line &nbsp;•&nbsp; .row-head-line>*:visible | upload cards keep selection, status, content and actions in stable columns (L1492)<br>upload cards keep selection, status, content and actions in stable columns (L1493)<br>upload cards keep selection, status, content and actions in stable columns (L1498)<br>task centre owns only ai and scan lanes and keeps every count honest (L1934)<br>task centre owns only ai and scan lanes and keeps every count honest (L1935)<br>task centre owns only ai and scan lanes and keeps every count honest (L1939)<br>task centre owns only ai and scan lanes and keeps every count honest (L2036) | await expect(page.locator(".row-head-line")).toBeVisible(); |
| `.search-result` | .search-result | search supports five recognition types, timed subtitle excerpts and image filter correction (L1687) | await expect(page.locator(".search-result")).toContainText("1:05–1:08"); |
| `.segment-nav` | .segment-nav &nbsp;•&nbsp; .profile-page>.segment-nav | profile collections support multi-select cleanup without deleting videos (L2061)<br>writes a complete light and dark UI audit for desktop and mobile (L2276)<br>writes a complete light and dark UI audit for desktop and mobile (L2280) | await page.locator(".segment-nav").getByRole("button",{name:item.tab,exact:true}).click(); |
| `.selected-files` | .selected-files>div | upload picker appends and removes multiple files (L564)<br>upload picker appends and removes multiple files (L566)<br>upload picker appends and removes multiple files (L568) | await expect(page.locator(".selected-files>div")).toHaveCount(2); |
| `.settings-segments` | .settings-segments | resource panel explains and manually verifies legacy rclone processes (L1299)<br>storage page separates AI, rclone and OpenList temporary usage (L1320)<br>remote source capacity supports a truthful manual override when OpenList omits quota (L1341)<br>writes a complete light and dark UI audit for desktop and mobile (L2285)<br>settings storage reconciles categories and reports what cleanup actually freed (L2740)<br>settings renders its shell before models and storage arrive (L2813)<br>settings renders its shell before models and storage arrive (L2817) | await page.locator(".settings-segments").getByRole("button",{name:"播放与资源"}).click(); |
| `.shared-runtime` | .shared-runtime | model health is shown on its component and shared runtime is summarized once (L2245)<br>model health is shown on its component and shared runtime is summarized once (L2246) | await expect(page.locator(".shared-runtime")).toHaveCount(1); |
| `.sheet-close` | .sheet-close | mobile bottom bar has five destinations and more supports every close method (L874)<br>gateway SSO recovers without a cookie and persists its scoped session header (L925)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1037)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1052)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2328) | await page.locator(".sheet-close").click(); |
| `.sidebar` | .sidebar &nbsp;•&nbsp; .sidebar nav > .nav-item-9 &nbsp;•&nbsp; .sidebar nav > .upload-status &nbsp;•&nbsp; .sidebar nav > button:visible &nbsp;•&nbsp; .sidebar nav > .upload-status b &nbsp;•&nbsp; .video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button &nbsp;•&nbsp; .sidebar nav > .upload-status .upload-status-subject &nbsp;•&nbsp; .sidebar nav > .nav-item-6 | <helper visualSnapshot> (L197)<br><helper openSettings> (L212)<br>mobile navigation keeps every page reachable (L383)<br>mobile navigation keeps every page reachable (L391)<br>mobile app hierarchy uses immersive secondary screens and system history (L417)<br>mobile app hierarchy uses immersive secondary screens and system history (L421)<br>mobile app hierarchy uses immersive secondary screens and system history (L436)<br>settings and icons stay usable at ${width}px (L491)<br>settings and icons stay usable at ${width}px (L495)<br>mobile more closes on browser back and keeps each item centered (L549)<br>upload picker appends and removes multiple files (L558)<br>mobile bottom bar has five destinations and more supports every close method (L823)<br>mobile bottom bar has five destinations and more supports every close method (L848)<br>profile, collections, upload state and settings sections work on mobile (L1142)<br>profile, collections, upload state and settings sections work on mobile (L1143)<br>profile, collections, upload state and settings sections work on mobile (L1146)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1367)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1381)<br>upload center paginates history while global state keeps resumable tasks (L1409)<br>upload center paginates history while global state keeps resumable tasks (L1410)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1450)<br>upload cards keep selection, status, content and actions in stable columns (L1490)<br>upload filters keep the list, summary and pagination on the same result set (L1550)<br>desktop primary text does not regress to undersized labels (L1700)<br>transfer center exposes upload and system aria2 download flows (L1749)<br>transfer center exposes upload and system aria2 download flows (L1750)<br>transfer center exposes upload and system aria2 download flows (L1751)<br>transfer center exposes upload and system aria2 download flows (L1752)<br>desktop upload center opens the task list while the top action opens the picker (L1854)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2308)<br>form controls are self-drawn and icons stay on the UI scale (L2356)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2451)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2454)<br>identical failures collapse into one group row that can expand (L2562)<br>task centre defers to the resource endpoint when a running row is a leftover (L2635)<br>upload centre previews its cleanup and deletes exactly what it announced (L2662)<br>upload centre batch mode can discard the selected records (L2707)<br>settings storage reconciles categories and reports what cleanup actually freed (L2739)<br>settings renders its shell before models and storage arrive (L2810) | topbar: rect(".topbar"), sidebar: rect(".sidebar"), content: rect(".content"), page: rect(".page"), |
| `.skeleton-rows` | .skeleton-rows &nbsp;•&nbsp; .storage-panel-v2 .skeleton-rows | settings renders its shell before models and storage arrive (L2815)<br>settings renders its shell before models and storage arrive (L2818) | await expect(page.locator(".skeleton-rows").first()).toBeVisible(); |
| `.source-badge` | .library-avatar,.source-badge,.card-menu-wrap | mobile home syncs its column layout and keeps actions in video details (L451) | await expect(firstCard.locator(".library-avatar,.source-badge,.card-menu-wrap")).toHaveCount(0); |
| `.source-capacities` | .source-capacities article | remote source capacity supports a truthful manual override when OpenList omits quota (L1342) | const capacity=page.locator(".source-capacities article").filter({hasText:"yidongpan/test"}); |
| `.sr-only` | .sr-only | failed upload status is accessible, capped at 99+ and respects reduced motion (L2319) | clone.querySelectorAll(".sr-only").forEach(node=>node.remove()); |
| `.stale-note` | .stale-note | task centre defers to the resource endpoint when a running row is a leftover (L2642) | await expect(row.locator(".stale-note")).toContainText("系统报告没有运行中的任务"); |
| `.status-line` | .status-line | task centre owns only ai and scan lanes and keeps every count honest (L2003)<br>task centre owns only ai and scan lanes and keeps every count honest (L2006)<br>task centre owns only ai and scan lanes and keeps every count honest (L2009)<br>task centre searches, sorts and cancels in bulk on the server (L2536) | await expect(page.locator(".status-line")).toContainText("已重新排队 1 个失败任务"); |
| `.storage-categories` | .storage-panel-v2 .storage-categories | settings storage reconciles categories and reports what cleanup actually freed (L2743) | await expect(page.locator(".storage-panel-v2 .storage-categories")).toContainText("上传恢复副本"); |
| `.storage-notice` | .storage-notice &nbsp;•&nbsp; .storage-notice.ok &nbsp;•&nbsp; .storage-notice.warn | settings storage reconciles categories and reports what cleanup actually freed (L2749)<br>settings storage reconciles categories and reports what cleanup actually freed (L2755)<br>settings storage reconciles categories and reports what cleanup actually freed (L2759) | await expect(page.locator(".storage-notice").first()).toContainText("试算：将删除 12 条"); |
| `.storage-panel-v2` | .storage-panel-v2 &nbsp;•&nbsp; .storage-panel-v2 .storage-categories &nbsp;•&nbsp; .storage-panel-v2 .storage-reconcile &nbsp;•&nbsp; .storage-panel-v2 .skeleton-rows | profile, collections, upload state and settings sections work on mobile (L1189)<br>profile, collections, upload state and settings sections work on mobile (L1190)<br>settings storage reconciles categories and reports what cleanup actually freed (L2743)<br>settings storage reconciles categories and reports what cleanup actually freed (L2744)<br>settings storage reconciles categories and reports what cleanup actually freed (L2745)<br>settings storage reconciles categories and reports what cleanup actually freed (L2746)<br>settings renders its shell before models and storage arrive (L2818) | await expect(page.locator(".storage-panel-v2").getByText("NAS 本地暂存 / 缓存")).toBeVisible(); |
| `.storage-reconcile` | .storage-panel-v2 .storage-reconcile &nbsp;•&nbsp; .storage-reconcile | settings storage reconciles categories and reports what cleanup actually freed (L2744)<br>settings storage reconciles categories and reports what cleanup actually freed (L2745)<br>settings storage reconciles categories and reports what cleanup actually freed (L2746)<br>settings renders its shell before models and storage arrive (L2821) | await expect(page.locator(".storage-panel-v2 .storage-reconcile")).toContainText("分类合计"); |
| `.tag-groups` | .tag-groups | <helper visualSnapshot> (L198) | videoGrid: rect(".video-grid,.home-rail-track"), tagGroups: rect(".tag-groups"), mobileMore: rect(".mobile-more-menu"), |
| `.tag-list` | .tag-list article | mobile navigation keeps every page reachable (L392) | const tagActions = page.locator(".tag-list article").first().locator(":scope > button"); |
| `.task-group` | .task-group | task centre owns only ai and scan lanes and keeps every count honest (L1907)<br>identical failures collapse into one group row that can expand (L2564)<br>identical failures collapse into one group row that can expand (L2565) | await expect(page.locator(".task-group")).toHaveCount(0); |
| `.task-group-summary` | .task-group-summary .cell-name strong &nbsp;•&nbsp; .task-group-summary .cell-name>span &nbsp;•&nbsp; .task-group-summary | identical failures collapse into one group row that can expand (L2566)<br>identical failures collapse into one group row that can expand (L2567)<br>identical failures collapse into one group row that can expand (L2581)<br>identical failures collapse into one group row that can expand (L2583) | await expect(group.locator(".task-group-summary .cell-name strong")).toHaveText("9 条 · 刷新上传文件"); |
| `.task-identity-note` | .task-identity-note | task centre searches, sorts and cancels in bulk on the server (L2515) | await expect(page.locator(".task-identity-note")).toContainText("两行不会无法区分"); |
| `.task-pause-banner` | .task-pause-banner | task centre announces a paused queue and offers the symmetric resume (L2610)<br>task centre defers to the resource endpoint when a running row is a leftover (L2636) | const banner=page.locator(".task-pause-banner"); |
| `.task-row` | .task-row &nbsp;•&nbsp; .task-row.lane-transfer &nbsp;•&nbsp; .task-row.lane-download &nbsp;•&nbsp; .task-row.ended &nbsp;•&nbsp; .task-row.failed &nbsp;•&nbsp; .task-row .cell-target &nbsp;•&nbsp; .task-row.lane-ai &nbsp;•&nbsp; .task-row:not(.lane-scan) &nbsp;•&nbsp; .task-row .cell-name strong &nbsp;•&nbsp; .task-row .cell-name>span &nbsp;•&nbsp; .task-row input[type=checkbox] &nbsp;•&nbsp; .task-row:visible &nbsp;•&nbsp; .task-row:visible .cell-name strong &nbsp;•&nbsp; .task-row[data-job-id="job-zombie"] | task centre owns only ai and scan lanes and keeps every count honest (L1906)<br>task centre owns only ai and scan lanes and keeps every count honest (L1909)<br>task centre owns only ai and scan lanes and keeps every count honest (L1921)<br>task centre owns only ai and scan lanes and keeps every count honest (L1922)<br>task centre owns only ai and scan lanes and keeps every count honest (L1926)<br>task centre owns only ai and scan lanes and keeps every count honest (L1927)<br>task centre owns only ai and scan lanes and keeps every count honest (L1930)<br>task centre owns only ai and scan lanes and keeps every count honest (L1931)<br>task centre owns only ai and scan lanes and keeps every count honest (L1936)<br>task centre owns only ai and scan lanes and keeps every count honest (L1940)<br>task centre owns only ai and scan lanes and keeps every count honest (L1944)<br>task centre owns only ai and scan lanes and keeps every count honest (L1956)<br>task centre owns only ai and scan lanes and keeps every count honest (L1966)<br>task centre owns only ai and scan lanes and keeps every count honest (L1989)<br>task centre owns only ai and scan lanes and keeps every count honest (L2021)<br>task centre owns only ai and scan lanes and keeps every count honest (L2039)<br>writes a complete light and dark UI audit for desktop and mobile (L2289)<br>task centre searches, sorts and cancels in bulk on the server (L2509)<br>task centre searches, sorts and cancels in bulk on the server (L2511)<br>task centre searches, sorts and cancels in bulk on the server (L2512)<br>task centre searches, sorts and cancels in bulk on the server (L2530)<br>identical failures collapse into one group row that can expand (L2570)<br>identical failures collapse into one group row that can expand (L2571)<br>identical failures collapse into one group row that can expand (L2575)<br>identical failures collapse into one group row that can expand (L2576)<br>identical failures collapse into one group row that can expand (L2579)<br>task centre defers to the resource endpoint when a running row is a leftover (L2637) | await expect(page.locator(".task-row")).toHaveCount(3); |
| `.task-search` | .task-search input &nbsp;•&nbsp; .task-search | task centre searches, sorts and cancels in bulk on the server (L2520)<br>task centre searches, sorts and cancels in bulk on the server (L2521) | await page.locator(".task-search input").fill("城市"); |
| `.task-search-clear` | .task-search-clear | task centre searches, sorts and cancels in bulk on the server (L2527) | await page.locator(".task-search-clear").click(); |
| `.task-search-total` | .task-search-total | task centre searches, sorts and cancels in bulk on the server (L2524)<br>task centre searches, sorts and cancels in bulk on the server (L2526)<br>identical failures collapse into one group row that can expand (L2572) | await expect(page.locator(".task-search-total")).toContainText("命中 1 条"); |
| `.task-selection-bar` | .task-selection-bar | task centre searches, sorts and cancels in bulk on the server (L2531) | const bar=page.locator(".task-selection-bar"); |
| `.task-table` | .task-table svg | task centre owns only ai and scan lanes and keeps every count honest (L1976) | const iconSizes=await page.locator(".task-table svg").evaluateAll(nodes=>nodes.map(node=>{const box=node.getBoundingClientRect(... |
| `.thumb-badge` | .cell-thumb .thumb-badge | upload cards keep selection, status, content and actions in stable columns (L1508) | await expect(row.locator(".cell-thumb .thumb-badge")).toHaveText(/^(\d+(\.\d+)? (B\|KB\|MB\|GB)\|—)$/); |
| `.thumb-glyph` | .cell-thumb .thumb-glyph | upload completion stays on the current page and exposes WebDAV transfer stages (L1388) | await expect(stageRow.locator(".cell-thumb .thumb-glyph")).toHaveText("③"); |
| `.thumb-image` | .video-card .thumb-image &nbsp;•&nbsp; .home-collection-card .thumb-image &nbsp;•&nbsp; .thumb-image | gateway SSO recovers without a cookie and persists its scoped session header (L910)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1101)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1792) | const thumbnailUrl=await page.locator(".video-card .thumb-image").first().getAttribute("src"); |
| `.thumb-media` | .thumb-media | continue watching covers use gateway media auth and loading indicators stay centered (L1806)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1810) | await expect(card.locator(".thumb-media")).toHaveClass(/loaded/); |
| `.thumb-placeholder` | .thumb-placeholder | thumbnails expose loading, missing and error placeholders without broken images (L1721)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1795)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1807)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1811) | await expect(page.locator(".video-card").nth(0).locator(".thumb-placeholder")).toHaveCount(0); |
| `.toast-host` | .toast-host | collection default categories can be saved and propagated (L637)<br>mobile home pull gesture refreshes all visible dashboard resources (L758)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1370)<br>player deletion chooses source handling and requires a second confirmation (L1740)<br>upload centre batch mode can discard the selected records (L2713) | await expect(page.locator(".toast-host")).toContainText("默认分类已应用到 8 部影片"); |
| `.top-actions` | .top-actions>.appearance-toolbar &nbsp;•&nbsp; .top-actions | appearance shortcut controls theme and cover privacy on desktop and mobile (L1090)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1091)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1109) | await expect(page.locator(".top-actions>.appearance-toolbar")).toHaveCount(1); |
| `.topbar` | .topbar | <helper visualSnapshot> (L197)<br>mobile navigation keeps every page reachable (L373)<br>mobile navigation keeps every page reachable (L390)<br>mobile app hierarchy uses immersive secondary screens and system history (L416)<br>mobile app hierarchy uses immersive secondary screens and system history (L426)<br>mobile app hierarchy uses immersive secondary screens and system history (L435)<br>settings and icons stay usable at ${width}px (L491)<br>settings and icons stay usable at ${width}px (L493)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1020)<br>profile, collections, upload state and settings sections work on mobile (L1151)<br>profile, collections, upload state and settings sections work on mobile (L1167)<br>profile, collections, upload state and settings sections work on mobile (L1187)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2471) | topbar: rect(".topbar"), sidebar: rect(".sidebar"), content: rect(".content"), page: rect(".page"), |
| `.top-upload` | .top-upload .upload-status | upload batch metadata survives closing the dialog while chunks continue (L600)<br>multi-file upload keeps an independent optional title for every video (L1573)<br>desktop upload center opens the task list while the top action opens the picker (L1857) | await page.locator(".top-upload .upload-status").click(); |
| `.transfer-list` | .transfer-list | upload center paginates history while global state keeps resumable tasks (L1420)<br>upload center paginates history while global state keeps resumable tasks (L1421)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1454)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1463)<br>upload filters keep the list, summary and pagination on the same result set (L1551)<br>upload filters keep the list, summary and pagination on the same result set (L1556)<br>upload filters keep the list, summary and pagination on the same result set (L1557)<br>transfer center exposes upload and system aria2 download flows (L1755) | await expect(page.locator(".transfer-list")).toContainText("历史任务 10"); |
| `.transfer-pagination` | .transfer-pagination &nbsp;•&nbsp; .transfer-pagination button | upload center paginates history while global state keeps resumable tasks (L1415)<br>upload center paginates history while global state keeps resumable tasks (L1417)<br>upload center paginates history while global state keeps resumable tasks (L1418)<br>upload center paginates history while global state keeps resumable tasks (L1433)<br>upload filters keep the list, summary and pagination on the same result set (L1560) | await expect(page.locator(".transfer-pagination")).toContainText("第 1 / 3 页"); |
| `.transfer-row` | .transfer-row &nbsp;•&nbsp; .transfer-row .cell-size &nbsp;•&nbsp; .transfer-row input[type=checkbox] | upload completion stays on the current page and exposes WebDAV transfer stages (L1387)<br>upload center paginates history while global state keeps resumable tasks (L1411)<br>upload center paginates history while global state keeps resumable tasks (L1419)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1452)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1455)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1459)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1461)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1462)<br>upload cards keep selection, status, content and actions in stable columns (L1495)<br>upload cards keep selection, status, content and actions in stable columns (L1499)<br>upload cards keep selection, status, content and actions in stable columns (L1503)<br>upload cards keep selection, status, content and actions in stable columns (L1506)<br>upload cards keep selection, status, content and actions in stable columns (L1527)<br>upload filters keep the list, summary and pagination on the same result set (L1555)<br>form controls are self-drawn and icons stay on the UI scale (L2358)<br>upload centre batch mode can discard the selected records (L2708) | const stageRow=page.locator(".transfer-row").first(); |
| `.transfer-summary` | .transfer-summary | upload center paginates history while global state keeps resumable tasks (L1413)<br>upload center paginates history while global state keeps resumable tasks (L1414)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1456)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1457)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1458)<br>upload filters keep the list, summary and pagination on the same result set (L1558)<br>upload filters keep the list, summary and pagination on the same result set (L1559) | await expect(page.locator(".transfer-summary")).toContainText("进行中 1"); |
| `.transfer-table` | .transfer-table | form controls are self-drawn and icons stay on the UI scale (L2357) | await expect(page.locator(".transfer-table")).toBeVisible(); |
| `.transfer-tabs` | .transfer-tabs | upload center paginates history while global state keeps resumable tasks (L1412)<br>transfer center exposes upload and system aria2 download flows (L1754) | await expect(page.locator(".transfer-tabs")).toContainText("上传记录 1"); |
| `.upload-purge-open` | .upload-purge-open | upload centre previews its cleanup and deletes exactly what it announced (L2665) | const openButton=page.locator(".upload-purge-open"); |
| `.upload-selection-bar` | .upload-selection-bar | upload centre batch mode can discard the selected records (L2709) | const bar=page.locator(".upload-selection-bar"); |
| `.upload-status` | .sidebar nav > .upload-status &nbsp;•&nbsp; .top-upload .upload-status &nbsp;•&nbsp; .sidebar nav > .upload-status b &nbsp;•&nbsp; .sidebar nav > .upload-status .upload-status-subject | upload picker appends and removes multiple files (L558)<br>upload batch metadata survives closing the dialog while chunks continue (L600)<br>profile, collections, upload state and settings sections work on mobile (L1142)<br>profile, collections, upload state and settings sections work on mobile (L1143)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1367)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1381)<br>upload center paginates history while global state keeps resumable tasks (L1409)<br>upload center paginates history while global state keeps resumable tasks (L1410)<br>mobile upload records clean noisy names, expose status hierarchy and stay contained (L1450)<br>upload cards keep selection, status, content and actions in stable columns (L1490)<br>upload filters keep the list, summary and pagination on the same result set (L1550)<br>multi-file upload keeps an independent optional title for every video (L1573)<br>transfer center exposes upload and system aria2 download flows (L1749)<br>transfer center exposes upload and system aria2 download flows (L1750)<br>transfer center exposes upload and system aria2 download flows (L1751)<br>transfer center exposes upload and system aria2 download flows (L1752)<br>desktop upload center opens the task list while the top action opens the picker (L1854)<br>desktop upload center opens the task list while the top action opens the picker (L1857)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2308)<br>form controls are self-drawn and icons stay on the UI scale (L2356)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2451)<br>upload centre previews its cleanup and deletes exactly what it announced (L2662)<br>upload centre batch mode can discard the selected records (L2707) | await page.locator(".sidebar nav > .upload-status").click(); |
| `.upload-status-subject` | .sidebar nav > .upload-status .upload-status-subject &nbsp;•&nbsp; .upload-status-subject | transfer center exposes upload and system aria2 download flows (L1750)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2313) | await expect(page.locator(".sidebar nav > .upload-status .upload-status-subject")).toHaveText("上传中"); |
| `.upload-tag-groups` | .upload-tag-groups | upload batch metadata survives closing the dialog while chunks continue (L602) | await page.locator(".upload-tag-groups").getByRole("button",{name:"浴室"}).click(); |
| `.upload-task-filters` | .upload-task-filters select | upload filters keep the list, summary and pagination on the same result set (L1553)<br>upload filters keep the list, summary and pagination on the same result set (L1554) | await expect(page.locator(".upload-task-filters select").first().locator("option")).toHaveText(["全部任务","上传中","上传失败","上传完成","已取消... |
| `.video-card` | .video-card &nbsp;•&nbsp; .home-focused-browser .video-card &nbsp;•&nbsp; .home-rail-track .video-card &nbsp;•&nbsp; .video-card .thumb-image &nbsp;•&nbsp; .video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button &nbsp;•&nbsp; .video-card img[src] &nbsp;•&nbsp; .profile-videos .video-card | <helper openAuditPage> (L229)<br>desktop home and tag management visual contract (L251)<br>desktop home and tag management visual contract (L259)<br>desktop home and tag management visual contract (L264)<br>home shelves open bounded browse views and preserve browser navigation (L320)<br>home shelves open bounded browse views and preserve browser navigation (L323)<br>home shelves open bounded browse views and preserve browser navigation (L325)<br>video covers summarize classification tags without crowding mobile cards (L354)<br>video covers summarize classification tags without crowding mobile cards (L359)<br>mobile navigation keeps every page reachable (L372)<br>mobile app hierarchy uses immersive secondary screens and system history (L433)<br>mobile home syncs its column layout and keeps actions in video details (L450)<br>mobile home syncs its column layout and keeps actions in video details (L470)<br>mobile home syncs its column layout and keeps actions in video details (L477)<br>player time markers stay inside the player and support complete editing (L680)<br>gateway SSO recovers without a cookie and persists its scoped session header (L910)<br>gateway SSO recovers without a cookie and persists its scoped session header (L926)<br>mobile controls meet touch sizing and video cards support keyboard activation (L974)<br>gateway subpath prefixes API and media URLs without adding fnOS close actions (L1045)<br>desktop primary text does not regress to undersized labels (L1700)<br>thumbnails expose loading, missing and error placeholders without broken images (L1718)<br>thumbnails expose loading, missing and error placeholders without broken images (L1719)<br>thumbnails expose loading, missing and error placeholders without broken images (L1720)<br>thumbnails expose loading, missing and error placeholders without broken images (L1721)<br>thumbnails expose loading, missing and error placeholders without broken images (L1722)<br>player deletion chooses source handling and requires a second confirmation (L1729)<br>player attempts compatible HLS only once after native playback fails (L1841)<br>profile collections support multi-select cleanup without deleting videos (L2062)<br>profile collections support multi-select cleanup without deleting videos (L2064)<br>custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2085)<br>mobile player contains long curated titles and control intrinsic widths (L2126)<br>player can create a collection and add the current video (L2151)<br>mobile touch taps reach player controls instead of the gesture surface (L2176)<br>writes a complete light and dark UI audit for desktop and mobile (L2282) | }else if(destination==="player")await page.locator(".video-card").first().click(); |
| `.video-cover-tags` | .video-cover-tags | video covers summarize classification tags without crowding mobile cards (L355)<br>video covers summarize classification tags without crowding mobile cards (L359)<br>video covers summarize classification tags without crowding mobile cards (L360) | const badges=first.locator(".video-cover-tags"); |
| `.video-grid` | .video-grid,.home-rail-track | <helper visualSnapshot> (L198) | videoGrid: rect(".video-grid,.home-rail-track"), tagGroups: rect(".tag-groups"), mobileMore: rect(".mobile-more-menu"), |
| `.video-info` | .video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row button,.sidebar nav button | desktop primary text does not regress to undersized labels (L1700) | const undersized=await page.locator(".video-card .video-info h3,.video-card .video-info p,.video-card .duration,.chip-row butto... |
| `.video-marker-panel` | .video-marker-panel | player time markers stay inside the player and support complete editing (L683) | await expect(page.locator(".video-marker-panel")).toHaveCount(0); |
| `.video-thumb` | .video-thumb | video covers summarize classification tags without crowding mobile cards (L360) | const contained=await first.locator(".video-thumb").evaluate(thumb=>{const cover=thumb.getBoundingClientRect();const tags=thumb... |
| `.warn` | .storage-notice.warn | settings storage reconciles categories and reports what cleanup actually freed (L2759) | const notice=page.locator(".storage-notice.warn").last(); |
| `.webdav-server-panel` | .webdav-server-panel | WebDAV settings expose the write target and save without storing credentials (L716)<br>WebDAV address stays on the native port when the page uses the gateway (L738) | const panel=page.locator(".webdav-server-panel"); |

### 1.4 Attribute selectors, pseudo-classes and bare-tag selectors

Attribute selectors present in the suite. **There is no `[href=…]` selector** — download links are reached via
`a.action` and then read with `getAttribute("href")` (see §1.6). There is **no XPath anywhere** in the suite.

| attribute selector / pseudo / bare tag | selector literal(s) | test(s) (line) | source line |
|---|---|---|---|
| `[accept="image/*"]` | input[type="file"][accept="image/*"] | search supports five recognition types, timed subtitle excerpts and image filter correction (L1690) | await page.locator('input[type="file"][accept="image/*"]').setInputFiles({name:"scene.png",mimeType:"image/png",buffer:Buffer.f... |
| `[data-dry-run-count]` | [data-dry-run-count] | upload centre previews its cleanup and deletes exactly what it announced (L2675)<br>upload centre previews its cleanup and deletes exactly what it announced (L2677) | await expect(dialog.locator("[data-dry-run-count]")).toHaveAttribute("data-dry-run-count","4"); |
| `[data-job-id="job-zombie"]` | .task-row[data-job-id="job-zombie"] | task centre defers to the resource endpoint when a running row is a leftover (L2637) | const row=page.locator('.task-row[data-job-id="job-zombie"]'); |
| `[role="tab"]` | [role="tab"] | task centre owns only ai and scan lanes and keeps every count honest (L1918) | const tablists=await page.locator('[role="tablist"]').evaluateAll(lists=>lists.map(list=>({label:list.getAttribute("aria-label"... |
| `[role="tablist"]` | [role="tablist"] | task centre owns only ai and scan lanes and keeps every count honest (L1918) | const tablists=await page.locator('[role="tablist"]').evaluateAll(lists=>lists.map(list=>({label:list.getAttribute("aria-label"... |
| `[role=button]` | button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible | mobile controls meet touch sizing and video cards support keyboard activation (L970) | const undersized=await page.locator("button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible").evaluateAll(... |
| `[role=tablist]` | .job-lane-filters[role=tablist]>button &nbsp;•&nbsp; .job-status-filters[role=tablist]>button | task centre owns only ai and scan lanes and keeps every count honest (L1913)<br>task centre owns only ai and scan lanes and keeps every count honest (L1915) | await expect(page.locator(".job-lane-filters[role=tablist]>button")).toHaveCount(3); |
| `[src]` | .video-card img[src] | thumbnails expose loading, missing and error placeholders without broken images (L1722) | await expect(page.locator(".video-card img[src]")).toHaveCount(2); |
| `[type="file"]` | .backup-file-picker input[type="file"] &nbsp;•&nbsp; input[type="file"][accept="image/*"] | backup download and restore stay usable on desktop and mobile (L782)<br>backup restore shows a short authentication error without retaining the password (L807)<br>search supports five recognition types, timed subtitle excerpts and image filter correction (L1690) | await page.locator('.backup-file-picker input[type="file"]').setInputFiles({ |
| `[type=checkbox]` | .transfer-row input[type=checkbox] &nbsp;•&nbsp; input[type=checkbox] &nbsp;•&nbsp; .task-row input[type=checkbox] | upload cards keep selection, status, content and actions in stable columns (L1527)<br>form controls are self-drawn and icons stay on the UI scale (L2358)<br>form controls are self-drawn and icons stay on the UI scale (L2378)<br>task centre searches, sorts and cancels in bulk on the server (L2530)<br>upload centre batch mode can discard the selected records (L2708) | const checkbox=await page.locator(".transfer-row input[type=checkbox]").first().evaluate(element=>({ |
| `[type=file]` | .global-search>input:not([type=file]) &nbsp;•&nbsp; .drop-zone input[type=file] &nbsp;•&nbsp; .global-search input:not([type=file]) | search focus and mobile filters remain contained (L281)<br>upload picker appends and removes multiple files (L559)<br>upload batch metadata survives closing the dialog while chunks continue (L603)<br>source, search and recommendation cards support keyboard activation (L994)<br>source, search and recommendation cards support keyboard activation (L995)<br>upload completion stays on the current page and exposes WebDAV transfer stages (L1368)<br>upload center paginates history while global state keeps resumable tasks (L1426)<br>multi-file upload keeps an independent optional title for every video (L1574) | const globalInput=page.locator(".global-search>input:not([type=file])"); |
| `bare: article` | article | player time markers stay inside the player and support complete editing (L692)<br>player time markers stay inside the player and support complete editing (L693)<br>player time markers stay inside the player and support complete editing (L701) | await expect(markerPanel.locator("article")).toHaveCount(2); |
| `bare: b` | b | failed upload status is accessible, capped at 99+ and respects reduced motion (L2310)<br>task centre sidebar badge names its own subject and stays separate from upload failures (L2453) | await expect(status.locator("b")).toHaveText("99+"); |
| `bare: body` | body | mobile bottom bar has five destinations and more supports every close method (L843) | await expect(page.locator("body")).toHaveClass(/sheet-open/); |
| `bare: html` | html | search focus and mobile filters remain contained (L300)<br>appearance follows the system and allows an explicit override (L1063)<br>appearance follows the system and allows an explicit override (L1071)<br>appearance follows the system and allows an explicit override (L1073)<br>appearance follows the system and allows an explicit override (L1075)<br>appearance follows the system and allows an explicit override (L1077)<br>appearance shortcut controls theme and cover privacy on desktop and mobile (L1103) | await expect(page.locator("html")).toHaveJSProperty("scrollWidth",390); |
| `bare: option` | option | upload filters keep the list, summary and pagination on the same result set (L1553) | await expect(page.locator(".upload-task-filters select").first().locator("option")).toHaveText(["全部任务","上传中","上传失败","上传完成","已取消... |
| `bare: small` | small | continue watching covers use gateway media auth and loading indicators stay centered (L1800) | vertical:Math.abs((icon.top+element.querySelector("small")!.getBoundingClientRect().bottom)/2-(box.top+box.height/2)), |
| `bare: summary` | summary | identical failures collapse into one group row that can expand (L2573)<br>identical failures collapse into one group row that can expand (L2577) | await group.locator("summary").click(); |
| `bare: svg` | svg | settings and icons stay usable at ${width}px (L504)<br>mobile more closes on browser back and keeps each item centered (L536)<br>mobile bottom bar has five destinations and more supports every close method (L831)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1797)<br>continue watching covers use gateway media auth and loading indicators stay centered (L1821)<br>failed upload status is accessible, capped at 99+ and respects reduced motion (L2324) | const icon = button.querySelector<SVGElement>("svg"); |
| `bare: video` | video | player time markers stay inside the player and support complete editing (L681)<br>gateway SSO recovers without a cookie and persists its scoped session header (L928)<br>player attempts compatible HLS only once after native playback fails (L1843)<br>player attempts compatible HLS only once after native playback fails (L1844)<br>custom player exposes Quark-style controls, keyboard seeking and touch fast play (L2086)<br>player can create a collection and add the current video (L2152)<br>mobile touch taps reach player controls instead of the gesture surface (L2177)<br>mobile touch taps reach player controls instead of the gesture surface (L2182)<br>mobile touch taps reach player controls instead of the gesture surface (L2196)<br>mobile touch taps reach player controls instead of the gesture surface (L2201)<br>mobile touch taps reach player controls instead of the gesture surface (L2202)<br>mobile touch taps reach player controls instead of the gesture surface (L2206)<br>mobile touch taps reach player controls instead of the gesture surface (L2207)<br>mobile touch taps reach player controls instead of the gesture surface (L2211) | const video=page.locator("video"); |
| `pseudo :not(.hidden)` | .panel:not(.hidden) | appearance follows the system and allows an explicit override (L1078) | const palette=await page.evaluate(()=>({background:getComputedStyle(document.body).backgroundColor,surface:getComputedStyle(doc... |
| `pseudo :not(.lane-scan)` | .task-row:not(.lane-scan) | task centre owns only ai and scan lanes and keeps every count honest (L2021) | await expect(page.locator(".task-row:not(.lane-scan)")).toHaveCount(0); |
| `pseudo :not([type=file])` | .global-search>input:not([type=file]) &nbsp;•&nbsp; .global-search input:not([type=file]) | search focus and mobile filters remain contained (L281)<br>source, search and recommendation cards support keyboard activation (L994)<br>source, search and recommendation cards support keyboard activation (L995) | const globalInput=page.locator(".global-search>input:not([type=file])"); |
| `pseudo :scope` | :scope > span &nbsp;•&nbsp; :scope > b &nbsp;•&nbsp; :scope > button | video covers summarize classification tags without crowding mobile cards (L356)<br>video covers summarize classification tags without crowding mobile cards (L357)<br>mobile navigation keeps every page reachable (L392) | await expect(badges.locator(":scope > span")).toHaveCount(2); |
| `pseudo :visible` | .sidebar nav > button:visible &nbsp;•&nbsp; button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible &nbsp;•&nbsp; .row-head-line>*:visible &nbsp;•&nbsp; .task-row:visible &nbsp;•&nbsp; .task-row:visible .cell-name strong | mobile bottom bar has five destinations and more supports every close method (L823)<br>mobile controls meet touch sizing and video cards support keyboard activation (L970)<br>upload cards keep selection, status, content and actions in stable columns (L1493)<br>task centre owns only ai and scan lanes and keeps every count honest (L1935)<br>identical failures collapse into one group row that can expand (L2570)<br>identical failures collapse into one group row that can expand (L2571)<br>identical failures collapse into one group row that can expand (L2575)<br>identical failures collapse into one group row that can expand (L2579) | const visibleBottom = page.locator(".sidebar nav > button:visible"); |

### 1.5 Raw `locator("…")` CSS

All raw locators are CSS; the complete set is already enumerated in §1.3 (classes + combinators), §1.4
(attribute/pseudo/bare-tag) and below. The **compound / non-class-only raw literals** that carry structure are:

| raw literal | test(s) (line) | asserts |
|---|---|---|
| `.sidebar nav > .nav-item-9` | `<helper openSettings>` (L212), `mobile home syncs its column layout…` (L495), `settings storage reconciles…` (L2739), `settings renders its shell…` (L2810) | the settings nav entry is **`nav-item-9` and a direct child of `.sidebar nav`**; `openSettings` uses `{force:true}` and the comment at L211 warns that the sidebar footer also has a shortcut with `nav-item-9`, so the selector must stay anchored to `.sidebar nav >` |
| `.sidebar nav > .upload-status` | 16 occurrences, e.g. `upload picker…` (L558), `profile, collections…` (L1143), `transfer center…` (L1752) | uploads entry is a direct child of `.sidebar nav` with class `upload-status`; clicking it opens the **upload centre** (heading `上传中心`) while `.top-upload .upload-status` opens the **picker** (heading `上传到私有媒体库`) |
| `.sidebar nav > button:visible` | `mobile bottom bar has five destinations…` (L823) | exactly 5 visible direct `<button>` children of `.sidebar nav` on mobile |
| `.sidebar nav > .nav-item-6` / `.nav-item-3` / `.nav-item-4` | `task centre sidebar badge…` (L2454), `identical failures collapse…` (L2562), `task centre defers…` (L2635) / `<helper openAuditPage>` (L236) / `<helper openAuditPage>` (L236) | see §2.2 nav ordering |
| `.mobile-more-grid>.mobile-more-item` | `mobile bottom bar has five destinations…` (L854), `gateway SSO recovers…` (L923) | sheet items are direct children of `.mobile-more-grid` |
| `.mobile-more-menu.closing` | `<helper visualSnapshot>` (L175) | no sheet left in a `closing` state before any visual snapshot |
| `.row-head-line>*:visible` | `upload cards keep selection…` (L1493), `task centre owns only ai and scan lanes…` (L1935) | the visible header cells `toHaveText` a literal array (see §2.6) |
| `.task-row:visible` / `.task-row:not(.lane-scan)` / `.task-row.ended` / `.task-row.failed` / `.task-row.lane-ai` / `.task-row.lane-transfer` / `.task-row.lane-download` | `identical failures collapse…` (L2570/2575/2579), `task centre owns only ai and scan lanes…` (L2021/1926/1930/1927/1931/1966/1921/1922) | row state is expressed as **classes on the row**, and lane as `lane-<lane>` |
| `.task-row[data-job-id="job-zombie"]` | `task centre defers to the resource endpoint…` (L2637) | every task row must expose `data-job-id` = the job id |
| `[data-dry-run-count]` + `data-dry-run-count="4"` | `upload centre previews its cleanup…` (L2675, L2677) | the purge dialog exposes the dry-run count as a **data attribute whose value is the number**, and the confirm button label embeds the same number: `/^删除 4 条$/` |
| `body > .mobile-more-backdrop` | `mobile bottom bar has five destinations…` (L869) | the sheet backdrop must be a **direct child of `<body>`**, not nested in the shell |
| `input[type="file"][accept="image/*"]` | `search supports five recognition types…` (L1690) | the mobile search image-upload input |
| `.backup-file-picker input[type="file"]` | `backup download and restore…` (L782), `backup restore shows a short authentication error…` (L807) | restore file input |
| `.drop-zone input[type=file]` | 5× (`upload picker…` L559, `upload batch metadata…` L603, `upload completion…` L1368, `upload center paginates…` L1426, `multi-file upload…` L1574) | the upload picker's file input lives under `.drop-zone` |
| `.global-search>input:not([type=file])` and `.global-search input:not([type=file])` | `search focus…` (L281), `source, search and recommendation cards…` (L994, L995) | the desktop global search input is the direct child `input` of `.global-search`, and must **not** be `type=file` |
| `.filter-row select` | `search focus…` (L298) | mobile filter selects — see §4 |
| `.upload-task-filters select` | `upload filters keep the list…` (L1553, L1554) | upload-centre status filter; its `<option>` list must be exactly `["全部任务","上传中","上传失败","上传完成","已取消"]` |
| `.profile-page>.segment-nav` | `writes a complete light and dark UI audit…` (L2276, L2280) | profile tab strip is a **direct child** of `.profile-page` |
| `b.count` | `task centre owns only ai and scan lanes…` (L1983) | each status segment's badge is a `<b class="count">` |
| `.player-title h1` | `source, search and recommendation cards…` (L1000, L1007), `mobile player contains long curated titles…` (L2127) | the player title is an `h1` inside `.player-title` |
| `.player-actions a.action` | `gateway subpath prefixes…` (L1046, L1047) | the download control is an `<a class="action">` inside `.player-actions` |
| `a.action` (alone) | `gateway SSO recovers…` (L929) | the download link is `<a class="action">` filtered by `hasText:"下载"` |
| `.video-card img[src]` | `thumbnails expose loading, missing and error placeholders…` (L1722) | exactly 2 `<img src>` inside video cards |
| `button:visible,[role=button]:visible,a.action:visible,a.icon-button:visible` | `mobile controls meet touch sizing…` (L970) | every visible button-ish element on the home screen ≥ 43.5×43.5 px |
| `article` (scoped to `.player-marker-drawer`) | `player time markers stay inside the player…` (L692, L693, L701) | marker panel rows are `<article>` elements |
| `summary` (scoped to `.task-group`) | `identical failures collapse…` (L2573, L2577) | grouped task rows use a native `<details>/<summary>` disclosure and set/unset the `open` attribute |
| `.panel:not(.hidden)` | `appearance follows the system…` (L1078) | the first non-`.hidden` panel is used for the dark palette probe — the class `hidden` is a live contract |
| `.sr-only` | `failed upload status…` (L2319) | screen-reader-only text must be tagged `.sr-only` so the test can strip it to compute *visible* text |
| `.eyebrow` + `h1` inside `.page` | `no page renders its eyebrow twice…` (L2419–L2422) | see §2.5 |
| `.task-filters` (via `` `${scope} svg` ``) | `form controls are self-drawn…` (L2381) | SVG icon-size assertions apply to `.transfer-table`, `.sidebar nav`, `.task-filters` |
| `:scope > span` / `:scope > b` / `:scope > button` | `video covers summarize…` (L356, L357), `mobile navigation keeps every page reachable` (L392) | `.video-cover-tags` must have exactly 2 **direct** `<span>` children plus one `<b>` `+1`; `.tag-list article` must have 3 **direct** `<button>` children |
| `video` (14×) | player tests | the player's media element must remain a bare `<video>` |
| `html` (7×) | theme and overflow assertions | `data-theme`, `scrollWidth`, `--imagefind-visual-height` live on `<html>` |
| `body` (3×) | `mobile bottom bar…` (L843, L869), `recycle bin…` (L1617/1631 via JS) | `body` gets class `sheet-open`; `document.body.style.overflow` must be `"hidden"` while a modal dialog is open and `""` after closing |

### 1.6 Attribute contracts (`toHaveAttribute` / `getAttribute`)

| element | attribute | expected value | test (line) |
|---|---|---|---|
| video card (`.video-card`) | `aria-label` | `/分类 卧室、浴室、需要截断的超长分类名称/` | `video covers summarize classification tags…` (L358) |
| tag rule button | `aria-pressed` | `"true"` (卧室 preselected) | `collection default categories can be saved…` (L633) |
| bottom-bar profile button | `aria-current` | `"page"` | `mobile bottom bar has five destinations…` (L836) |
| search result / recommendation card | `tabindex` | `"0"` | `source, search and recommendation cards…` (L997, L1003) |
| `.player-actions a.action` | `href` | `"/app/imagefind/api/v1/videos/video-0/download?media_token=gateway-media-token"` exactly, and must **not** match `/gateway-session-token/` | `gateway subpath prefixes…` (L1046, L1047) |
| `html` | `data-theme` | `"dark"` / `"light"` | `appearance follows the system…` (L1063, L1071, L1073, L1075, L1077), `appearance shortcut…` (L1103) |
| switches | `aria-checked` | `"true"` / `"false"` | `appearance follows the system…` (L1067), `profile, collections…` (L1159, L1160, L1162, L1195, L1197), `settings exposes domestic pip source…` (L1286, L1289) |
| upload-status button | `aria-label` | `/传输到目标库 45%/` | `upload completion stays on the current page…` (L1382) |
| recognition buttons | `aria-pressed` | `"true"` / `"false"` | `search supports five recognition types…` (L1691, L1692) |
| upload-status button | `aria-label` | `/movie\.mp4 · 后台下载 36%/` | `transfer center exposes upload and system aria2 download flows` (L1749) |
| profile continue cover `<img>` | `loading` | `"eager"` | `continue watching covers use gateway media auth…` (L1793) |
| profile continue cover `<img>` | `src` | `/\/app\/imagefind\/api\/v1\/frames\/continue-frame\/thumbnail\?media_token=gateway-media-token/` | same (L1794) |
| `.custom-player` | `data-playback-source` | `"compatible"` | `player attempts compatible HLS only once…` (L1847) |
| `.player-play` | `aria-label` | `"暂停"` | `custom player exposes Quark-style controls…` (L2100), `mobile touch taps reach player controls…` (L2179) |
| upload-status button | `aria-label` | `/上传失败 105 条/` **and** `/上传中心/` | `failed upload status is accessible…` (L2314, L2315) |
| upload-status button | `aria-label` | `/上传失败 5 条/` | `task centre sidebar badge names its own subject…` (L2452) |
| `.nav-count-badge` | `aria-label` and `title` | `"后台任务失败 68 条"` **exactly** (string equality, not regex) | same (L2456, L2457) |
| `.sidebar nav > .nav-item-6` | `aria-label` | `/后台任务失败 68 条/` | same (L2458) |
| `.task-group` | `open` | absent, then `""` after clicking `summary` | `identical failures collapse…` (L2568, L2574, L2578) |
| `.task-pause-banner` | `data-queue-paused` | `"true"` | `task centre announces a paused queue…` (L2612) |
| purge dialog `[data-dry-run-count]` | `data-dry-run-count` | `"4"` | `upload centre previews its cleanup…` (L2675) |
| `video` | `poster` | contains `media_token=gateway-media-token`, must not contain `gateway-session-token` | `gateway SSO recovers…` (L928, L930, L932) |
| `<img>` in `.video-card .thumb-image` | `src` | contains `/app/imagefind/api/v1/frames/frame-0/thumbnail?media_token=gateway-media-token`; must not contain `gateway-session-token` | same (L910–L912) |
| `input[type=checkbox]` | `aria-label` | `/选择/` (upload rows, L1536), exactly `"选择 guard"` (L2364) | `upload cards keep selection…`, `form controls are self-drawn…` |
| `[role=tab]` | `aria-selected` / `tabindex` | exactly one `"true"` and exactly one `"0"` per tablist | `task centre owns only ai and scan lanes…` (L1918) |
| `[role=tablist]` | `aria-label` | exactly `["任务通道","任务状态"]` in document order | same (L1918, L1919) |

### 1.7 `toHaveClass` regex contracts

| class regex | element | test (line) |
|---|---|---|
| `/columns-1/` | `.home-focused-browser .home-video-grid` / `.home-rail-track` | `desktop home and tag management…` (L263), `mobile home syncs its column layout…` (L469, L475) |
| `/columns-2/` | same | `desktop home and tag management…` (L267), `mobile home syncs its column layout…` (L449, L464) |
| `/ready/` | `.pull-refresh` | `mobile home pull gesture refreshes…` (L755) |
| `/sheet-open/` | `body` | `mobile bottom bar has five destinations…` (L843) |
| `/sheet-locked/` | `.content` | `mobile bottom bar has five destinations…` (L844, L876), `gateway subpath prefixes…` (L1036) |
| `/active/` | source card button | `source, search and recommendation cards…` (L991) |
| `/access-gateway/` | `.app-shell` | `gateway subpath prefixes…` (L1018) |
| `/covers-masked/` | `.app-shell` | `appearance shortcut…` (L1100) |
| `/secondary/` | `安装或修复缺失组件` button | `settings installs each AI model independently…` (L1241) |
| `/loaded/` | `.profile-continue-grid .continue-card .thumb-media` | `continue watching covers…` (L1806, L1810) |
| `/controls-hidden/`, `/controls-visible/` | `.custom-player` | `mobile touch taps reach player controls…` (L2187, L2191, L2193, L2195, L2217, L2225) |
| `/failed/` | `.sidebar nav > .upload-status` | `failed upload status…` (L2309) |
| `/unreconciled/` (negative: `not.toHaveClass`) | `.storage-panel-v2 .storage-reconcile` | `settings storage reconciles categories…` (L2745) |

---

## 2. Structural / navigation contracts

### 2.1 Shell elements (must exist exactly once, at these class names)

| element | class | contract | evidence |
|---|---|---|---|
| root shell | `.app-shell` | carries `access-gateway` in gateway mode and `covers-masked` when covers are masked; `getComputedStyle(shell).overflow === "hidden"` | L1018, L1020–L1025, L1100 |
| top bar | `.topbar` | `position` must be `sticky` **or** `fixed`; `getBoundingClientRect().top === 0`; its rect is snapshotted in every visual snapshot | L2471–L2474, L1028, L197 |
| sidebar / mobile bar host | `.sidebar` | contains `nav`; `nav` is the direct parent of the nav entries; its z-index must be **below** `.mobile-more-menu` | L212, L823, L848–L853 |
| scroll container | `.content` | `getComputedStyle(content).overflowY === "auto"`; the whole app scrolls here, **not** the window | L1021, L1026, L1033, L2342 |
| page wrapper | `.page` | at least one, containing `.eyebrow` and `h1`; its `{x,width}` must not change while the mobile sheet opens/closes | L2416–L2422, L841, L878 |
| grid | `.video-grid` (fallback `.home-rail-track`) | rect snapshotted | L198 |
| tags | `.tag-groups` | rect snapshotted | L198 |
| sheet | `.mobile-more-menu` | rect snapshotted (null when closed) | L198 |
| failure summary | `.failure-summary` | must **not** be `position: sticky`; lives inside `.content` and is clickable without interception | L2472, L2475, L2480–L2482 |

Global window-level contracts:
* `window.scrollY === 0` while `.content` is scrolled (L1033) — the page body must not scroll.
* `document.documentElement.scrollHeight <= innerHeight + 1` in gateway mode (L1029).
* CSS custom properties on `<html>`: `--imagefind-safe-top` = `"0px"` (L1024); `--imagefind-visual-height` parses to `> 800` at a 844-high viewport (L1030) and `> 690` at a 700-high viewport (L1041).
* `document.documentElement.dataset.imagefindAccess === "gateway"` (L1023).

### 2.2 Desktop sidebar nav ordering (`.sidebar nav > …`)

| position | selector | destination | heading asserted |
|---|---|---|---|
| 1 | `.nav-item-1` | home | `最近新增` (implied by navigating away and back, L1808) |
| 2 | `.nav-item-2` | search | `搜索你的媒体库` (L993 → L994 `.global-search` present) |
| 3 | `.nav-item-3` | 资料库 / library (source cards) | `媒体资料库` (L987, `<helper openAuditPage>` L236) |
| 4 | `.nav-item-4` | 合集 / collections | `合集` (L627, `<helper openAuditPage>` L236) |
| 5 | *(not referenced)* | — | the uploads destination is carried by `.upload-status`, which is a sibling in the same `nav` |
| — | `.upload-status` | 上传中心 / upload centre | `上传中心` (L558, L1143, L1854 …) |
| 6 | `.nav-item-6` | 任务中心 / task centre | `任务中心` (L1899, L2507, L2609, L2783) |
| 7 | `.nav-item-7` | 分类与标签 / tags & categories | `分类与标签` (`<helper openAuditPage>` L236) |
| 8 | `.nav-item-8` | 演员与人物 / actors & people | `演员与人物` (`<helper openAuditPage>` L236) |
| 9 | `.nav-item-9` | 设置 / settings | `设置` (`<helper openSettings>` L212) |

Also inside `.sidebar nav`:
* `.upload-status b` is the numeric badge: `"1"` (L1142, L1409, L1751), `"5"` (L2453), `"99+"` when ≥100 (L2310).
* `.upload-status .upload-status-subject` visible label: `"上传中"` (L1750), `"上传失败"` (L2313).
* `.upload-status` carries class `failed` when any upload failed (L2309) and an `aria-label` that names its own
  subject: `/上传失败 105 条/` + `/上传中心/` (L2314, L2315), `/上传失败 5 条/` (L2452).
* `.nav-item-6 .nav-count-badge` badge: text `"68"`, `aria-label`/`title` exactly `"后台任务失败 68 条"`,
  and the parent nav button's `aria-label` matches the same string (L2455–L2458).
* **Cardinality guard:** `.sidebar nav` must not print a number belonging to the other badge
  (`uploadBadge.textContent()` must not contain `68`; `taskNav.textContent()` must not contain `5`, L2463–L2464).
* The sidebar footer contains a settings shortcut that **also** carries `nav-item-9` (comment L211) — tests
  therefore always anchor with `.sidebar nav > .nav-item-9`, never bare `.nav-item-9`.

### 2.3 Top bar composition and actions

| contract | detail | evidence |
|---|---|---|
| `.top-actions` children, in order | `["top-upload","top-menu-wrap appearance-toolbar","top-menu-wrap","top-menu-wrap"]` — read with `[...actions.children].map(e=>e.className)` and compared to that **exact string array** | L1091–L1092 |
| `.top-actions>.appearance-toolbar` | exactly 1 | L1090 |
| mobile `.top-actions` | `querySelectorAll(".appearance-trigger,.notification-button,.avatar")` yields exactly 3 elements with non-zero box, sorted left-to-right by centre | L1109–L1111 |
| appearance trigger | button whose accessible name matches `/外观与隐私：/` | L1088 |
| desktop upload action | `.top-upload .upload-status` opens the **picker** (heading `上传到私有媒体库`), *not* the upload centre | L1857–L1858, L600, L1573 |
| account menu | `.avatar` click opens `.account-popover` containing a button named `个人中心` | L228, L1054–L1055 |
| mobile profile | `.mobile-profile-button` is visible on mobile (390) and opens the profile page | L374, L1149, L1788, L1809, L2054 |
| notification | `.notification-button` exists among `.top-actions` on mobile | L1109 |

### 2.4 Mobile bottom bar — **five destinations** (this is the shell the redesign replaces)

| contract | detail | evidence |
|---|---|---|
| host | the five destinations are `<button>`s that are **direct children of `.sidebar nav`**, visible at ≤720 px | L823 |
| count | `visibleBottom` must have **exactly 5** | L825 |
| order and labels | `[0]` contains `首页`, `[1]` contains `搜索`, `[2]` contains `上传中心`, `[3]` contains `个人中心`, `[4]` contains `更多` | L826–L830 |
| geometry | the SVG inside item `[2]` (上传中心) has its centre within **1 px** of x = 195 on a 390 px viewport → the five buttons are an equal-width row filling the viewport | L831–L833 |
| active state | after clicking `[3]` (个人中心) that button has `aria-current="page"` and heading `管理员` is visible | L834–L836 |
| `更多` button class | carries `.mobile-more-button` | L2413 |
| touch size | every visible button on the home screen (including these five) ≥ 43.5×43.5 px | L970–L973 |
| visible on mobile **home** only | after `goBack` from a secondary page at 390 px, `.sidebar` is asserted **visible** | L421 |

### 2.5 Mobile "more" sheet

| contract | detail | evidence |
|---|---|---|
| class names | `.mobile-more-menu` (the sheet), `.mobile-more-backdrop` (scrim, **direct child of `<body>`** and matched by accessible name `关闭更多菜单`), `.mobile-more-grid` (3-column grid), `.mobile-more-item` + `.mobile-more-icon` (tiles), `.mobile-more-list` (list variant used when navigating), `.sheet-close` (close button), `.mobile-more-button` (`更多` entry) | L823, L846–L850, L854–L860, L869, L874, L884, L2413, L414 |
| entry | a bottom-bar button whose accessible name is `更多` toggles it; clicking it repeatedly re-opens it | L376, L528, L880, L891 |
| 7 menu entries | buttons must be findable (regex `new RegExp(name)`, `.first()`) with names `资料库`, `合集`, `上传中心`, `任务中心`, `分类与标签`, `演员与人物`, `设置` | L870–L872 |
| `个人中心` | must **not** be inside the sheet (it is a bottom-bar destination instead) — count 0, asserted in 4 places | L379, L873 |
| mobile uploads entry | appears as `上传失败 上传中心` (status prefix + name), so tests match with `^上传` — comment at L219–L221 / L233 | `<helper openAuditPage>` L221, L234 |
| `body.sheet-open` | `body` gets class `sheet-open` while open | L843 |
| `.content.sheet-locked` | scroll lock class on `.content`; removed on close | L844, L876, L1036 |
| backdrop box | exactly `{x:0, y:0, width:390, height:844}` at a 390×844 viewport | L846, L852, L888 |
| backdrop style | `transform: "none"` even while pressed; `background-color: "rgba(7, 16, 28, 0.44)"` | L887–L888 |
| stacking | `Number(getComputedStyle(sheet).zIndex) > Number(getComputedStyle(.sidebar).zIndex)` | L850, L853 |
| `body` position | `static` while the sheet is open | L850, L852 |
| grid | `getComputedStyle(.mobile-more-grid).gridTemplateColumns.split(" ").length === 3` → **exactly 3 columns** | L850, L852 |
| animation | `getComputedStyle(sheet).animationName === "imagefind-sheet-in"` (and `"none"` under `prefers-reduced-motion: reduce`) | L850, L852; L2327 |
| tile layout | for every `.mobile-more-grid>.mobile-more-item`: `background-color` and its `.mobile-more-icon` background are `rgba(0, 0, 0, 0)`, `display === "grid"`, `align-items === "center"`, `justify-content === "center"`, icon+label block centre within **1 px** of the tile centre in both axes | L854–L868, L923–L924 |
| dark palette | `.mobile-more-menu` background `rgb(19, 25, 35)`, `.mobile-more-item` background `rgba(0, 0, 0, 0)` when following a dark system | L1128–L1129 |
| settings tile centring (independent probe) | for the `设置` button: icon+label vertical centre offset ≤ 1 px, horizontal ≤ 1 px | L533–L546 |
| **four close methods** | (1) browser `goBack` (L530) → hidden; (2) `.sheet-close` click (L874) → hidden; (3) `Escape` key (L881) → hidden; (4) click outside (mouse down at 8,8 then up) (L886–L890) → hidden; plus (5) a **downward touch swipe** `touchstart y=300 → touchend y=390` on the sheet itself (L892–L893) → hidden | L524–L895 |
| focus restore | after `.sheet-close` the `更多` button is `toBeFocused()` | L879 |
| scroll restore | `.content` `scrollTop` equals its pre-open value, and `.page` `{x,width}` equals its pre-open value, after closing | L877, L878 |
| `visualSnapshot` guard | no `.mobile-more-menu.closing` may exist before any screenshot | L175 |

### 2.6 Page headings (`h1`), eyebrow text, and page identity

`<helper openAuditPage>` (L217–L242) encodes the canonical heading for each destination:

| page key | asserted `h1` (or equivalent) |
|---|---|
| `home` | `最近新增` |
| `search` | `搜索你的媒体库` |
| `library` | `媒体资料库` |
| `series` | `合集` |
| `uploads` | `上传中心` |
| `tasks` | `任务中心` |
| `tags` | `分类与标签` |
| `actors` | `演员与人物` |
| `profile` | `管理员` |
| `settings` | `设置` |
| `player` | (no `h1` assertion — `.player-stage` must be visible instead) |

The heading lookup is `page.getByRole("heading",{name:auditHeadings[destination]!, exact: destination!=="profile"}).first()`.
Note `profile` is matched **non-exactly** (`管理员`); all others use `exact:true`.

Additional heading/`h1` contracts asserted elsewhere: `最近新增` (16 places), `上传中心` (6),
`上传到私有媒体库` (4), `系统备份与恢复` (L769), `新建后台下载` (L1757), `示例合集` (L331, L630),
`回收站是空的` (L1616, L1623, L1628), `播放与隐私` (L2277), `合集` exact (L1166), `设置` (L214, L548, L2812),
`分类与标签` (L272, L389), `管理员` (L835, L1150, L1184), `媒体资料库` (L382),
`.player-title h1` must equal the curated title exactly (L1000, L1007, L2127).

**Eyebrow contract — `no page renders its eyebrow twice and grouped pages name their navigation group` (L2401–L2433):**

This test enumerates 14 combinations (widths 390 **and** 1024 × destinations
`library, series, uploads, tasks, tags, actors, settings`), navigates to each, and then for **every** `.page`
element on the page collects `{eyebrow: .eyebrow textContent, heading: h1 textContent}` (whitespace normalised,
empty entries dropped) and asserts:

1. for every reported page: `eyebrow !== heading` — the eyebrow must never duplicate the `h1`;
2. every present eyebrow is non-empty;
3. expected eyebrow per destination:

| destination | eyebrow |
|---|---|
| `library` | `媒体` |
| `uploads` | `管理` |
| `tasks` | `管理` |
| `tags` | `管理` |
| `actors` | `管理` |
| `series` | **none** — `report.filter(item=>item.eyebrow)` must have length 0 |
| `settings` | **none** — same |

4. Meanwhile `.page` and `h1` themselves must keep existing: `.page` `toBeVisible()`, and `h1` is read from
   `node.querySelector("h1")` (L2419–L2422).

### 2.7 Top bar / sidebar visibility matrix (this **is** the responsive shell contract)

| page | viewport | `.topbar` | `.sidebar` | evidence |
|---|---|---|---|---|
| home | 390 | **visible** | **visible** | L373, L421 |
| home | ≥768 | visible | visible | L493 |
| library (`资料库`) | 390 | — | **hidden** | L383 |
| 分类与标签 | 390 | **hidden** | **hidden** | L390, L391 |
| 合集 / 上传中心 / 分类与标签 / 演员与人物 | 390 | **hidden** | **hidden** | L416, L417 |
| 移动端搜索 | 390 | **hidden** | — | L426 |
| player | 390 | **hidden** | **hidden** | L435, L436 |
| 上传中心 | 390 | — | **hidden** | L1146 |
| profile | 390 | **hidden** | — | L1151 |
| 合集 detail | 390 | **hidden** | — | L1167 |
| settings | 390 | **hidden** | **hidden** | L1187, L549 |
| settings | ≤720 | **hidden** | **hidden** | L491 |
| settings | >720 | **visible** | visible (`.sidebar nav > .nav-item-9`) | L493–L495 |

So the current model is: **desktop = persistent sidebar + topbar; mobile = bottom bar inside `.sidebar` on the
home screen only, immersive full-screen secondary pages with both bars hidden.**

### 2.8 Routing, history and scroll restoration

* Entry point is always `page.goto("/")` (69 calls) or `page.goto("/app/imagefind/")` (5 gateway tests:
  L735, L906, L957, L1016, L1786). One call uses `{waitUntil:"domcontentloaded"}` (L1717).
* `page.goBack()` is the *primary* navigation gesture asserted in 14 places. It must:
  * close the mobile sheet (L530) without leaving `.mobile-more-menu` present (L1038, L1051, L1058);
  * return from a secondary mobile page to home with heading `最近新增` and `.sidebar` visible again
    (L419–L421, L428–L429, L439–L440, L550–L551, L1148, L1468, L385–L386);
  * close the focused-browser overlay: `.home-focused-browser` count 0 (L327–L329);
  * return from collection detail → directory → browser grid → profile (three consecutive `goBack`s,
    L1179–L1184);
  * restore `.content` scroll position: after `goBack` from the player, `.content.scrollTop > 150` again
    (L441; the value was set by clicking a card while scrolled to 280 px at L431–L433).
* `page.reload()` must preserve the persisted `home_video_columns` preference: after setting 1 column and
  reloading, `.home-rail-track` first element still has class `columns-1` (L473–L475).
* Column-layout preference round-trip: clicking `单列显示` issues `PATCH /api/v1/preferences` with
  `{home_video_columns:1}` and the grid gains `columns-1` (L260–L263, L465–L469);
  `双列显示` → `columns-2` (L266–L267).
* `.page` width/x must be stable across sheet open/close (L841/878) and `.content` `scrollTop` must be
  restored exactly after closing the sheet (L877).

---

## 3. Visual snapshot contracts

`visualSnapshot(page, name, fullPage = true)` (L174–L204) does, in order:

1. `expect(page.locator(".mobile-more-menu.closing")).toHaveCount(0)` — all sheets settled;
2. waits for every **finite** Web Animation to finish (`document.getAnimations()` filtered to finite `endTime`);
3. **hard requirement**: a CJK font must be installed — it probes canvas text width for `"Noto Sans CJK SC"`
   or `"Noto Sans SC"` and fails with `视觉测试需要安装 Noto Sans CJK SC 或 Noto Sans SC` if neither changes
   the metrics (L180–L188);
4. collects a metrics object (L189–L200) and asserts `document.width <= viewport.width + 1`;
5. `expect(JSON.stringify(metrics,null,2)).toMatchSnapshot(name.replace(".png",".json"))`;
6. `expect(page).toHaveScreenshot(name, { fullPage })`.

**So every snapshot call produces TWO snapshot files: a PNG and a JSON.** The JSON records, for the viewport
in use: `viewport{width,height}`, `document{width,height}`, and the rounded
`{x,y,width,height}` (or `null`) of the **first** match of each of
`.topbar`, `.sidebar`, `.content`, `.page`, `.video-grid,.home-rail-track`, `.tag-groups`, `.mobile-more-menu`.
That makes the JSON snapshots a *second* structural contract: if the refactor changes `.page` padding, the
`.content` box, or moves `.topbar`, both the PNG and the JSON fail.

| # | snapshot base name | called from (test, line) | viewport W×H | `fullPage` | sibling JSON |
|---|---|---|---|---|---|
| 1 | `desktop-home.png` | `desktop home and tag management visual contract` (L270) | 1440×900 | `true` (default) | `desktop-home.json` |
| 2 | `desktop-tags.png` | same (L274) | 1440×900 | `true` | `desktop-tags.json` |
| 3 | `mobile-home.png` | `mobile navigation keeps every page reachable` (L375) | 390×844 | `true` | `mobile-home.json` |
| 4 | `mobile-more.png` | same (L380) | 390×844 | **`false`** | `mobile-more.json` |
| 5 | `mobile-library.png` | same (L384) | 390×844 | `true` | `mobile-library.json` |
| 6 | `mobile-series.png` | `mobile app hierarchy uses immersive secondary screens and system history` (L418, loop) | 390×844 | `true` | `mobile-series.json` |
| 7 | `mobile-uploads.png` | same (L418) | 390×844 | `true` | `mobile-uploads.json` |
| 8 | `mobile-tags.png` | same (L418) | 390×844 | `true` | `mobile-tags.json` |
| 9 | `mobile-actors.png` | same (L418) | 390×844 | `true` | `mobile-actors.json` |
| 10 | `mobile-search.png` | same (L427) | 390×844 | `true` | `mobile-search.json` |
| 11 | `mobile-player.png` | same (L438) | 390×844 | `true` | `mobile-player.json` |
| 12 | `settings-320.png` | `settings and icons stay usable at 320px` (L520) | **320×780** | `true` | `settings-320.json` |
| 13 | `settings-390.png` | `settings and icons stay usable at 390px` (L520) | **390×780** | `true` | `settings-390.json` |
| 14 | `settings-768.png` | `settings and icons stay usable at 768px` (L520) | 768×900 | `true` | `settings-768.json` |
| 15 | `settings-1024.png` | `settings and icons stay usable at 1024px` (L520) | 1024×900 | `true` | `settings-1024.json` |
| 16 | `settings-1440.png` | `settings and icons stay usable at 1440px` (L520) | 1440×900 | `true` | `settings-1440.json` |
| 17 | `settings-dark-1024.png` | `appearance follows the system and allows an explicit override` (L1081) | 1024×800 | `true` | `settings-dark-1024.json` |
| 18 | `mobile-more-dark.png` | `mobile more uses the dark app palette when following the system` (L1130) | 390×844 | **`false`** | `mobile-more-dark.json` |
| 19 | `mobile-profile.png` | `profile, collections, upload state and settings sections work on mobile` (L1154) | 390×844 | `true` | `mobile-profile.json` |

The settings-loop heights come from `height: width <= 390 ? 780 : 900` (L486).

A **separate, non-`visualSnapshot` screenshot family** exists in
`writes a complete light and dark UI audit for desktop and mobile` (L2251–L2299): 44 PNGs written to
`../dist/ui-audit-0.5.50/` with `page.screenshot({path, animations:"disabled"})` for
`{light,dark} × {desktop 1440×900, mobile 390×844} × 11 destinations` plus `-profile-account`,
`-profile-manage`, `-settings-playback`, `-tasks`, and (mobile only) `-more`. These are **not** snapshot-compared
(no baseline, no assertion on pixels) but they do assert, before each shot,
`documentElement.scrollWidth - innerWidth <= 1` and, for the mobile `-more.png`, that `.mobile-more-menu`
is visible.

Pixel-diff tolerance for all image comparisons comes from the global config:
`expect.toHaveScreenshot = { animations: "disabled", maxDiffPixelRatio: 0.01 }`.

---

## 4. Measured geometry and numeric thresholds

These are the assertions most likely to break under a restyle. Grouped by what they measure; `±1` appears
everywhere as the rounding tolerance.

### 4.1 Horizontal containment (no horizontal overflow)

| threshold | selector(s) | viewport | test (line) |
|---|---|---|---|
| `documentElement.scrollWidth - innerWidth <= 1` | `<html>` | 390 | `mobile home pull gesture…` (L760) |
| same | `<html>` | 390 | `settings exposes domestic pip source…` (L1291) |
| same | `<html>` | 390 | `storage page separates AI, rclone and OpenList…` (L1329) |
| same | `<html>` | 320 & 390 | `upload center paginates history…` (L1432) |
| same | `<html>` | 390 | `task centre owns only ai and scan lanes…` (L2043) |
| same | `<html>` | both | `writes a complete light and dark UI audit…` (L2272) |
| `documentElement.scrollWidth <= innerWidth` (**0 tolerance**) | `<html>` | 320 | `video covers summarize classification tags…` (L362) |
| `scrollWidth <= clientWidth` (**0 tolerance**) | `<html>` | 390 | `nested collection directories…` (L667) |
| `scrollWidth <= clientWidth` (**0 tolerance**) | `<html>` | 390 | `appearance shortcut…` (L1117) |
| `overflow <= 1` | `<html>` | 1024 then 390 | `backup download and restore…` (L793) |
| `overflow <= 1` | `<html>` | 320 | `backup restore shows a short authentication error…` (L816) |
| `overflow <= 1` | `<html>` | 390 | `profile, collections…` (L1200) |
| `documentWidth <= viewportWidth + 1` | `<html>` | every snapshot viewport | `<helper visualSnapshot>` (L201) — runs for all 19 snapshots |
| `document <= viewport + 1` | `<html>` | 320, 390, 412, 768, 1024, 1440 × {home, uploads, player} | `critical pages stay horizontally contained…` (L2343) |
| `content.scrollWidth <= content.clientWidth + 1` — **only when width ≤720** | `.content` | same loop | same (L2344) |
| `content.scrollWidth <= content.clientWidth + 1` | `.content` | 390 | `mobile upload records clean noisy names…` (L1464) |
| `.transfer-list` scrollWidth ≤ clientWidth + 1 | `.transfer-list` | 390 | same (L1465) |
| `documentElement.scrollWidth === 390` (**exact**) | `<html>` via `toHaveJSProperty("scrollWidth",390)` | 390 | `search focus and mobile filters remain contained` (L300) |
| `documentElement.scrollWidth <= 391` | `<html>` | 390 | `mobile player contains long curated titles…` (L2134) |
| element `right <= viewport + 1` and `scrollWidth <= clientWidth + 1` | `.recognition-filter`, `.filter-row` | 390 | `search focus…` (L293–L297) |
| action button `x + width <= 391` | `.tag-list article > button` (3 of them) | 390 | `mobile navigation keeps every page reachable` (L396–L398) |
| `.mobile-search-header` fully contains its visible children (each child top ≥ header top−1, bottom ≤ header bottom+1) | `.mobile-search-header` | 390 | `search focus…` (L290, L292) |
| appearance panel `x >= 11` and `x+width <= 379` | dialog `外观与隐私快捷设置` | 390 | `appearance shortcut…` (L1114–L1116) |
| player boxes: `left >= -1`, `right <= 391`, `scrollWidth <= clientWidth + 1` for each of `.content`, `.player-page`, `.player-stage`, `.player-controls`, `.player-control-row`, `.player-title` | 390 | `mobile player contains long curated titles…` (L2128–L2133) |

### 4.2 Touch-target sizing

| threshold | selector | viewport | test (line) |
|---|---|---|---|
| **every** `width >= 43.5 && height >= 43.5` for all visible `button`, `[role=button]`, `a.action`, `a.icon-button` | whole home screen | 320 | `mobile controls meet touch sizing…` (L970–L973) — fails with the list of offenders |
| `height >= 44` | `.transfer-pagination button` (all) | 320 and 390 | `upload center paginates history…` (L1433–L1435) |
| `height >= 44` | `.collection-row-actions` first `移出` button | 390 | `profile, collections…` (L1174–L1175) |
| `height >= 43.5` | `.recognition-filter button` (all, ≥1 required) | 390 | `mobile upload records clean noisy names…` (L1471–L1473) |
| `height >= 43.5` | `.model-components article>button` (visible only) | 390 | same (L1476–L1480) |
| `height >= 44` | task centre cancel button (first `/取消/`) | 390 | `task centre owns only ai and scan lanes…` (L2040–L2041) |
| `height >= 44` **and** `appearance === "none"` **and** `background-image !== "none"` | `.filter-row select` | 390 | `search focus…` (L298–L299) |

### 4.3 Icon and control geometry

| threshold | selector | test (line) |
|---|---|---|
| icon centre offset ≤ **1 px** from button centre (max of x/y) for every visible `.icon-button` that contains an `svg`; and page `overflow <= 1` | `.icon-button` | `settings and icons stay usable at ${width}px` (L497–L519) — runs at 320/390/768/1024/1440 |
| bottom-bar `上传中心` svg centre `|x − 195| <= 1` | `.sidebar nav > button:visible` nth(2) | `mobile bottom bar has five destinations…` (L831–L833) |
| sheet item icon+label vertical centre ≤ 1 px and horizontal ≤ 1 px | `.mobile-more-menu` `设置` button | `mobile more closes on browser back…` (L534–L546) |
| every `.mobile-more-grid>.mobile-more-item`: horizontal ≤ 1, vertical ≤ 1, `display === "grid"`, `align-items === "center"`, `justify-content === "center"`, transparent backgrounds | `.mobile-more-grid>.mobile-more-item` | `mobile bottom bar has five destinations…` (L854–L868) |
| every `svg` square and width ∈ `{14,16,20,24}` | `.task-table svg` | `task centre owns only ai and scan lanes…` (L1976–L1977) |
| every non-`0x0` `svg` square and width ∈ `{14,16,20,24,30,33,34,40,42,44}` | `svg` inside `.transfer-table`, `.sidebar nav`, `.task-filters` | `form controls are self-drawn and icons stay on the UI scale` (L2381–L2387) |
| a stylesheet rule `svg {` / `svg{` must exist (i.e. `svg{flex:none}`) | any stylesheet | same (L2390–L2391) |
| profile continue cover placeholder icon: horizontal offset < 1 px, vertical (icon + `small` block vs box) < 3 px | `.profile-continue-grid .continue-card .thumb-placeholder` | `continue watching covers use gateway media auth…` (L1795–L1804) |
| `.player-center-status` content centre within 1 px of `.player-stage` centre on x and y, and its icon centre within 1 px on x | `.player-center-status` | same (L1816–L1828) |
| `.player-progress` height ≤ its parent's height | `.player-progress` | `custom player exposes Quark-style controls…` (L2090–L2091) |
| `.collection-row-actions button` `display === "grid"`, `place-items === "center"` | `.collection-row-actions` first button | `profile, collections…` (L1174–L1177) |

### 4.4 Fixed sizes, counts and layout invariants

| threshold | what | test (line) |
|---|---|---|
| 1-column card width **> 1.5 ×** the 2-column card width (`wideCardWidth > compactCardWidth*1.5`) | `.home-focused-browser .home-video-grid .video-card` at 1440 | `desktop home and tag management visual contract` (L259–L265) |
| 2-column card width **< 190 px** | `.video-card` first, 390 viewport | `mobile home syncs its column layout…` (L456–L458) |
| 1-column card width **> 300 px** | `.home-focused-browser .home-video-grid .video-card` first, 390 | same (L470–L472) |
| `.mobile-search-header` height **≥ 64 px** | 390 | `search focus…` (L291) |
| `documentElement.scrollHeight < 5000` | after opening the upload centre with 23 history rows | `upload center paginates history…` (L1416) |
| **every** `.transfer-row` height **exactly 76 px** (`[...new Set(heights)]` equals `[76]`) at 1440 | upload table rows must be uniform | `upload cards keep selection, status, content and actions in stable columns` (L1503–L1505) |
| first `.transfer-row` box height **< 180 px** | same | same (L1513–L1514) |
| every `.cell-actions button` visible text length **≤ 4 characters** | same | same (L1510–L1512) |
| `.transfer-row` checkbox: `appearance === "none"`, width **18**, height **18**, `aria-label` contains `选择` | same | same (L1527–L1536) |
| `.transfer-row` first checkbox: `appearance === "none"`, 18×18, `aria-label === "选择 guard"`, `border-radius !== "0px"` | `form controls are self-drawn…` (L2358–L2365) |
| zero `input[type=checkbox]` on the page with `appearance !== "none"` | same (L2378–L2379) |
| a stylesheet rule containing both `checkbox` and `appearance` whose selector includes `input[type="checkbox"]` must exist | same (L2367–L2377) |
| each `.transfer-row`'s visible children left edges (rounded) **equal** `.row-head-line`'s visible children left edges, element-by-element | `upload cards keep selection…` (L1496–L1501) |
| each `.task-row`'s visible children left edges **equal** `.row-head-line`'s | `task centre owns only ai and scan lanes…` (L1937–L1942) |
| `.row-head-line>*:visible` `toHaveText(["","名称","状态","目标媒体库","时间","操作"])` (6 cells) | `upload cards keep selection…` (L1493) |
| `.row-head-line>*:visible` `toHaveText(["","名称","状态","最近更新","操作"])` (5 cells) | `task centre owns only ai and scan lanes…` (L1935) |
| `.task-row` first: exactly **1** `.chip`, exactly **1** `.cell-status .chip`, `box-shadow === "none"`, and `.cell-bar` count equals `.cell-status .cell-bar` count | same (L1944–L1955) |
| `.transfer-row` first: `.chip` count **1**, `.cell-status .chip` count **1**, `boxShadow === "none"`, row has **no extra classes** beyond `transfer-row`/`selected` | `upload cards keep selection…` (L1516–L1525) |
| row background/shadow/`.cell-thumb` background must be **identical** across the `未结束` / `失败` / `已结束` status segments | `task centre owns only ai and scan lanes…` (L1958–L1973) |
| `.task-row .cell-size` `toHaveText(/次\|—/)` and `.task-row .cell-target` count **0** | same (L1936, L1956) |
| mobile `.job-lane-filters>button` tops must form exactly **one row of 3** (`toEqual([3])`); `.job-status-filters>button` tops exactly **two rows of 3 then 2** (`toEqual([3,2])`) at 390 | same (L2024–L2033) |
| `.job-lane-filters` must **not** have `overflow-x: auto` | same (L2034) |
| `.row-head-line` hidden on mobile | same (L2036) |
| `.player-progress` `background-color === "rgba(0, 0, 0, 0)"` | `custom player exposes Quark-style controls…` (L2092) |
| `.player-progress-buffer>i` count **2** | same (L2088) |
| font size ≥ **11 px** for `.video-card .video-info h3`, `.video-card .video-info p`, `.video-card .duration`, `.chip-row button`, `.sidebar nav button` at 1440 — no element may be `< 11` | `desktop primary text does not regress to undersized labels` (L1700–L1701) |
| `.video-card` first elements `.library-avatar`, `.source-badge`, `.card-menu-wrap` count **0** on mobile | `mobile home syncs its column layout…` (L451) |
| `.home-feed` buttons `单列显示`/`双列显示` count **0** on mobile; count 0 at 1440 **before** a rail is focused | L254–L255, L460 |
| `.home-content-rail` count **4** at 1440; first rail `.video-card` count **8** | L250, L251 |

### 4.5 Scroll and viewport behaviour

| contract | detail | test (line) |
|---|---|---|
| `.content` is the scroller and can be scrolled programmatically; after `scrollTo(0,280)` (with `scrollBehavior="auto"`) `scrollTop > 150` | L431–L432, L441, L1031–L1032 |
| `window.scrollY === 0` while `.content` is scrolled | L1033 |
| `--imagefind-visual-height` parses `> 800` at a 844-high viewport and `> 690` at a 700-high viewport | L1030, L1041 |
| `.mobile-more-menu` and `.upload-status svg` must have `animationName === "none"` under `prefers-reduced-motion: reduce` | L2324–L2327 |
| `.content.sheet-locked` set/cleared around the mobile sheet and `.content.scrollTop` preserved exactly | L1036–L1039, L844/876/877 |
| player control auto-hide timing (touch context): hidden after a 320 ms double tap cycle; visible immediately after a second tap; still visible after +500 ms; hidden after +3700 ms; hidden after 4100 ms; visible again 400 ms after a mouse move+click | L2184–L2225 |
| `visualSnapshot` waits for finite animations to finish before shooting (infinite animations are ignored) | L176–L179 |

---

## 5. GREENFIELD/CONFLICT: tests coupled to the old mobile shell

> **The change being made.** The plan replaces the current mobile shell — a **fixed bottom bar with five
> destinations** plus a **"more" sheet** — with **top navigation at ≤720 px and no bottom bar**
> (desktop/mobile layout structure changes accordingly).
>
> **How to read this section.** *Tier A* = the test's **own assertions** state the old shell as a contract;
> these must be rewritten. *Tier B* = the test's **setup/navigation path** goes through the bottom bar or the
> sheet, so it fails before it can assert anything; these need their navigation rewritten (assertions may
> survive untouched). Both tiers are inside the conflict section.
>
> **Counts: 22 test declarations / 23 test instances** — Tier A: 9 declarations / 10 instances;
> Tier B: 13 declarations / 13 instances. Plus the two navigation helpers (`openSettings`, `openAuditPage`)
> and the `visualSnapshot` guard.

### 5.0 The two helpers that must be fixed first

| helper | lines | what breaks | what it needs |
|---|---|---|---|
| `openSettings(page, width)` | L206–L215 | `if (width <= 720) { click getByRole("button",{name:"更多"}); click .mobile-more-menu getByRole("button",{name:"设置"}) }` — both the bar entry and the sheet disappear | replace the ≤720 branch with the new top-nav path to 设置 (e.g. a top bar nav entry); keep the `>720` branch `.sidebar nav > .nav-item-9` if the desktop sidebar survives; the final `expect(getByRole("heading",{name:"设置"})).toBeVisible()` can stay |
| `openAuditPage(page, destination, width)` | L217–L242 | `if (mobile) { click 更多; click .mobile-more-menu getByRole("button",{name:new RegExp(auditMenuNames[destination]||destination)}).first() }`; also `if (destination==="search") getByRole("button",{name:"搜索",exact:true}).first().click()` and `if (mobile) page.locator(".mobile-profile-button").click()` | replace with the new ≤720 navigation affordance; `auditMenuNames` (L221) becomes obsolete if the sheet is gone; `mobile-profile-button` may need renaming |
| `visualSnapshot(page, name, fullPage)` | L174–L204 | `expect(page.locator(".mobile-more-menu.closing")).toHaveCount(0)` (L175) and the metrics key `mobileMore: rect(".mobile-more-menu")` (L198) | the guard should become a check on whatever overlay replaces the sheet (or be dropped); the `mobileMore` metrics key changes/null for all 19 JSON snapshots |

### 5.1 Tier A — assertions that directly contradict the new shell

| # | test (declaration line) | assertions that break | precise change required |
|---|---|---|---|
| A1 | **`mobile bottom bar has five destinations and more supports every close method`** (L819–L895) | the entire test: `.sidebar nav > button:visible` **count 5** (L825); order `首页 / 搜索 / 上传中心 / 个人中心 / 更多` (L826–L830); upload-centre svg centre at x ≈ 195 (L831–L833); `aria-current="page"` on a bottom-bar button (L836); `body.sheet-open` + `.content.sheet-locked` (L843–L844); `.mobile-more-backdrop` box `0,0,390,844`, body `static`, **3** grid columns, `animationName === "imagefind-sheet-in"`, sheet z-index > sidebar z-index (L845–L853); `.mobile-more-grid>.mobile-more-item` tile styling and 1 px centring (L854–L868); `body > .mobile-more-backdrop` count 1 (L869); **7** sheet entries (L870–L872); `个人中心` absent from the sheet (L873); **five close methods** (`.sheet-close`, `Escape`, outside click, browser back, 90 px downward swipe) (L874–L894); focus returned to the `更多` button (L879); `.content` scroll + `.page` box restored (L877–L878) | delete, or replace wholesale with an equivalent "top navigation has N destinations" test. Nothing here is salvageable as-is: the bar, the sheet, the scrim, the animation name and the two overlay classes all disappear. New test should assert: top nav exists at ≤720, contains the primary destinations, marks the active one (`aria-current`), is not a bottom bar (`position` / `bottom` invariant), and that the app never renders `.mobile-more-*`. |
| A2 | **`mobile more closes on browser back and keeps each item centered`** (L524–L552) | `.mobile-more-backdrop` visible (L529); `.mobile-more-menu` hidden after `goBack` (L531); `.mobile-more-menu` `设置` item icon+label centring ≤1 px (L533–L546) | rewrite as a top-nav test: that `goBack` navigates back (not closes a sheet) and that top-nav labels are centred. If top nav has no overlay, only the centring + back-navigation parts survive. |
| A3 | **`mobile more uses the dark app palette when following the system`** (L1122–L1131) | `.mobile-more-menu` background `rgb(19, 25, 35)`, `.mobile-more-item` background `rgba(0, 0, 0, 0)` (L1128–L1129); snapshot `mobile-more-dark.png` with `fullPage:false` (L1130) | retarget to the new top nav's surface colours (or delete). Delete/replace the `mobile-more-dark.png` + `.json` snapshots. |
| A4 | **`mobile app hierarchy uses immersive secondary screens and system history`** (L402–L442) | `.mobile-more-list` navigation to `合集`/`上传中心`/`分类与标签`/`演员与人物` (L414); `.topbar` **and** `.sidebar` hidden on each secondary screen (L416–L417); after `goBack` on home `.sidebar` **visible** (L421); `getByRole("form",{name:"移动端搜索"})` + `.topbar` hidden (L425–L426); `.player-back` (L437); `.content` scroll restore (L432, L441) | re-derive the whole matrix for the top-nav design: which chrome the new top nav shows on secondary pages, whether home still has a distinct "bar", and the snapshot set `mobile-series/uploads/tags/actors/search/player.png` + `.json`. |
| A5 | **`mobile navigation keeps every page reachable`** (L365–L400) | `.topbar` visible on mobile home (L373); `.mobile-profile-button` visible (L374); `更多` → `.mobile-more-menu` visible with `设置`, `分类与标签`, and **no** `个人中心` (L376–L379); `.sidebar` hidden on `资料库` (L383); nav via `.mobile-more-menu` `资料库` (L381); back-restore to `最近新增` (L386); `.topbar` **and** `.sidebar` hidden on `分类与标签` (L390–L391); `tagActions` = 3 direct buttons of `.tag-list article`, each right edge ≤391 (L392–L399) | keep the reachability + tag-action assertions; replace the navigation and chrome-visibility assertions with the top-nav equivalents; drop `.mobile-more-menu` references and the `mobile-home.png`/`mobile-library.png` snapshots' chrome expectations. |
| A6 | **`settings and icons stay usable at ${width}px`** — the **320** and **390** instances (L485–L522) | `if (width <= 720) { expect(.topbar).toBeHidden(); expect(.sidebar).toBeHidden() }` (L491) — the new shell most likely has a top navigation bar visible at ≤720, so both assertions invert; and navigation itself goes through `openSettings` → `更多` + sheet | change the ≤720 branch to assert the new top bar's visibility rules; fix `openSettings`; regenerate `settings-320.png` / `settings-390.png` + their JSON. The `>720` branch (`首页` button visible, `.sidebar nav > .nav-item-9` visible) is a desktop contract and can survive if the desktop sidebar does. |
| A7 | **`failed upload status is accessible, capped at 99+ and respects reduced motion`** (L2301–L2332) | `更多` button (L2326); `getComputedStyle(.mobile-more-menu).animationName === "none"` under reduced motion (L2327); `.sheet-close` closes the sheet (L2328–L2329) | replace the reduced-motion probe with the new overlay's (or the top nav's) animation property; drop the sheet-close step. The badge/count/`aria-label` assertions (L2308–L2323) are unrelated and can stay. |
| A8 | **`writes a complete light and dark UI audit for desktop and mobile`** (L2251–L2299) | `openAuditPage` at 390 (all 11 destinations, L2270); `if (viewport.width<=720) { click 更多; expect(.mobile-more-menu).toBeVisible(); screenshot ...-more.png }` (L2291–L2296) | rewrite the mobile navigation path; either delete the `mobile-*-more.png` output or point it at the new ≤720 navigation surface. The desktop half and the per-shot overflow assertion (L2272) survive. |
| A9 | **`gateway SSO recovers without a cookie and persists its scoped session header`** (L897–L934) | `更多` (L922); `getComputedStyle` of every `.mobile-more-grid>.mobile-more-item` background and its `.mobile-more-icon` background must be `rgba(0, 0, 0, 0)` (L923–L924); `.sheet-close` (L925) | drop or retarget the sheet-styling block. The gateway/session/token assertions (L907–L921, L926–L933) are the point of the test and are unaffected. |

### 5.2 Tier B — setup/navigation path goes through the old shell

Each of these fails at its navigation step with the sheet/bar removed; the *assertions* are usually about other
features and can be kept once navigation is rewritten.

| # | test (declaration line) | the shell step that breaks | what to change |
|---|---|---|---|
| B1 | `profile, collections, upload state and settings sections work on mobile` (L1133–L1201) | `.mobile-profile-button` (L1149); `更多` → `.mobile-more-menu` `合集` (L1164–L1165) and `设置` (L1185–L1186); `.topbar` hidden assertions (L1151, L1167, L1187); `.sidebar` hidden (L1146) | swap the entry points for top-nav entries; re-decide the `.topbar`-hidden expectations; regenerate `mobile-profile.png` + JSON. |
| B2 | `mobile upload records clean noisy names, expose status hierarchy and stay contained` (L1439–L1481) | `更多` → `.mobile-more-menu` `设置` (L1474–L1475) to reach the model-install buttons | navigate to 设置 via the new top nav. |
| B3 | `nested collection directories stay usable on mobile` (L640–L668) | `更多` → `.mobile-more-menu` `getByText("合集",{exact:true})` (L655–L656) | note the `getByText` exact-match shape: the new nav entry must still expose an exact `合集` text node **or** the test must switch to `getByRole`. |
| B4 | `recycle bin has loading, empty, restore and permanent-delete states` (L1587–L1632) | `更多` → `.mobile-more-menu` `资料库` (L1609–L1610) | same treatment. Also asserts `document.body.style.overflow === "hidden"` while the dialog is open and `""` after (L1617, L1631) — keep that contract. |
| B5 | `gateway subpath prefixes API and media URLs without adding fnOS close actions` (L1010–L1056) | `更多` (L1035, L1050); `.content` `sheet-locked` (L1036); `.sheet-close` (L1037, L1052) | drop the sheet-lock/close steps or retarget to the new overlay; the gateway/base-URL/safe-area assertions (L1018–L1044) are independent. |
| B6 | `no page renders its eyebrow twice and grouped pages name their navigation group` (L2401–L2433) | at 390 it clicks `.mobile-more-button` with `{force:true}` (L2413) and then a `.mobile-more-menu` button (L2414); comment L2411–L2412 explains the force-click workaround for the bottom bar | replace both clicks with the top-nav path. The eyebrow/`h1` expectations themselves (§2.6) are a *content* contract and should be preserved deliberately. |
| B7 | `critical pages stay horizontally contained across supported viewports` (L2334–L2347) | loops widths `[320,390,412,768,1024,1440]` × `{home, uploads, player}` via `openAuditPage`; `uploads` at ≤720 goes through `更多` + sheet | fix via `openAuditPage`. The containment thresholds (`document <= viewport+1`, and at ≤720 `content <= contentClient+1`) should stay. |
| B8 | `settings exposes domestic pip source and an independent proxy switch` (L1278–L1292) | `openSettings(page,390)` → `更多` + sheet | fixed by the helper. |
| B9 | `storage page separates AI, rclone and OpenList temporary usage` (L1314–L1330) | `openSettings(page,390)` | fixed by the helper. |
| B10 | `remote source capacity supports a truthful manual override when OpenList omits quota` (L1332–L1353) | `openSettings(page,390)` | fixed by the helper. |
| B11 | `backup restore shows a short authentication error without retaining the password` (L796–L817) | `openSettings(page,320)` | fixed by the helper. |
| B12 | `search focus and mobile filters remain contained` (L277–L301) | at 390: `page.getByRole("button",{name:"搜索",exact:true}).first().click()` (L286) — today this is the bottom-bar 搜索 destination | ensure the new top nav exposes a control with accessible name exactly `搜索`, or change the locator. The rest (focus outline, `.mobile-search-header` ≥64 px, filter overflow, `html` scrollWidth === 390) is layout-independent. |
| B13 | `mobile controls meet touch sizing and video cards support keyboard activation` (L965–L978) | the ≥43.5×43.5 px scan (L970) enumerates **every visible button on the home screen**, which today includes the five bottom-bar buttons | no assertion names the bar, so this may pass unchanged — but the measured set changes, so re-baseline the expectation. If the new top nav adds small icon buttons, this test will catch them (by design). |

### 5.3 Not in the conflict section, but adjacent

These tests hard-code the **desktop** shell (`.sidebar nav > …`, `.topbar`) or the app's overlay layer
(`.account-popover`). They break only if the desktop shell also changes; they are listed here so the decision is
explicit rather than accidental:

* `desktop home and tag management visual contract` (L244) — `.sidebar nav` click on `分类与标签` at L271.
* `appearance shortcut controls theme and cover privacy on desktop and mobile` (L1084) — the exact
  `.top-actions` child `className` array (L1092) and the mobile 3-icon ordering probe (L1109–L1111).
* All tests using `<helper openAuditPage>`'s **desktop** branch (`.sidebar nav > .nav-item-3/4/6/7/8/.upload-status/.nav-item-9`).
* `task centre sidebar badge names its own subject…` (L2435), `form controls are self-drawn…` (L2349),
  `upload cards keep selection…` (L1483), `upload centre previews its cleanup…` (L2645),
  `task centre cleanup purges…` (L2765), `settings storage reconciles…` (L2716) — all use
  `.sidebar nav > .upload-status` / `.nav-item-6` / `.nav-item-9` at desktop widths.
* `gateway subpath prefixes…` (L1010) and `gateway SSO recovers…` (L897) also assert `.account-popover`
  content (L1055) and `.avatar` (L1054).

---

## 6. `mockApi`, bootstrap, and global setup assumptions

### 6.1 Signature and return value

```ts
async function mockApi(
  page: Page,
  accessMode: "direct" | "gateway" = "direct",
  gatewayAuthRecovery = false,
): Promise<{ gatewayLoginRequests: number; gatewayMediaTokenRequests: number; gatewaySessionHeaders: string[] }>
```

Defined at L32–L172. It installs **one** wildcard route, `await page.route("**/api/v1/**", …)`, strips the
`/api/v1` prefix from `url.pathname` (so it works under the `/app/imagefind/` base path too) and dispatches on
the remaining `path`. Everything not listed below falls through to `body = {}` with HTTP 200.

It returns the `authProbe` object (L38) for the gateway tests to inspect.

### 6.2 Stateful closures the mock keeps

| variable | initial value | mutated by |
|---|---|---|
| `preferences` | `{ autoplay:true, mask_covers:false, theme:"system", home_video_columns:2, upload_paths:{} }` | `PATCH /preferences` merges the body |
| `webdavConfig` | `{enabled:false, source_id:"source-1", relative_path:"", url:"http://127.0.0.1:8765/webdav/", username:"imagefind", direct_access:true, direct_port:8765, gateway_supported:false}` | `PATCH /webdav/config` |
| `collectionTags` | `[tags[0].tags[0]]` (= `卧室`) | `PUT /collections/collection-1/tags` |
| `markers` | one marker `{id:"marker-1",video_id:"video-0",position_ms:600000,title:"精彩片段"}` | `POST/PATCH/DELETE /videos/:id/markers[/:mid]` |
| `backupExports` | `[]` | `POST /backups` pushes a `queued` export; the next `GET /backups` flips it to `completed` with `filename:"imagefind-backup-20260728-full.ifbackup"` |
| `authProbe` | `{gatewayLoginRequests:0, gatewayMediaTokenRequests:0, gatewaySessionHeaders:[]}` | `/auth/me`, `/auth/gateway/media-token`, `/auth/gateway` |

### 6.3 Endpoint stub table

| path (`/api/v1` stripped) | method(s) | response |
|---|---|---|
| `/status` | GET | `{configured:true, version:"0.5.50", access_mode:<accessMode>}` |
| `/auth/me` | GET | pushes the `x-imagefind-gateway-session` header into `authProbe.gatewaySessionHeaders`; if `gatewayAuthRecovery && header !== "gateway-session-token"` → **401** `{detail:"飞牛管理员会话需要重新建立"}`; else `{csrf: gatewayAuthRecovery ? "gateway-csrf" : "test-csrf"}` |
| `/auth/gateway/media-token` | POST | increments `gatewayMediaTokenRequests`; `{gateway_media_token:"gateway-media-token", gateway_media_expires_at:"2026-07-30T00:00:00Z"}` |
| `/auth/gateway` | POST | increments `gatewayLoginRequests`; `{csrf_token:"gateway-csrf", gateway_session_token:"gateway-session-token", gateway_media_token:"gateway-media-token", kind:"gateway", nas_user_id:"nas-admin", nas_username:"Administrator"}` |
| `/sources` | GET | `[source]` → `{id:"source-1", kind:"local", name:"私有影片", status:"idle", enabled:true, config:{path:"/media/private", writable:true}}` |
| `/home` | GET | `{video_count:8, updated_at:"2026-07-27T10:00:00Z", recent:{id:"recent",title:"最近新增",total:8,items:<8 videos>}, collections:{total:1,items:[示例合集]}, categories:[{id:"tag:tag-1",tag_id:"tag-1",title:"卧室",group_name:"场景",total:2,items:<videos 0–1>}], people:[{id:"actor-1",name:"示例演员",video_count:8,thumbnail_url:null}], unorganized:null}` |
| `/files` | GET | `[]` |
| `/videos` | GET | 8 videos, ids `video-0…video-7`, titles `私人收藏影片 2..8` + `示例影片：已整理的私人收藏` for index 0, `display_name` `PRIVATE-1.mp4…`, `duration_ms:5400000` (= `1:30:00`), `catalog_code` `PRIVATE-001…`, `actors:["示例演员"]`, `series:"示例系列"`, `collection_name:"示例合集"`, `liked` on index 0, `favorited` on index 1, `progress_ms` on records 0–1 |
| `/videos/:id/markers` | GET | markers filtered by video |
| `/videos/:id/markers` | POST | appends `{id:"marker-<n+1>", video_id, position_ms, title}` |
| `/videos/:id/markers/:mid` | PATCH | updates `title`, `updated_at` |
| `/videos/:id/markers/:mid` | DELETE | removes; `{deleted:true}` |
| `/videos/:id` | DELETE | `{video_id, trash_id:"trash-video", cancelled_jobs:0}` |
| `/uploads` | GET | `[]` |
| `/downloads` | GET | `[]` |
| `/downloads/runtime` | GET | `{available:true, running:false}` |
| `/jobs` | GET | with `?page` → `{items:[],page:1,page_size:10,total:0,pages:1,retryable_failed_count:0,terminal_count:0}`; without → `[]` |
| `/people` | GET | `[]` |
| `/actors` | GET | `[{id:"actor-1",name:"示例演员",video_count:8,aliases:[]}]` |
| `/tag-groups` | GET | one group `场景` (`selection_mode:"multi"`, `tag_count:2`, `video_count:2`) with tags `卧室` (`ai_enabled:true`, `ai_method:"visual"`, `ai_description:"卧室内景"`, `ai_threshold:0.28`, `video_count:2`) and `浴室` (`ai_enabled:false`, `video_count:0`) |
| `/preferences` | GET/PATCH | the `preferences` closure |
| `/profile` | GET | `{nickname:"管理员", avatar:{text:"管",color:"#3974dc",accent:"#6f9df1"}, role:"administrator", created_at:"2026-01-01T00:00:00Z", counts:{favorites:1,likes:1,history:2,continue_watching:2}}` |
| `/collections` | GET | `[{id:"collection-1",name:"示例合集",description:"按推荐顺序连续观看",cover_video_id:"video-0",video_count:8,duration_ms:43200000,thumbnail_url:null,…}]` |
| `/collections` | POST | `{...collections[0], id:"collection-new", name:<body.name>}` |
| `/collections/collection-1/tags` | GET | `collectionTags` |
| `/collections/collection-1/tags` | PUT | filters `tags` by `body.tag_ids`; `{applied:8}` |
| `/collections/collection-1` | GET | `{...collections[0], videos:<8>}` |
| `/collections/*` (other) | any | `{updated:1}` |
| `/series` | GET | `[{name:"示例系列", video_count:8, duration_ms:43200000}]` |
| `/storage/usage` | GET | `disk{4 TiB/2 TiB/2 TiB}`, `app_bytes: 20 GiB`, `categories` for `database, ai_index(mode:"qdrant"), models, thumbnails, preview_cache, upload_staging, other` |
| `/system/resources` | GET | `profile:"balanced"`, `ai_gpu_mode:"balanced"`, `ai_gpu_profile{mode,selected_mode,degraded:false,hint:"THROUGHPUT",streams:2,batch_size:2}`, `manual_pause:false`, `running_jobs:1`, `cpu_percent:12.5`, memory/disk bytes, `database{engine:"postgresql",…}`, `lanes{ai{limit:1,running:1,queued:2},transfer,download,scan}`, `policy{cpu_pause_percent:70,cpu_resume_percent:55,memory_reserve_mb:768,memory_reserve_percent:20,disk_reserve_gb:5}`, `io{state:"normal", some_avg10:61.2, full_avg10:32.2, volume_utilization_percent:21.4, …}`, `remote_cache`, `rclone{managed:1,orphaned:0,draining:1,verifying:1,unresolved:0,reclaimed:2,…}` |
| `/system/resources/rclone/reconcile` | POST | `{matched:1,reaped:0,verifying:1,unresolved:0,status:{…}}` |
| `/activity` | GET | `{items:[], unread:0}` |
| `/tag-suggestions` | GET | `[]` |
| `/models` | GET | `visual_ready:false, ocr_ready:false, faces_ready:false, pending_videos:0, hf_endpoint:"https://huggingface.co"`, `pip{index_url:"https://pypi.tuna.tsinghua.edu.cn/simple", pytorch_index_url:"https://download.pytorch.org/whl/cpu"}`, `accelerator{selected:"首次推理时自动选择"}`, `proxy{enabled:false}`, `component_sizes/versions:{}`, `runtime_dependencies:{}`, `runtime_environment{state:"missing",size_bytes:0,components:[]}`, `component_health:{}`, `sources{visual_image,visual_text,ocr,faces{…}}` |
| `/tokens` | GET | `[]` |
| `/tokens` | POST | `{id:"token-webdav", name:"WebDAV 专用 Token 1", token:"dav-secret-once", created_at:"2026-07-27T10:00:00Z"}` |
| `/webdav/config` | GET/PATCH | the `webdavConfig` closure |
| `/backups/status` | GET | `{empty:true, can_restore:true, blockers:{}, business_counts:{sources:0,videos:0,people:0,actors:0,tags:0}, supported_format_versions:[1], max_upload_bytes:2 GiB, max_extract_bytes:4 GiB}` |
| `/backups` | GET | the `backupExports` closure (first GET promotes `queued` → `completed`, `size_bytes:16`) |
| `/backups` | POST | **202** + `{id:"backup-1", job_id:"backup-job-1", scope:<body.scope>, status:"queued", created_at:"2026-07-28T10:00:00Z"}` |
| `/backups/:id/download` | GET | **200**, `contentType:"application/vnd.imagefind.backup"`, `Content-Disposition: attachment; filename="imagefind-backup-20260728-full.ifbackup"`, body `encrypted-backup` — asserted via `page.waitForEvent("download")` and `download.suggestedFilename()` (L775–L778) |
| `/backups/restore` | GET | `{scope:"full", created_at:"2026-07-28T10:00:00Z", source_app_version:"0.3.3", counts:{sources:2,videos:8,tag_groups:1,tags:2,actors:1,video_metadata:8,video_state:2}, scan_jobs:[{source_id:"source-1",job_id:"scan-1"},{source_id:"source-2",job_id:"scan-2"}], warnings:["本地来源“离线盘”路径暂不可用，将在路径恢复后重新扫描"]}` |

Every response is `await route.fulfill({status:200, contentType:"application/json", body: JSON.stringify(body)})`
unless noted. **Not stubbed** (tests override these per-test with a second `page.route`, which wins because
Playwright matches the most recently registered route first): `/search`, `/query-images`, `/videos?*`,
`/home?*`, `/uploads?*`, `/jobs?*`, `/models?*`, `/models/install`, `/storage/usage*`, `/system/resources`,
`/system/resources/cache/cleanup`, `/system/resources/resume`, `/frames/**`, `/trash**`, `/collections`,
`/collections/collection-1`, `/collections/collection-1/items/*/move`, `/collections/collection-1/tags`,
`/webdav/config`, `/backups/restore`, `/jobs/retry-failed*`, `/jobs/job-*/retry|cancel`, `/jobs/bulk-actions`,
`/jobs/purge`, `/uploads/purge`, `/uploads/bulk-actions`, `/uploads`(POST), `/videos/state/bulk`,
`/videos/video-0/preview`, `/videos/video-0/stream?*`, `/sources`, `/sources/source-1/capacity*`,
`/downloads/runtime`.

### 6.4 Bootstrap and global-setup assumptions

1. **Entry route.** Every test starts with `page.goto("/")` or, in the 5 gateway tests, `page.goto("/app/imagefind/")`
   after `await page.addInitScript(() => { window.__IMAGEFIND_BASE__ = "/app/imagefind/" })` (L732, L899, L1012,
   L1764, and L939 inside the 401 test). The app must therefore honour `window.__IMAGEFIND_BASE__` as a
   sub-path prefix for **both** API and media URLs (asserted: every API path starts with
   `/app/imagefind/api/v1/`, L1044; thumbnails/posters/downloads carry
   `/app/imagefind/…?media_token=gateway-media-token`, L911, L930, L931, L1046).
2. **`mockApi` is always called before `page.goto`**, and every test that overrides an endpoint registers its
   own `page.route` **after** `mockApi` (LIFO precedence).
3. **No localStorage seeding anywhere.** The only storage seeding is `sessionStorage` in
   `concurrent gateway 401 responses share one session renewal` (L938–L942):
   * `sessionStorage["imagefind:gateway-session"] = "expired-session"`
   * `sessionStorage["imagefind:gateway-media-token"] = "expired-media"`

   and two tests assert the app *writes* `imagefind:gateway-session` = `"gateway-session-token"` (L908) and
   `imagefind:gateway-media-token` = `"gateway-media-token"` (L909, L962).
4. **Media element patching.** Six player tests install `page.addInitScript` that redefines
   `HTMLMediaElement.prototype.src` (getter/setter backed by a `WeakMap`), `load`, and usually `play`/`pause`
   (L672–L677, L2076–L2082, L2139–L2142, L2164–L2173). The app must not depend on real media loading in tests;
   the tests then `evaluate` on the `<video>` element to fake `duration`, `currentTime`, `paused`, `buffered`
   and dispatch `loadedmetadata` / `timeupdate` / `canplay` / `progress` / `waiting` / `error` / `play` /
   `playing` / `pause`.
5. **`page.emulateMedia`** is used for `colorScheme` (L1060, L1074, L1076, L1124, L2268) and
   `reducedMotion:"reduce"` (L2303).
6. **Theme is a `<html>` attribute**: `html[data-theme]` = `dark`/`light`, driven by
   `preferences.theme` ∈ `system | light | dark`.
7. **Mock clock/`waitForTimeout`** are used in the player gesture test (320/400/500/3700/4100 ms) — those
   numbers are timing contracts for the control auto-hide (`custom player` / `mobile touch taps…`).
8. **Non-API network** is never stubbed; the visual snapshots depend on the dev server's font stack and on a
   locally installed `Noto Sans CJK SC` / `Noto Sans SC` (see §3 step 3).

---

## 7. Non-DOM globals the suite also freezes

| contract | value | evidence |
|---|---|---|
| dark palette | `body` background `rgb(11, 15, 22)`, body colour `rgb(237, 242, 248)`, first `.panel:not(.hidden)` background `rgb(19, 25, 35)` | L1078–L1079 |
| sheet dark surface | `rgb(19, 25, 35)` | L1129 |
| masked cover filter | `.thumb-image` `filter` matches `/blur\(22px\)/` | L1101 |
| gateway/access mode | `document.documentElement.dataset.imagefindAccess === "gateway"`, `.app-shell.access-gateway` | L1023, L1018 |
| safe area | `--imagefind-safe-top: 0px` | L1024 |
| visual height | `--imagefind-visual-height` ≈ `innerHeight` (asserted `> 800` at 844, `> 690` at 700) | L1030, L1041 |
| sheet animation | `@keyframes imagefind-sheet-in` referenced by `animationName` | L852 |
| icon stylesheet rule | a rule whose selector text starts with `svg {` / `svg{` must exist (i.e. `svg{flex:none}`) | L2390–L2391 |
| checkbox stylesheet rule | a rule whose `cssText` contains both `checkbox` and `appearance`, selector including `input[type="checkbox"]` | L2367–L2377 |
| visible-text contract for the upload badge | after removing `.sr-only` nodes and stripping whitespace, `textContent` must be exactly `上传失败上传中心99+`, containing exactly one number | L2317–L2323 |
| badge cap | failed count ≥100 renders `99+` | L2305, L2310 |
| sessionStorage keys | `imagefind:gateway-session`, `imagefind:gateway-media-token` | L908–L909, L940–L941, L962 |
| init global | `window.__IMAGEFIND_BASE__` | L732, L899, L939, L1012, L1764 |

---

## 8. Refactor checklist derived from the above

Rename-proof (contracts that are *behavioural* and should simply keep working):

* [ ] roles + accessible names in §1.1 — especially `alertdialog` + `继续`, `status`, `form[name="移动端搜索"]`,
      `group[name="识别类型"]`, `radiogroup[name="外观主题"]`, `navigation[name="任务分页"]`, `switch` names,
      `menuitem` names `1.25×` / `1.5×`.
* [ ] all `button` accessible names in §1.1 (173 occurrences, all Chinese literals).
* [ ] `aria-label` / `aria-pressed` / `aria-checked` / `aria-current` / `aria-selected` / `tabindex` / `title` /
      `data-*` attributes in §1.6.
* [ ] `html[data-theme]`, `sessionStorage` keys, `window.__IMAGEFIND_BASE__`.

Rename-**sensitive** (classes are the contract — a rename is a test change):

* [ ] every class in §1.3 (173 names) — in practice the ones that carry structure:
      `.app-shell`, `.topbar`, `.sidebar`, `.content`, `.page`, `.eyebrow`, `.nav-item-1..9`, `.upload-status`,
      `.upload-status-subject`, `.nav-count-badge`, `.top-actions`, `.top-upload`, `.top-menu-wrap`,
      `.appearance-toolbar`, `.appearance-trigger`, `.notification-button`, `.avatar`, `.account-popover`,
      `.mobile-profile-button`, `.mobile-more-*`, `.sheet-close`, `.sheet-open`, `.sheet-locked`,
      `.failure-summary`, `.video-card`, `.video-thumb`, `.video-cover-tags`, `.duration`, `.thumb-image`,
      `.thumb-media`, `.thumb-placeholder`, `.home-content-rail`, `.home-rail-track`, `.home-feed`,
      `.home-focused-browser`, `.home-video-grid`, `.columns-1/.columns-2`, `.row-head-line`, `.transfer-row`,
      `.transfer-list`, `.transfer-table`, `.transfer-summary`, `.transfer-tabs`, `.transfer-pagination`,
      `.task-row`, `.task-group`, `.task-group-summary`, `.task-selection-bar`, `.lane-strip`,
      `.task-pause-banner`, `.stale-note`, `.status-line`, `.toast-host`, `.player-*`, `.custom-player`,
      `.settings-segments`, `.model-component`, `.model-install-progress`, `.shared-runtime`,
      `.accelerator-card`, `.storage-panel-v2`, `.storage-reconcile`, `.storage-notice`, `.skeleton-rows`,
      `.drop-zone`, `.selected-files`, `.upload-tag-groups`, `.upload-task-filters`, `.upload-selection-bar`,
      `.purge-*`, `.collection-*`, `.profile-*`, `.segment-nav`, `.chip`, `.cell-*`, `.tag-groups`,
      `.pull-refresh`, `.sr-only`, `.hidden`.
* [ ] IDs/attributes used as selectors: `data-job-id`, `data-dry-run-count`, `data-queue-paused`,
      `data-playback-source`, `data-accent`-free `aria-label` on checkboxes.

Deliberately changeable (delete the test, don't pretend it still holds):

* [ ] the 9 Tier-A tests and their 13 snapshots (`mobile-home`, `mobile-more`, `mobile-more-dark`,
      `mobile-library`, `mobile-series`, `mobile-uploads`, `mobile-tags`, `mobile-actors`, `mobile-search`,
      `mobile-player`, `mobile-profile`, `settings-320`, `settings-390`) plus the matching `.json` files.
* [ ] `openSettings` / `openAuditPage` / `visualSnapshot` helpers.
