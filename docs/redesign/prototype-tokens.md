# Prototype Design System — Exact Tokens & Visual Spec

Source of truth: the three stylesheets of the static prototype
(`prototype/web-redesign/styles.css`, `controls.css`, `mobile.css`).
Everything in this document is quoted from those files; nothing is invented. Where a
value is overridden later, the **final effective value** is given together with a note
naming the override.

Implementers can treat this document as the acceptance spec for the React + TypeScript port.

---

## 0. Source files, load order and cascade model

`prototype/web-redesign/index.html` links, in this exact order:

```html
<link rel="stylesheet" href="styles.css">
<link rel="stylesheet" href="controls.css">
<link rel="stylesheet" href="mobile.css">
```

| # | File | Scope | Notes |
|---|------|-------|-------|
| 1 | `styles.css` | Tokens, reset, desktop shell, all pages, breakpoints | 4 breakpoint media queries + reduced-motion + 1 keyframe pair |
| 2 | `controls.css` | Custom select/combobox, checkbox, range slider, view toggle, single-column card | Loaded **after** `styles.css`; wins equal-specificity conflicts |
| 3 | `mobile.css` | Mobile app shell components (`@media (max-width:720px)` only) | Loaded **last**; wins equal-specificity conflicts |

Consequences that matter when porting:

1. For equal specificity, **file order decides** — a `controls.css`/`mobile.css` declaration
   beats a `styles.css` declaration regardless of media-query position.
2. `styles.css` contains a late **non-media** block (after its first `@media (max-width:720px)`
   and `@media (max-width:359px)` blocks) that re-declares small-text sizes at all widths.
   That block silently overrides several earlier `≤720px` declarations. All such cases are
   listed in §8.
3. There is no CSS preprocessor, no nesting, no design-token pipeline. Class names are
   plain kebab-case; some state classes are Chinese words (`进行中`, `已完成`, `失败`, `等待中`).

Non-width media queries:

| Query | Count | Purpose |
|-------|-------|---------|
| `@media (prefers-reduced-motion: reduce)` | 1 (styles.css) | Global motion kill switch |

There is **no** `@media (prefers-color-scheme: …)` anywhere in the CSS. See §2.

---

## 1. Design tokens (CSS custom properties)

### 1.1 `:root` — light theme, verbatim

```css
:root{color-scheme:light;--bg:#f8fafc;--surface:#fff;--soft:#f0f3f7;--text:#182132;--muted:#657184;--line:#e7ebf0;--brand:#2463eb;--brand-soft:#eaf0fe;--green:#18785b;--amber:#956119;--red:#b93d4d;--shadow:0 20px 70px #14243c24;--side:218px;font-family:"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;font-synthesis:none}
```

### 1.2 `:root[data-theme=dark]` — dark theme override, verbatim

```css
:root[data-theme=dark]{color-scheme:dark;--bg:#10151e;--surface:#181f2b;--soft:#222c3a;--text:#edf2f9;--muted:#a0adc0;--line:#2b3646;--brand:#80a8ff;--brand-soft:#243653;--green:#7cd7b1;--amber:#efc77f;--red:#ff9aa8;--shadow:0 20px 70px #0008}
```

`--side` is **not** re-declared in the dark block; it is only re-declared inside media queries (§1.10).

### 1.3 Color tokens

| Token | Light value | Dark value | Used for |
|-------|-------------|------------|----------|
| `--bg` | `#f8fafc` | `#10151e` | Page background (`body`), `.field input/textarea`, `.drop-zone` |
| `--surface` | `#fff` | `#181f2b` | Sidebar, topbar, cards, panels, dialogs, select trigger/menu, toast text color |
| `--soft` | `#f0f3f7` | `#222c3a` | Weak button background, hover fills, icon tiles, skeletons, `.global-search` |
| `--text` | `#182132` | `#edf2f9` | Body text, toast background |
| `--muted` | `#657184` | `#a0adc0` | Secondary text, nav idle, placeholders, SVG icon color for ghost icons |
| `--line` | `#e7ebf0` | `#2b3646` | 1px borders/dividers, select menu outline |
| `--brand` | `#2463eb` | `#80a8ff` | Primary accent, focus rings, links, active nav/tab |
| `--brand-soft` | `#eaf0fe` | `#243653` | Active nav/tab background, batch bar, active avatar, timestamps |
| `--green` | `#18785b` | `#7cd7b1` | Success/status dot/match |
| `--amber` | `#956119` | `#efc77f` | `等待中` status |
| `--red` | `#b93d4d` | `#ff9aa8` | Danger text, error message, `失败` status |

`--green`/`--amber`/`--red` are only used by status text, `.status-dot`, `.match`.

### 1.4 Theme / dark override tokens

| Token | Light | Dark | Overridden by dark? |
|-------|-------|------|---------------------|
| `--bg` | `#f8fafc` | `#10151e` | yes |
| `--surface` | `#fff` | `#181f2b` | yes |
| `--soft` | `#f0f3f7` | `#222c3a` | yes |
| `--text` | `#182132` | `#edf2f9` | yes |
| `--muted` | `#657184` | `#a0adc0` | yes |
| `--line` | `#e7ebf0` | `#2b3646` | yes |
| `--brand` | `#2463eb` | `#80a8ff` | yes |
| `--brand-soft` | `#eaf0fe` | `#243653` | yes |
| `--green` | `#18785b` | `#7cd7b1` | yes |
| `--amber` | `#956119` | `#efc77f` | yes |
| `--red` | `#b93d4d` | `#ff9aa8` | yes |
| `--shadow` | `0 20px 70px #14243c24` | `0 20px 70px #0008` | yes |
| `--side` | `218px` | *(unchanged)* | **no** |

Non-token declarations that live in the same two blocks: `color-scheme: light` / `color-scheme: dark`,
`font-family` (only in `:root`) and `font-synthesis:none` (only in `:root`).

### 1.5 Spacing tokens

**There is no spacing token scale. No `--space-*`, `--gap-*`, `--pad-*` or similar custom
property exists anywhere in the three files.** All spacing is hard-coded per rule.

The complete set of distinct scalar pixel values used in `padding*`, `margin*` and `gap`
across the three files (ascending, negatives included) is:

```
-20, -15, -12, -9, -5, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19,
20, 21, 22, 23, 24, 25, 26, 28, 29, 30, 32, 36, 40, 43, 45, 52, 54, 56, 57, 60, 75, 80, 100
```

Distinct `gap` values actually used (row gap first when two values):

```
0, 2px, 3px, 4px, 4px 12px, 5px, 6px, 7px, 8px, 9px, 10px, 11px, 12px, 13px, 14px, 15px,
16px, 18px, 19px, 20px, 20px 10px, 22px, 22px 13px, 23px 18px, 24px, 25px, 26px, 36px
```

The dominant "ladder" values in practice are `3/4/5/6/7/8/9/10/12/13/14/15/16/18/20/22/24/25/26`.
Any implementation should introduce a scale (e.g. 2,4,6,8,10,12,14,16,20,24,32) **and** keep the
exact values from the component tables in §5, because the prototype mixes 11/13/19/23/29/36 as well.

### 1.6 Radius tokens

**No radius custom property exists.** Distinct `border-radius` values used:

```
0, 2px, 3px, 4px, 5px, 6px, 8px, 9px, 10px, 11px, 12px, 14px, 16px, 20px, 50%, 20px 20px 0 0
```

Most-used: `9px` (buttons, nav links, inputs, select trigger), `12px` (panels, cards, search box,
playlist, table wrap), `10px` (icon buttons, covers in grid, toast, more-grid, select menu),
`14px` (dialog, single-column card, feature, collection banner), `8px` (tabs, native select, field input,
task icon, error message), `6px` (view-toggle buttons, playlist thumb, option rows, selection box),
`4px` (card tag, duration chip, keyboard hint), `5px` (timestamp, feature top badge, mobile cover),
`20px` (switch pill, bottom-sheet top corners).

### 1.7 Shadow tokens

Only one shadow token exists: `--shadow`.

| Token/rule | Value |
|------------|-------|
| `--shadow` (light) | `0 20px 70px #14243c24` |
| `--shadow` (dark) | `0 20px 70px #0008` |
| `dialog` | `box-shadow: var(--shadow)` |
| `.demo-controller` | `box-shadow: var(--shadow)` |
| `#toast` | `box-shadow: 0 5px 20px #0002` (hard-coded, no token) |
| `.select-menu` | `box-shadow: 0 8px 28px #13243c26` |
| `:root[data-theme=dark] .select-menu` | `box-shadow: 0 8px 28px #0007` |
| `input[type=range]::-webkit-slider-thumb` | `box-shadow: 0 1px 5px #0006` |
| `input[type=range]::-moz-range-thumb` | `box-shadow: 0 1px 5px #0006` |
| `.btn:hover` | `filter: brightness(.97)` (not a shadow, but the only "elevation" feedback) |

### 1.8 Motion / duration / easing tokens

**No motion custom properties exist** (no `--dur-*`, `--ease-*`). Complete inventory of raw values:

| Where | Declaration |
|-------|-------------|
| `button, a` | `transition: background .18s, color .18s, box-shadow .18s` (timing function defaults to `ease`) |
| `.media-card img` | `transition: transform .35s ease` |
| `.collection img` | `transition: transform .35s` |
| `.media-card .cover-play` | `transition: opacity .18s` |
| `button:active` | `transform: translateY(1px)` (no transition declared for it) |
| `.feature > img` | `transition: transform .8s ease-out` |
| `.feature:hover > img` | `transform: scale(1.025)` |
| `.media-card:hover img`, `.collection:hover img` | `transform: scale(1.04)` |
| `.switch:after` | `transition: transform .15s` |
| `.switch[aria-checked=true]:after` | `transform: translateX(18px)` |
| `.select-trigger > svg` | `transition: transform .16s` |
| `.select-trigger[aria-expanded=true] > svg` | `transform: rotate(180deg)` |
| `#toast` | `transition: transform .2s, opacity .2s` |
| `#toast.show` | `opacity: 1; transform: translateX(-50%) translateY(0)` |
| `.content-enter` | `animation: page-in .22s ease-out` → `@keyframes page-in{from{opacity:.6;transform:translateY(5px)} to{opacity:1;transform:translateY(0)}}` |
| `.skeleton` | `animation: breathe 1.4s ease-in-out infinite` → `@keyframes breathe{50%{opacity:.4}}` |

Distinct durations: `.15s, .16s, .18s, .2s, .22s, .35s, .8s, 1.4s`.
Distinct easing keywords: *(default `ease`)*, `ease`, `ease-out`, `ease-in-out`.

### 1.9 z-index tokens

**No z-index custom properties exist.** Complete inventory:

| z-index | Element |
|---------|---------|
| `1` | `.feature-content`, `.feature-top`, `.player-center`, `.player-demo`, `.collection > div`, `.collection-banner > div`, `.login-art > div`, `.continue-item .thumb .duration` |
| `2` | `.feature .bookmark`, `.player-controls`, `.media-card .selector` |
| `3` | `.media-select` |
| `20` | `.topbar` (sticky) |
| `30` | `.sidebar` (fixed) |
| `40` | `.bottom-nav` (mobile), `.demo-controller` |
| `110` | `#toast` |
| `120` | `.select-menu` (position: fixed) |
| `200` | `.skip-link` |

### 1.10 Layout-size tokens

| Token | Value | Where |
|-------|-------|-------|
| `--side` | `218px` | `:root` |
| `--side` | `190px` | `@media (max-width:1180px)` → `:root` |
| `--side` | `76px` | `@media (max-width:900px) and (min-width:721px)` → `:root` |
| `--side` | `0px` | `@media (max-width:720px)` → `:root` |

`--side` is consumed by `.sidebar { width: var(--side) }` and `.workspace { margin-left: var(--side) }`
(2 usages). At `≤720px` the sidebar is also `display:none` and `.workspace { margin: 0 }`.

One hard-coded duplicate of `--side / 2` exists: `#toast { left: calc(50% + 109px) }` (= `218px/2`).
If the sidebar width changes, this must change too.

No other layout size is tokenised; every width/height in §4 is a literal.

---

## 2. Dark theme selector and the "follow system" mechanism

**Exact dark-theme selector:**

```css
:root[data-theme=dark]
```

Also used once with a descendant, in `controls.css`:

```css
:root[data-theme=dark] .select-menu{box-shadow:0 8px 28px #0007}
```

There is **no** `[data-theme=light]` selector and **no** `@media (prefers-color-scheme: dark)` rule
in any of the three CSS files. The attribute is always present; only the value `dark` has a rule.

**Follow-system mechanism (implemented in JS, not CSS)** — from `prototype/web-redesign/app.js`:

```js
function applyTheme(){
  const dark = state.theme==='dark'
    || state.theme==='system' && matchMedia('(prefers-color-scheme: dark)').matches;
  document.documentElement.dataset.theme = dark ? 'dark' : 'light';
  document.documentElement.classList.toggle('reduce-motion', !!state.switches['reduce-motion']);
  document.documentElement.classList.toggle('compact', state.switches.comfortable===false);
  $('meta[name=theme-color]').content = dark ? '#10151e' : '#f8fafc';
}
matchMedia('(prefers-color-scheme: dark)').addEventListener('change', () => {
  if (state.theme === 'system') applyTheme();
});
```

So the React port needs:

1. A theme state with three values: `light | dark | system`.
2. `dark = theme === 'dark' || (theme === 'system' && matchMedia('(prefers-color-scheme: dark)').matches)`.
3. `document.documentElement.dataset.theme = dark ? 'dark' : 'light'`.
4. A live `matchMedia(...).addEventListener('change')` listener that re-applies only while `theme === 'system'`.
5. `<meta name="theme-color">` set to `#10151e` (dark) or `#f8fafc` (light). The static HTML ships
   `<meta name="theme-color" content="#f8fafc">`.

Related classes toggled on `<html>` by the same function:

- `.reduce-motion` — `.reduce-motion *{animation:none!important;transition:none!important}`
- `.compact` — `.compact .media-grid{gap:16px}`, `.compact .content{padding-top:24px}`,
  `.compact .section-head{margin-top:22px}`

The theme picker UI (`.theme-options`, 3 columns) uses `.theme-option.active` and the previews:

```css
.theme-preview{height:70px;background:#f2f4f8;border-radius:6px;margin-bottom:9px;display:flex;gap:6px;padding:8px}
.theme-preview:before{content:"";width:23%;background:#fff;border-radius:3px}
.theme-preview:after{content:"";flex:1;background:#dce6fa;border-radius:3px}
.theme-preview.dark{background:#111a28}
.theme-preview.dark:before{background:#293244}
.theme-preview.dark:after{background:#3d5277}
.theme-preview.system{background:linear-gradient(90deg,#f2f4f8 50%,#111a28 50%)}
```

---

## 3. Breakpoints actually used

Counting all `@media` width queries in the three files:

| Width | Query form | Count | Files |
|-------|-----------|-------|-------|
| `359px` | `(max-width:359px)` | **3** | styles.css ×2, controls.css ×1 |
| `720px` | `(max-width:720px)` | **5** | styles.css ×3, mobile.css ×1, controls.css ×1 |
| `721px` | `(min-width:721px)` — only ever combined as `(max-width:900px) and (min-width:721px)` | **1** | styles.css |
| `900px` | `(max-width:900px)` — only in the same combined query | **1** | styles.css |
| `1180px` | `(max-width:1180px)` | **1** | styles.css |
| `1600px` | `(min-width:1600px)` | **1** | styles.css |

Ascending breakpoint order: **359 → 720 → 721 → 900 → 1180 → 1600** (plus the non-width
`prefers-reduced-motion: reduce` query, 1 occurrence).

Effective tiers to implement:

| Tier | Viewport | Behaviour |
|------|----------|-----------|
| XL | `≥1600px` | Wider paddings, taller feature/thumb, `16/9` grid covers, grid gap 26px |
| Desktop | `1181–1599px` | Base values |
| Laptop | `901–1180px` | `--side:190px`, 3-col media grid, prototype tag hidden |
| Tablet rail | `721–900px` | `--side:76px`, icon-only sidebar, most desktop layout retained |
| Mobile | `≤720px` | `--side:0`, sidebar + bottom nav swap, single/two-column layouts |
| Small mobile | `≤359px` | 15px page padding, smaller headings, hidden decorations |

Note `controls.css`'s `≤720px` block is checked **after** `styles.css`'s three `≤720px` blocks in
cascade order, and `mobile.css`'s single `≤720px` block comes last of all.

---

## 4. Layout facts (concrete numbers)

### 4.1 Application shell

| Item | Base (721–1599) | ≥1600 | 901–1180 | 721–900 | ≤720 | ≤359 |
|------|-----------------|-------|----------|---------|------|------|
| Sidebar width (`--side`) | `218px` | `218px` | `190px` | `76px` | `0px` (and `display:none`) | `0px` |
| Sidebar padding | `28px 18px 18px` | = | `25px 12px 16px` | `25px 10px` | *(hidden)* | *(hidden)* |
| Sidebar z-index / border | `30` / `1px solid var(--line)` right | = | = | = | — | — |
| Workspace offset | `margin-left:var(--side)` | = | `190px` | `76px` | `margin:0` | `margin:0` |
| Topbar height | `80px` | `80px` | `80px` | `80px` | **`65px`** | `65px` |
| Topbar padding | `0 40px` | `0 56px` | `0 26px` | `0 22px` | `0 18px` | `0 12px` |
| Topbar gap | `18px` | `18px` | `10px` | `10px` | `8px` | `8px` |
| Topbar z-index / position | `20` / `sticky; top:0` | = | = | = | = | = |
| Content max-width | `1660px`, `margin:auto` (all breakpoints) | = | = | = | = | = |
| Content padding | `32px 40px 28px` | `40px 56px` | `28px 26px` | `25px 22px` | `25px 20px 100px` | `25px 20px 100px` + `padding-left/right:15px` |
| Content min-height | `calc(100vh - 80px)` | = | = | = | `calc(100dvh - 65px)` | = |
| Brand font size | `22px` | = | `20px` (`padding-left:10px`) | `20px` | `20px` | `20px` |
| Brand image | `34×34` | = | = | = | `.mobile-brand img{width:29px;height:29px}` | = |
| Brand subtitle margin | `5px 0 30px 57px` | = | `margin-left:54px` | hidden | hidden | hidden |

Mobile app shell (from `mobile.css`, `≤720px` only):

| Item | Value |
|------|-------|
| `.mobile-top` height | **`52px`** |
| `.mobile-top` padding / gap | `0 12px` / `4px` |
| `.mobile-top` borders | `border-bottom:1px solid var(--line)`, `background:var(--surface)`, `display:flex; align-items:center` |
| `.mobile-top .brand` | `font-size:20px; gap:7px`; `img{width:26px;height:26px}` |
| `.mobile-top h1` | `font-size:16px; font-weight:600; margin:0; white-space:nowrap; overflow:hidden; text-overflow:ellipsis` |
| `.mobile-top .avatar` | `44×44px; border:0; background:var(--brand-soft); color:var(--brand); font-size:14px; cursor:pointer` |
| `.mobile-top .btn` | `min-height:44px; padding:0 12px` |
| **Mobile horizontal channel chip strip** `.mobile-channels` | height **`44px`**; `display:flex; align-items:stretch; overflow-x:auto; scrollbar-width:none; padding:0 12px; gap:25px; border-bottom:1px solid var(--line)` |
| `.mobile-channels a` | `min-height:44px; min-width:44px; font-size:15px; display:flex; align-items:center; justify-content:center; position:relative; white-space:nowrap` |
| `.mobile-channels .active` | `color:var(--brand)` |
| `.mobile-channels .active:after` | `content:''; position:absolute; bottom:0; left:8px; right:8px; height:2px; background:var(--brand)` |
| `.mobile-app` | `min-height:100vh; background:var(--surface)` |
| **`.mobile-content` (mobile page padding)** | `padding:12px; min-height:calc(100vh - 96px)` (= 52px top bar + 44px channels) |
| `body` at ≤720 | `padding-bottom:0; background:var(--surface)` |

Bottom navigation (`≤720px`):

```css
.bottom-nav{position:fixed;z-index:40;left:0;right:0;bottom:0;display:grid;
  grid-template-columns:repeat(5,1fr);background:var(--surface);
  border-top:1px solid var(--line);
  padding:6px 8px max(7px,env(safe-area-inset-bottom));
  height:calc(69px + env(safe-area-inset-bottom))}
.bottom-nav a,.bottom-nav button{display:flex;flex-direction:column;align-items:center;
  justify-content:center;gap:4px;font-size:10px;color:var(--muted);
  min-height:50px;min-width:44px}
.bottom-nav svg{height:21px;width:21px}
.bottom-nav .active{color:var(--brand)}
.bottom-nav .upload-nav svg{width:31px;height:31px;background:#2463eb;color:#fff;
  border-radius:10px;padding:5px}
.bottom-nav .upload-nav{gap:0}
```

Above `720px` both `.mobile-brand` and `.bottom-nav` are `display:none`
(`.mobile-brand,.bottom-nav{display:none}`).

### 4.2 Page-level blocks

| Item | Base | ≤1180 | ≤720 |
|------|------|-------|------|
| `.page-head` | `display:flex; justify-content:space-between; align-items:center; gap:20px; margin-bottom:25px` | = | `margin-bottom:21px; gap:12px; align-items:flex-start` (`.date-chip` hidden) |
| `.page-actions` | `display:flex; align-items:center; gap:8px` | = | `flex-wrap:wrap; justify-content:flex-end`; its `.btn{padding:8px 11px;font-size:12px;min-height:44px}` |
| `.section-head` | `margin:29px 0 15px; display:flex; justify-content:space-between; align-items:center` | = | `margin:26px 0 14px`; `.sub{display:none}`; `.text-link{font-size:12px;min-height:44px}` |
| `.section-head` inside `.mobile-content` | — | — | `margin:18px 0 12px`; `h2{font-size:16px}` |
| `.page-foot` | `padding-top:32px; margin-top:22px; border-top:1px solid var(--line); color:var(--muted); font-size:11px; display:flex; justify-content:space-between; gap:12px` | = | `display:grid; gap:7px; margin-top:28px; padding-top:20px; font-size:11px` |
| `.toolbar` | `display:flex; align-items:center; gap:12px; flex-wrap:wrap; margin-bottom:22px` | = | `gap:10px; margin-bottom:18px` |
| `.stack` | `display:grid; gap:20px` | = | = |
| `.flex` / `.grow` | `display:flex; align-items:center; gap:12px` / `flex:1; min-width:0` | = | = |

### 4.3 Grid column counts and gaps at every breakpoint

| Container | Base | ≥1600 | ≤1180 | 721–900 | ≤720 | ≤359 |
|-----------|------|-------|-------|---------|------|------|
| `.media-grid` | `repeat(4,minmax(0,1fr))`, `gap:23px 18px` | `gap:26px` | `repeat(3,minmax(0,1fr))` (gap unchanged) | same as ≤1180 | `repeat(2,minmax(0,1fr))`, `gap:22px 13px` | same |
| `.collection-grid` | `repeat(3,minmax(0,1fr))`, `gap:18px` | = | = | `gap:12px` | `1fr`, `gap:13px` | same |
| `.people-grid` | `repeat(4,minmax(0,1fr))`, `gap:22px` | = | `repeat(3,1fr)` | = | `repeat(2,minmax(0,1fr))`, `gap:13px` | same |
| `.settings-layout` | `170px minmax(0,1fr)`, `gap:26px` | = | `140px 1fr`, `gap:18px` | `1fr` | `1fr`, `gap:20px` | same |
| `.task-row` | `minmax(180px,2fr) minmax(100px,1fr) minmax(100px,1fr) 90px 90px`, `gap:20px`, `padding:20px 24px` | = | `minmax(150px,1.5fr) 100px 80px 72px`, `gap:12px`, `padding:18px` | = | `minmax(0,1fr) auto`, `gap:11px`, `padding:18px 15px` | `gap:10px` |
| `.continue-layout` | `1.75fr 1fr`, `gap:18px` | = | `1.5fr 1fr` | `1.5fr 1fr` | `1fr`, `gap:13px` | same |
| `.player-layout` | `minmax(0,1fr) 270px`, `gap:25px` | = | `minmax(0,1fr)` | = | `gap:24px` | same |
| `.login-layout` | `1.1fr 1fr` | = | = | = | `display:block` | same |
| `.more-grid` | `repeat(3,1fr)`, `gap:12px` | = | = | = | `gap:8px` | same |
| `.theme-options` | `repeat(3,1fr)`, `gap:12px`, `margin:25px 0` | = | = | = | `gap:8px` | same |
| `.detail-grid` | `1fr 1fr`, `gap:18px`, `margin:25px 0` | = | = | = | `gap:13px` | same |
| `.bottom-nav` | `display:none` | = | = | = | `repeat(5,1fr)` | same |
| `.mobile-content .media-grid` | — | — | — | — | `repeat(2,minmax(0,1fr))`, `gap:20px 10px`, `margin:0` | same |
| `.mobile-content .collection-grid` | — | — | — | — | `repeat(2,minmax(0,1fr))`, `gap:20px 10px` | same |
| `.mobile-content .people-grid` | — | — | — | — | `repeat(2,minmax(0,1fr))` | same |
| `.mobile-content .tag-grid` | — | — | — | — | `repeat(2,minmax(0,1fr))` | same (overrides the flex layout) |
| `.mobile-content .mobile-single-grid` | — | — | — | — | `1fr`, `gap:24px` | same |
| `.mobile-menu` | — | — | — | — | `grid-template-columns:1fr 1fr; gap:4px 12px; margin-top:10px` | same |
| `.mobile-results` | — | — | — | — | `display:grid; gap:20px` | same |
| `.mobile-jobs` | — | — | — | — | `display:grid; gap:0` | same |
| `.source-list` | `display:grid; gap:14px` | = | = | = | = | = |
| `.steps` | `display:grid; gap:15px; border-top:1px solid var(--line); padding-top:20px` | = | = | = | = | = |
| `.tag-grid` | `display:flex; flex-wrap:wrap; gap:12px` | = | = | = | `gap:10px` | same |
| `.playlist` | card: `padding:20px; background:var(--surface); border-radius:12px` | = | `display:grid; grid-template-columns:repeat(3,1fr); gap:12px` (+ `.playlist>h2{grid-column:1/-1}`, `.playlist-item img{width:64px}`) | = | `display:block; padding:18px` | same |
| `.batch-bar` | `display:flex; gap:10px; flex-wrap:wrap; padding:12px 16px; border-radius:10px; background:var(--brand-soft); margin-bottom:18px` | = | = | = | `font-size:12px` | same |
| `.compact .media-grid` (root class) | `gap:16px` | — | — | — | — | — |

### 4.4 Cover / media aspect ratios

| Element | Base | ≥1600 | ≤1180 | ≤720 | ≤359 |
|---------|------|-------|-------|------|------|
| `.media-card .cover` | `aspect-ratio:16/10`, `border-radius:10px`, `min-height` unset | `aspect-ratio:16/9` | = | `aspect-ratio:1.38`, `border-radius:9px`, **`min-height:44px`** | same |
| `.single-column .media-card > .cover` | `aspect-ratio:16/9; width:100%; border-radius:0` | = | = | = | = |
| `.mobile-video .cover` | — | — | — | `aspect-ratio:16/9; height:auto; border-radius:5px; background:var(--soft)` | same |
| `.result .result-image` | `aspect-ratio:16/10; border-radius:10px` | = | = | `aspect-ratio:1.15` | same |
| `.mobile-result img` | — | — | — | `width:100%; aspect-ratio:16/9; border-radius:6px; object-fit:cover` | same |
| `.collection` | `aspect-ratio:2.05; border-radius:12px; background:#34465b` | = | = | `aspect-ratio:2.45` | same |
| `.mobile-content .collection img` | — | — | — | `width:100%; height:auto; aspect-ratio:16/9; border-radius:5px` | same |
| `.player-screen` | `aspect-ratio:16/10; border-radius:12px; background:#101721` | = | = | `aspect-ratio:1.5; border-radius:9px; margin:0 -20px` | `margin-left/right:-15px` |
| `.mobile-player .player-screen` | — | — | — | `aspect-ratio:16/9; border-radius:0; margin:-12px -12px 0; width:calc(100% + 24px); min-height:0` (mobile.css wins over the rule above) | same |
| `#player-screen:fullscreen` | `border-radius:0; aspect-ratio:auto` (`>img{object-fit:contain}`) | = | = | = | = |
| `.collection-banner` | `height:255px; border-radius:14px` | = | = | `height:240px` | same |
| `.feature` | `min-height:326px; border-radius:14px; background:#23313e` | `min-height:370px` | `min-height:304px` | `min-height:277px; border-radius:12px` | `min-height:270px` |
| `.continue-item .thumb` | `height:99px` | `height:121px` | `height:88px` | `height:91px` | `height:78px` |
| `.playlist-item img` | `width:76px; height:50px; border-radius:6px` | = | `width:64px` | `width:90px; height:58px` | same |
| `.person .portrait` | `80×80px; border-radius:50%` | = | = | `66×66px` | same |
| `.profile-head .avatar` | `72×72px; font-size:27px` | = | = | `60×60px; font-size:24px` | same |
| `.avatar` | `34×34px; border-radius:50%` | = | = | = | = |
| `.task-icon` | `40×40px; border-radius:8px` | = | = | `34×34px` (`svg{height:18px;width:18px}`) | same |
| `.skeleton` | `height:150px; border-radius:10px` | = | = | = | = |
| `.skeleton-line` | `height:16px; width:75%; border-radius:4px; margin:15px 0 8px` | = | = | = | = |
| `.theme-preview` | `height:70px` | = | = | `height:58px` | same |
| `.storage-track` | `height:3px; border-radius:2px` (fill `#7d9ecb`, `width:42%`) | = | = | = | = |
| `.row-progress` | `height:3px; border-radius:2px; max-width:110px; margin-top:6px` | = | = | `max-width:80px` | same |
| `.mobile-job .row-progress` | — | — | — | `width:100%; margin:8px 0; height:4px` | same |

### 4.5 "上图下文" single-column card (one card per row)

`controls.css`:

```css
.single-column{display:grid;grid-template-columns:minmax(0,1fr);gap:36px;max-width:960px;margin:0 auto}
.single-column .media-card{display:block;position:relative;background:var(--surface);border-radius:14px;overflow:hidden}
.single-column .media-card>.cover{aspect-ratio:16/9;width:100%;border-radius:0}
.single-column .card-body{padding:24px 28px 25px}
```

| Item | Base | ≤720 | ≤359 |
|------|------|------|------|
| **Max width** | **`960px`**, centred (`margin:0 auto`) | `max-width:none` | `max-width:none` |
| Column gap | `36px` | `24px` | `24px` |
| Card radius / background | `14px` / `var(--surface)` | = | = |
| Card body padding | `24px 28px 25px` | `18px 18px 20px` | `16px 14px 18px` |
| Card title `h3` | `font-size:22px; font-weight:600; line-height:1.4; letter-spacing:-.02em; white-space:normal; overflow:visible; padding:0; margin:0` | `font-size:18px` | `font-size:18px` |
| `.card-meta` | `display:flex; flex-wrap:wrap; align-items:center; gap:9px; font-size:13px; color:var(--muted); margin:10px 0 0` | `font-size:12px; gap:7px; margin-top:9px` | `gap:6px; font-size:11px` |
| `.card-description` | `font-size:15px; line-height:1.8; color:var(--muted); -webkit-line-clamp:2; margin:13px 0 19px` | `font-size:14px; line-height:1.7; margin:11px 0 16px` | same as ≤720 |
| `.card-actions` | `display:flex; align-items:center; gap:10px; flex-wrap:wrap` | `gap:7px; flex-wrap:nowrap`; `>.btn{font-size:13px;padding:9px 12px;min-height:44px}`; `>.icon-btn{width:44px;min-height:44px}` | `gap:6px`; `>.btn{padding:9px 10px;gap:5px}` |
| `.card-actions > .icon-btn` | `margin-left:auto` | = | = |
| `.duration` (in card) | `font-size:12px; right:16px; bottom:16px; padding:3px 8px; background:#0e172aca` | `right:12px; bottom:12px; font-size:11px` | same |
| `.media-select` (in card) | `top:10px; left:10px` | = | = |
| `.selection-box` (in card) | `width:25px; height:25px` | = | = |
| `.cover-play svg` (in card) | `width:56px; height:56px` | `width:44px; height:44px` | same |
| `.media-card p .dot` (in card) | `display:block` | = | = |

Note: inside `.mobile-content`, `.media-select` is repositioned to `top:6px; left:6px` by
`mobile.css` (same specificity, later file → wins).

---

## 5. Component-level rules

All values below are the **effective computed intent** after the cascade notes in §0/§8.
"Base" = the tier quoted in the first column without a media query.

### 5.1 Buttons

| Component | Property | Base | ≤720 |
|-----------|----------|------|------|
| `button` (reset) | — | `cursor:pointer; color:inherit; border:0; background:none; font:inherit; -webkit-tap-highlight-color:transparent; touch-action:manipulation` | = |
| `button:disabled` | — | `opacity:.45; cursor:not-allowed` | = |
| `button:active` | — | `transform:translateY(1px)` | = |
| `.btn` (weak / soft default) | `min-height` | `42px` | **`44px`** |
| | `padding` | `9px 16px` | `9px 16px` (not overridden) |
| | `border-radius` | `9px` | `9px` |
| | `background` | `var(--soft)` | = |
| | `color` | inherited (`var(--text)`) | = |
| | `font-weight` | `550` | = |
| | `font-size` | inherited `14px` | `14px` |
| | layout | `display:inline-flex; align-items:center; justify-content:center; gap:8px; white-space:nowrap` | = |
| | `:hover` | `filter:brightness(.97)` | = |
| `.btn.primary` | `background` | **`#2463eb`** (literal, **not** `var(--brand)`) | = |
| | `color` | `#fff` | = |
| `.btn.outline` (outlined) | `background` | `transparent` | = |
| | `border` | `1px solid var(--line)` | = |
| | `color` | inherited (`var(--text)`) | = |
| `.btn.white` | — | `background:#fff; color:#182132` | = |
| `.btn.danger` | — | `color:var(--red)` | = |
| `.btn.primary[aria-pressed=true] > svg` | — | `color:#fff; fill:#ffffff33` | = |
| `button[aria-pressed=true] > svg` | — | `color:var(--brand); fill:var(--brand-soft)` | = |
| `.feature button[aria-pressed=true] > svg` | — | `color:#fff; fill:#fff4` | = |
| `.icon-btn` | size | `44×44px` | `44×44px` |
| | `border-radius` / layout | `10px` / `display:inline-flex; align-items:center; justify-content:center; flex:none` | = |
| | `:hover` | `background:var(--soft)` | = |
| | context overrides | `.top-actions .btn{min-height:38px;font-size:13px}`; `.player-title .btn{padding:8px}` (≤720) + `.player-title .btn span{display:none}` | `.top-actions .icon-btn`, `.search-box>.icon-btn`, `.player-controls .icon-btn{width:44px;min-height:44px}` — **`.top-actions .icon-btn{width:42px}` is overridden later to 44px** |
| `.text-link` | — | `color:var(--brand); display:inline-flex; align-items:center; gap:5px; min-height:44px; font-size:13px`; `svg{width:16px;height:16px}` | `.section-head .text-link{min-height:44px}` (colour stays `var(--muted)` inside `.section-head`) |
| `.file-picker` | — | `padding:10px 22px; background:var(--surface); min-height:44px; font-size:14px`; `>svg{width:18px;height:18px}` | = |
| `.upload-page-action` | — | `display:inline-flex` | `display:none!important` |
| `.demo-link` | — | `font-size:10px; padding:0 0 0 8px; min-height:32px; background:transparent; color:var(--muted); text-decoration:underline; text-underline-offset:3px` | `min-height:44px` |
| `.page-actions .btn` | — | (inherits `.btn`) | `padding:8px 11px; font-size:12px; min-height:44px` |
| `.search-box > .btn` | — | = | `padding:9px 12px; font-size:12px` |
| `.source-strip > .btn` | — | = | `padding:8px 10px; font-size:12px` |
| `.setting-row .btn` | — | = | `font-size:12px; padding:7px 10px` |
| `.mobile-job .btn` | — | = | `min-height:44px; padding:0 14px` |
| `.mobile-menu-extra .btn` | — | = | `font-size:12px; min-height:44px` |
| `.mobile-panel-actions .btn` | — | = | `min-height:44px` |
| `.more-grid a` | — | `display:grid; justify-items:center; gap:9px; padding:18px 4px; background:var(--soft); border-radius:10px; font-size:12px` | `min-height:84px` |
| `.tag-tile` | — | `padding:14px 20px; border:1px solid var(--line); border-radius:9px; min-height:48px; background:var(--surface); display:flex; align-items:center; gap:14px`; `span{color:var(--muted);font-size:12px}`; `:hover{border-color:var(--brand);color:var(--brand)}` | `padding:12px 15px; font-size:13px` |

### 5.2 Inputs and search fields

| Component | Property | Base | ≤720 |
|-----------|----------|------|------|
| Global input reset | — | `button,input,select,textarea{font:inherit; -webkit-tap-highlight-color:transparent; outline-offset:4px}`; `input{caret-color:var(--brand)}` | = |
| Placeholders | — | `.global-search input::placeholder, .search-box input::placeholder, .field input::placeholder, .field textarea::placeholder{color:var(--muted); opacity:1}` | = |
| `.global-search` (topbar search) | size | `height:40px`, `max-width:500px; flex:1` | hidden at ≤720 (`display:none`) |
| | padding / radius / background | `padding:0 13px` / `border-radius:9px` / `background:var(--soft)` | — |
| | layout / color | `display:flex; align-items:center; gap:10px; color:var(--muted)` | — |
| | `:focus-within` | `outline:2px solid var(--brand); outline-offset:3px` | — |
| `.global-search input` | — | `background:transparent; border:0; outline:none!important; min-width:0; flex:1; color:var(--text); font-size:13px` | — |
| `.global-search kbd` | — | `font:11px inherit; font-size:11px; white-space:nowrap; border:1px solid var(--line); padding:0 5px; border-radius:4px` | hidden (`display:none` at 721–900 and ≤720) |
| `.search-box` (search page) | box | `display:flex; align-items:center; gap:12px; padding:9px 12px 9px 18px; background:var(--surface); border:1px solid var(--line); border-radius:12px; margin-bottom:18px` | `gap:8px; padding:7px 9px 7px 12px; flex-wrap:wrap` |
| | `>svg` | `color:var(--brand)` | `display:none` only at ≤359 |
| | `:focus-within` | `outline:2px solid var(--brand); outline-offset:3px` | = |
| `.search-box input` | — | `flex:1; min-width:0; background:transparent; border:0; outline:none; color:var(--text); height:40px; font-size:16px` | `font-size:14px; min-width:100px` |
| `.search-box > .icon-btn` | — | `width:44px` | `width:44px; min-height:44px` (≤359: `width:32px`) |
| `.search-hints button` | — | `font-size:12px; padding:7px 11px; border-radius:6px; background:var(--soft); min-height:36px` | `min-height:44px; padding:8px 9px; min-width:44px` |
| `.mobile-search-form` | — | *(only defined ≤720)* | `display:flex; border:1px solid var(--line); border-radius:9px; align-items:center; min-height:44px; margin-bottom:10px`; `:focus-within{outline:2px solid var(--brand); outline-offset:2px}`; `.icon-btn{flex-shrink:0}` |
| `.mobile-search-form input` | — | — | `min-width:0; width:100%; border:0; background:transparent; padding:10px 12px; font-size:15px; color:var(--text)` |
| `.mobile-top .mobile-search-form` | — | — | `flex:1; min-width:0; margin:0; border:0; background:var(--soft); height:44px`; `input{font-size:14px;padding:8px}`; `.icon-btn{width:44px}` |
| `.mobile-search` (topbar icon) | — | `.mobile-search.hidden{display:none!important}` (utility `.hidden`) | `display:flex!important` |
| `.field` | — | `display:grid; gap:7px; font-size:13px; color:var(--muted); margin:17px 0` | = |
| `.field input, .field textarea` | — | `border:1px solid var(--line); border-radius:8px; min-height:44px; padding:10px 12px; background:var(--bg); color:var(--text); width:100%` | = |
| `.field textarea` | — | `resize:vertical; min-height:90px` | = |
| `.field input:focus` | — | `border-color:var(--brand)` | = |
| `.password-field input` | — | `padding-right:52px` (button positioned `right:0; top:0`) | = |
| `.drop-zone` | — | `display:grid; justify-items:center; text-align:center; gap:12px; border:1px dashed #a2b6d8; padding:30px 16px; border-radius:11px; background:var(--bg); margin-top:20px`; `>svg{color:var(--brand);height:32px;width:32px}`; `small{color:var(--muted)}`; `input{max-width:100%;font-size:12px}`; `.dragging{background:var(--brand-soft);border-color:var(--brand)}` | = |
| `.selected-file` / `.subtle-label` | — | `font-size:12px; color:var(--brand); overflow-wrap:anywhere` / `color:var(--muted); font-size:12px` | = |

### 5.3 Media cards (grid)

| Component | Property | Base | ≥1600 | ≤720 | ≤359 |
|-----------|----------|------|-------|------|------|
| `.media-card` | — | `min-width:0; position:relative` | = | = | = |
| `.media-card .cover` | — | `position:relative; aspect-ratio:16/10; border-radius:10px; overflow:hidden; background:var(--soft); display:block` | `aspect-ratio:16/9` | `aspect-ratio:1.38; border-radius:9px; min-height:44px` | = |
| `img` (global) | — | `display:block; width:100%; height:100%; object-fit:cover` | = | = | = |
| `.media-card img` | transition | `transition:transform .35s ease` | = | = | = |
| `.media-card:hover img` | — | `transform:scale(1.04)` | = | = | = |
| `.media-card .cover-play` | — | `position:absolute; inset:0; display:grid; place-items:center; background:#101b3033; opacity:0; transition:opacity .18s` | = | = | = |
| `.cover-play svg` | — | `width:38px; height:38px; color:white; fill:#ffffff33` | = | = | = |
| reveal | — | `.media-card:hover .cover-play, .media-card:focus-within .cover-play{opacity:1}` | = | = | = |
| `.media-card h3` | — | `font-size:14px; font-weight:550; overflow:hidden; text-overflow:ellipsis; white-space:nowrap; margin-top:10px; padding-right:28px` | = | `font-size:14px` (13px is declared earlier then re-overridden), `padding-right:24px` | = |
| `.media-card p` | — | `color:var(--muted); font-size:12px; display:flex; align-items:center; gap:7px; margin-top:4px` | = | `font-size:11px; gap:4px` | `flex-wrap:wrap` |
| `.media-card p .dot` | — | `height:2px; width:2px; background:var(--muted); border-radius:50%` | = | = | = |
| `.card-more` | — | `position:absolute; right:-9px; bottom:7px; width:38px; height:38px` (also has `.icon-btn`) | = | `right:-13px; bottom:0; width:44px; height:44px`; `svg{width:17px;height:17px}` | = |
| `.card-tag` | — | `position:absolute; left:9px; top:9px; font-size:9px; background:#fffef0; color:#303c4d; padding:2px 6px; border-radius:4px` | = | `font-size:9px` | = |
| `.duration` | — | `position:absolute; bottom:9px; right:9px; background:#101923b3; color:white; padding:1px 6px; font-size:10px; border-radius:4px; font-variant-numeric:tabular-nums` | = | `.mobile-video .duration{font-size:10px;right:5px;bottom:5px;padding:1px 4px;border-radius:3px;background:#0009}` | = |
| `.media-card .selector` (checkbox, desktop grid) | — | `position:absolute; top:10px; left:10px; z-index:2; accent-color:var(--brand); width:20px; height:20px` — **effectively replaced** by `.media-select>.selector` when wrapped in `.media-select` (see §5.5) | = | = | = |
| `.missing-cover` | — | `position:absolute; inset:0; display:flex; align-items:center; justify-content:center; flex-direction:column; gap:8px; background:var(--soft); color:var(--muted)`; `svg{width:32px;height:32px}` | = | = | = |
| | variants | `.feature .missing-cover{background:#334354;color:#d4dfef}`; `.continue-item .thumb .missing-cover{background:var(--soft)}` | = | = | = |
| `.skeleton` / `.skeleton-line` | — | see §4.4 | = | = | = |
| `.empty-state` | — | `text-align:center; display:grid; justify-items:center; gap:12px; padding:80px 20px; min-height:350px`; `>svg{width:42px;height:42px;color:var(--muted);margin-bottom:10px}`; `p{color:var(--muted);max-width:42ch}` | = | `padding:60px 15px; min-height:320px; p{font-size:13px}` | = |
| `.mobile-video` (mobile grid item) | — | — | — | `.mobile-video{position:relative;min-width:0}`; `.mobile-video-link{display:block}`; `.mobile-video h3{font-size:14px;line-height:1.5;font-weight:400;margin:7px 0 0;min-height:42px;display:-webkit-box;-webkit-line-clamp:2;-webkit-box-orient:vertical;overflow:hidden;overflow-wrap:anywhere}`; `.mobile-single h3{font-size:18px;min-height:0;display:block}` | = |

### 5.4 Custom select / combobox (trigger + listbox menu)

`controls.css` only. The native `<select>` is kept in the DOM but hidden
(`select.hidden = true; aria-hidden="true"`) purely to retain form value.

| Component | Property | Value | ≤720 |
|-----------|----------|-------|------|
| `.custom-select` (wrapper) | — | `display:inline-flex; min-width:0; position:relative; vertical-align:middle` | = |
| `.select-field > .custom-select` | — | `display:flex; width:100%` | = |
| `.field .custom-select` | — | — | `width:100%` |
| `.select-trigger` | `min-height` | `44px` | `44px` |
| | `min-width` / `max-width` | `125px` / `100%` | `110px` / `100%` |
| | `padding` | `10px 13px` | `10px 13px` |
| | `border` / `border-radius` | `1px solid var(--line)` / `9px` | = |
| | `background` / `color` | `var(--surface)` / `var(--text)` | = |
| | `font-size` / `text-align` | `13px` / `left` | `13px` / `left` |
| | layout | `display:flex; align-items:center; justify-content:space-between; gap:18px` | = |
| | `:hover:not(:disabled)`, `[aria-expanded=true]` | `border-color:#a3b1c5; background:var(--surface)` | = |
| | `:focus` | `outline:none` | = |
| | `:focus-visible` | `outline:2px solid var(--brand); outline-offset:3px` | = |
| | `.pointer-focus` (added on mouse click) | `outline:none!important` | = |
| | `:disabled` | `color:var(--muted); background:var(--soft); cursor:not-allowed` | = |
| `.select-trigger > .select-value` | — | `min-width:0; overflow:hidden; text-overflow:ellipsis; white-space:nowrap` | = |
| `.select-trigger > svg` | — | `width:16px; height:16px; color:var(--muted); transition:transform .16s` | = |
| `.select-trigger[aria-expanded=true] > svg` | — | `transform:rotate(180deg)` | = |
| `.select-menu` (listbox popup) | position | `position:fixed; z-index:120` | = |
| | surface | `background:var(--surface); border-radius:10px; color:var(--text); font-size:13px` | = |
| | shadow | `box-shadow:0 8px 28px #13243c26` (dark: `0 8px 28px #0007`) | = |
| | outline | `outline:1px solid var(--line); outline-offset:-1px` | = |
| | spacing / scroll | `display:grid; gap:2px; padding:5px; overflow:auto; overscroll-behavior:contain` | = |
| `.select-option` | — | `display:flex; align-items:center; justify-content:space-between; gap:16px; min-height:42px; padding:9px 11px; border-radius:6px; cursor:pointer; user-select:none` | `min-height:44px; font-size:14px` |
| `.select-option > span:first-child` | — | `min-width:0; overflow-wrap:anywhere` | = |
| `.select-option.highlighted` | — | `background:var(--soft)` | = |
| `.select-option[aria-selected=true]` | — | `color:var(--brand); background:var(--brand-soft); font-weight:550` | = |
| `.select-option[aria-disabled=true]` | — | `color:var(--muted); opacity:.45; cursor:not-allowed; background:transparent` | = |
| `.option-mark` | — | `width:18px; height:18px; flex:none; visibility:hidden`; `svg{width:18px;height:18px}`; `[aria-selected=true] .option-mark{visibility:visible}` | = |
| `[hidden]` | — | `display:none!important` | = |

Native fallback select (still used for the library sort control):

```css
.select{appearance:none;background:var(--surface);border:1px solid var(--line);border-radius:8px;
  padding:10px 30px 10px 12px;color:var(--text);max-width:100%;font-size:13px;
  background-image:url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='12' viewBox='0 0 24 24' fill='none' stroke='%23657184' stroke-width='2'%3E%3Cpath d='m6 9 6 6 6-6'/%3E%3C/svg%3E");
  background-position:right 11px center;background-repeat:no-repeat}
```

≤720: `.select{min-height:44px; font-size:12px; padding-left:10px}`; `.setting-row .select{max-width:120px}`.
The chevron stroke colour `%23657184` is `--muted` light; it does **not** switch in dark mode.

### 5.5 Checkboxes

Markup produced by the prototype (from `app.js`):

```html
<label class="media-select">
  <input class="selector" type="checkbox" data-select="…" aria-label="选择…">
  <span class="selection-box"><svg …/></span>
</label>
```

| Component | Property | Value | ≤720 |
|-----------|----------|-------|------|
| `.media-select` | — | `position:absolute; top:5px; left:5px; width:44px; height:44px; z-index:3; display:grid; place-items:center; cursor:pointer` | `.mobile-content .media-select{top:6px;left:6px}` |
| `.media-select > .selector` (the real `<input type=checkbox>`) | effective | `position:absolute; inset:0; width:44px; height:44px; margin:0; opacity:0; cursor:pointer` + inherited from `.media-card .selector`: `z-index:2; accent-color:var(--brand)` (its `top/left:10px` and `width/height:20px` are overridden by the later `controls.css` rule) | = |
| `.selection-box` | — | `width:23px; height:23px; border-radius:6px; background:var(--surface); border:1px solid #8998ad; display:grid; place-items:center; pointer-events:none` | = |
| `.selection-box svg` | — | `height:17px; width:17px; opacity:0; color:white; stroke-width:2` | = |
| checked | — | `.media-select > .selector:checked + .selection-box{background:#2463eb; border-color:#2463eb}`; `… svg{opacity:1}` | = |
| focus | — | `.media-select > .selector:focus-visible + .selection-box{outline:2px solid var(--brand); outline-offset:4px}` | = |
| hover | — | `.media-select:hover .selection-box{border-color:var(--brand)}` | = |
| single-column variant | — | `.single-column .selection-box{width:25px; height:25px}`; `.single-column .media-select{top:10px; left:10px}` | = |

Toggle switch (`role="switch"`, `aria-checked`):

| Component | Property | Base | ≤720 |
|-----------|----------|------|------|
| `.switch` | — | `width:42px; height:24px; position:relative; background:#a0a9b7; border-radius:20px; flex:none` | `min-width:44px; height:44px; background:transparent!important` |
| `.switch:before` | — | `content:""; position:absolute; inset:-10px 0` (invisible hit-area expansion) | `inset:10px 0; background:#a0a9b7; border-radius:20px` (the visible track moves onto the pseudo-element) |
| `.switch:after` | — | `content:""; position:absolute; width:18px; height:18px; border-radius:50%; top:3px; left:3px; background:#fff; transition:transform .15s` | `top:13px` |
| `[aria-checked=true]` | — | `background:#2463eb` (literal, not `--brand`); `:after{transform:translateX(18px)}` | `:before{background:#2463eb}` |
| `[aria-checked=true]:focus-visible` | — | `outline-offset:5px` | = |
| `.setting-row .switch` | — | — | `margin-top:10px` |

### 5.6 Dialog / modal

| Component | Property | Base | ≤720 |
|-----------|----------|------|------|
| `dialog` | — | `border:0; border-radius:16px; padding:28px; width:calc(100% - 32px); max-width:520px; background:var(--surface); color:var(--text); box-shadow:var(--shadow); max-height:90dvh; overflow:auto` | `padding:22px; max-height:85dvh; border-radius:14px` |
| `dialog::backdrop` | — | `background:#111c2d70` | = |
| `dialog h2` | — | `font-size:21px` | `font-size:20px` |
| `dialog > p` | — | `color:var(--muted); font-size:13px` | = |
| `dialog .modal-head` | — | `display:flex; align-items:center; justify-content:space-between; gap:15px; margin-bottom:17px`; `.icon-btn{margin-right:-9px}`; `.modal-head>.icon-btn{min-height:44px}` | = |
| `dialog .modal-actions` | — | `display:flex; justify-content:flex-end; gap:10px; margin-top:25px; flex-wrap:wrap` | `.modal-actions .btn{flex:1}` |
| `dialog.mobile-dialog` | — | — | `max-height:calc(100dvh - 32px); width:calc(100% - 24px); padding:22px 18px` |

### 5.7 Bottom sheet

| Component | Property | Value (≤720px, `mobile.css`) |
|-----------|----------|------|
| `dialog.mobile-sheet` | — | `margin:auto 0 0; max-width:none; width:100%; max-height:85dvh; border-radius:20px 20px 0 0; padding:20px 18px calc(20px + env(safe-area-inset-bottom)); overflow-y:auto` |
| `.mobile-sheet .modal-head h2` | — | `font-size:19px` |
| `.mobile-sheet .tabs` | — | `overflow:auto` |
| `.mobile-sheet .tab` | — | `min-height:44px` |
| `.mobile-menu` | — | `display:grid; grid-template-columns:1fr 1fr; gap:4px 12px; margin-top:10px` |
| `.mobile-menu a` | — | `display:flex; align-items:center; gap:9px; min-height:52px; font-size:14px; border-bottom:1px solid var(--line)` |
| `.mobile-menu svg` | — | `width:18px; height:18px; color:var(--muted)`; `a svg:last-child{margin-left:auto; width:14px}` |
| `.mobile-account-name` | — | `font-size:14px; display:flex; align-items:center; justify-content:space-between` |
| `.mobile-menu-extra` | — | `display:flex; flex-wrap:wrap; margin-top:18px; gap:4px`; `.btn{font-size:12px;min-height:44px}` |
| `.mobile-panel-actions` | — | `display:flex; gap:10px; flex-wrap:wrap; margin:20px 0`; `.btn{min-height:44px}` |

### 5.8 Toast

| Property | Base | ≤720 |
|----------|------|------|
| `#toast` | `position:fixed; z-index:110; bottom:28px; left:calc(50% + 109px); transform:translateX(-50%) translateY(20px); padding:12px 20px; border-radius:10px; background:var(--text); color:var(--surface); box-shadow:0 5px 20px #0002; opacity:0; pointer-events:none; font-size:13px; max-width:calc(100vw - 32px); transition:transform .2s,opacity .2s` | `left:50%; width:max-content; font-size:12px` and **`bottom:20px`** (`mobile.css` overrides the `bottom:86px` set in `styles.css`) |
| `#toast.show` | `opacity:1; transform:translateX(-50%) translateY(0)` | = |

### 5.9 Navigation items

**Desktop sidebar**

| Component | Property | Base | ≤1180 | 721–900 | ≤720 |
|-----------|----------|------|-------|---------|------|
| `.sidebar` | — | `position:fixed; z-index:30; inset:0 auto 0 0; width:var(--side); padding:28px 18px 18px; background:var(--surface); border-right:1px solid var(--line); display:flex; flex-direction:column` | `padding:25px 12px 16px` | `padding:25px 10px` | `display:none` |
| `.brand` | — | `display:flex; align-items:center; gap:10px; font-size:22px; font-weight:700; letter-spacing:-.8px; padding:0 12px` | `font-size:20px; padding-left:10px` | `padding:0; justify-content:center`; `.sidebar .brand span{display:none}` | — |
| `.brand img` | — | `height:34px; width:34px` | = | = | — |
| `.brand-sub` | — | `color:var(--muted); font-size:11px; margin:5px 0 30px 57px; letter-spacing:1px` | `margin-left:54px` | `display:none` | `display:none` |
| `.nav-group` | — | `margin-bottom:22px` | = | `margin-top:24px; margin-bottom:0` | — |
| `.nav-label` | — | `padding:0 14px; margin-bottom:8px; font-size:11px; color:var(--muted)` | = | `display:none` | — |
| **`.nav-link`** | — | `display:flex; align-items:center; gap:12px; min-height:44px; padding:10px 14px; margin:3px 0; border-radius:9px; color:var(--muted); font-weight:500` | = | `justify-content:center; padding:12px; min-height:48px` (label/`span`/`small` hidden) | — |
| `.nav-link:hover` | — | `background:var(--soft); color:var(--text)` | = | = | — |
| `.nav-link.active` | — | `color:var(--brand); background:var(--brand-soft); font-weight:600` | = | = | — |
| `.nav-link small` | — | `margin-left:auto; font-size:11px` | = | `display:none` | — |
| `.sidebar-bottom` | — | `margin-top:auto` | = | = | — |
| `.storage` | — | `margin:0 12px 20px; font-size:11px; color:var(--muted)`; `>div:first-child{display:flex;align-items:center;gap:7px;margin-bottom:9px}`; `svg{height:14px;width:14px}` | = | `display:none` | — |
| `.storage-track` | — | `height:3px; background:var(--line); margin-bottom:6px; border-radius:2px; overflow:hidden`; `span{display:block;background:#7d9ecb;width:42%;height:100%}` | = | hidden | — |
| `.account` | — | `display:flex; align-items:center; gap:10px; padding:14px 10px 0; border-top:1px solid var(--line)` | = | `justify-content:center; padding:14px 0 0`; `.grow`/`svg` hidden | — |
| `.avatar` | — | `width:34px; height:34px; border-radius:50%; display:grid; place-items:center; background:#e6edfb; color:#43649a; font-weight:650; flex:none` | = | = | = |
| `.account strong` / `small` | — | `font-size:13px` / `display:block; color:var(--muted); font-size:10px` | = | hidden | — |

**Mobile navigation**

| Component | Property | Value (≤720) |
|-----------|----------|--------------|
| `.bottom-nav` | — | see §4.1 (`repeat(5,1fr)`, `height:calc(69px + env(safe-area-inset-bottom))`, `z-index:40`) |
| `.bottom-nav a, .bottom-nav button` | — | `display:flex; flex-direction:column; align-items:center; justify-content:center; gap:4px; font-size:10px; color:var(--muted); min-height:50px; min-width:44px` |
| `.bottom-nav .active` | — | `color:var(--brand)` |
| `.mobile-channels` / `a` / `.active:after` | — | see §4.1 (strip `height:44px`, gap `25px`, chip `min-height/min-width:44px`, `font-size:15px`, 2px underline inset 8px) |
| `.mobile-settings a` | — | `display:flex; gap:14px; align-items:center; min-height:62px; border-bottom:1px solid var(--line); font-size:15px`; `svg{width:21px;height:21px;color:var(--muted)}` |
| `.mobile-top` | — | see §4.1 (height `52px`) |
| `.mobile-brand` | — | base `display:none`; ≤720 `display:flex; font-size:20px; padding:0`; `img{width:29px;height:29px}`; ≤359 `font-size:18px; gap:7px` — but inside `.mobile-top`, `.mobile-top .brand{font-size:20px;gap:7px}` wins |
| `.summary` (`summary` element) | — | `cursor:pointer; min-height:44px; display:flex; align-items:center; justify-content:space-between; gap:12px`; `summary:after{content:'⌄';font-size:18px}`; `details[open]>summary:after{content:'⌃'}` |
| `.mobile-player summary` | — | `font-size:14px; font-weight:500` |
| `.mobile-results` / `.mobile-result` | — | `.mobile-results{display:grid;gap:20px}`; `.mobile-result>a:first-child{display:block}`; `.mobile-result h3{font-size:16px;margin:8px 0}`; `.mobile-result details{font-size:13px;color:var(--muted)}`; `.mobile-result .timestamp{min-height:44px;display:inline-flex}` |

### 5.10 Section headings `h1` / `h2` / `h3`

```css
h1,h2,h3,p{margin:0}
h1{font-size:28px;line-height:1.35;letter-spacing:-.03em;font-weight:650}
h2{font-size:19px;line-height:1.4;letter-spacing:-.02em;font-weight:650}
h3{font-size:16px;font-weight:600}
small{font-size:12px}
```

≤720px: `h1{font-size:25px}`, `h2{font-size:18px}` (`h3` unchanged). No `≤720` rule changes `h3`.

Overriding variants that must be replicated:

| Selector | Desktop | ≤1180 | 721–900 | ≤720 | ≤359 |
|----------|---------|-------|---------|------|------|
| `.page-head h1` | `28px` (from `h1`) | — | — | `25px` | `23px` |
| `.profile-head h1` | `28px` | — | — | `24px` (`mobile-content .profile-head h1` → `18px`) | — |
| `.feature-content h2` | `32px; letter-spacing:.06em; font-weight:550` | `28px` | `25px` | `30px` | `27px` |
| `dialog h2` | `21px` | — | — | `20px` | — |
| `.mobile-sheet .modal-head h2` | — | — | — | `19px` | — |
| `.collection h3` | `17px; font-weight:550` | — | `15px` | `20px` | — |
| `.collection-banner h1` | `34px` | — | — | `28px` | — |
| `.login-art h1` | `40px; line-height:1.55; letter-spacing:.04em` | — | — | `26px` | — |
| `.login-form h1` | `28px` | — | — | `24px` | — |
| `.player-title h1` | `23px` | — | — | `22px` | — |
| `.mobile-player .player-title h1` | — | — | — | `20px; line-height:1.4` | — |
| `.mobile-top h1` | — | — | — | `16px; font-weight:600; nowrap+ellipsis` | — |
| `.mobile-content .section-head h2` | — | — | — | `16px` | — |
| `.single-column .card-body h3` | `22px; font-weight:600; line-height:1.4; letter-spacing:-.02em` | — | — | `18px` | `18px` |
| `.mobile-video h3` | — | — | — | `14px; line-height:1.5; font-weight:400; min-height:42px; clamp 2` | — |
| `.mobile-single h3` | — | — | — | `18px; min-height:0; display:block` | — |
| `.card-tag` | `9px` | — | — | `9px` | — |
| `.task-stats b` | `22px; font-weight:600` | — | — | `20px` | — |
| `.section-head .sub` | `12px; font-weight:400` | — | — | hidden | hidden |

### 5.11 Other recurring components (needed for fidelity)

| Component | Exact values |
|-----------|--------------|
| `.tab` | `padding:8px 14px; min-height:40px; border-radius:8px; color:var(--muted); font-size:13px`; `.active{color:var(--brand);background:var(--brand-soft);font-weight:600}`; `:hover{background:var(--soft)}`; ≤720 `min-height:44px; padding:9px 11px; font-size:12px`; `.mobile-content .tab{min-height:44px;padding:0 13px;white-space:nowrap}` |
| `.tabs` | `display:flex; gap:5px; flex-wrap:wrap`; ≤720 `gap:3px`; `.mobile-content .tabs{flex-wrap:nowrap;overflow-x:auto;width:auto;margin:0 0 14px;gap:4px}` |
| `.view-toggle` | `display:flex; gap:3px; border-radius:9px; background:var(--soft); padding:3px`; ≤720 `padding:0` |
| `.view-toggle button` | effective: `width:auto; min-width:44px; min-height:40px; height:34px (from styles ⇒ used 40px); padding:0 11px; gap:6px; font-size:12px; display:flex; border-radius:6px; color:var(--muted)`; `.active{background:var(--surface);color:var(--brand)}`; `svg{width:17px;height:17px}`; ≤720 `height:44px; min-height:44px; padding:0 10px; font-size:12px` |
| `.status` | `display:inline-flex; align-items:center; gap:6px; color:var(--muted); font-size:12px; white-space:nowrap`; `:before{content:"";width:6px;height:6px;border-radius:50%;background:currentColor}`; `.进行中{color:var(--brand)}`; `.已完成{color:var(--green)}`; `.失败{color:var(--red)}`; `.等待中{color:var(--amber)}`; ≤720 `font-size:11px` |
| `.status-dot` | `width:6px; height:6px; border-radius:50%; background:var(--green); display:inline-block` |
| `.panel` | `background:var(--surface); border-radius:12px; padding:24px`; ≤720 `padding:19px`; `.mobile-content .panel{padding:16px}` |
| `.panel-title` | `display:flex; align-items:center; gap:10px; margin-bottom:20px`; `svg{color:var(--brand)}` |
| `.source-strip` | `display:flex; align-items:center; gap:12px; flex-wrap:wrap; padding:16px 20px; background:var(--surface); border-radius:12px; margin-bottom:24px`; `>svg{color:var(--brand)}`; `p{font-size:12px;color:var(--muted)}`; ≤720 `padding:15px; gap:10px; align-items:flex-start; >svg{display:none}; h3{font-size:14px}; p{font-size:12px}` |
| `.table-wrap` | `background:var(--surface); border-radius:12px; overflow:hidden`; ≤720 `border-radius:10px` |
| `.task-row.table-head` | `color:var(--muted); padding-top:13px; padding-bottom:13px; background:var(--soft); font-size:11px`; ≤720 `display:none` |
| `.table-end` | `padding:17px 24px; font-size:12px; color:var(--muted); display:flex; justify-content:space-between`; ≤720 `padding:15px; font-size:10px` |
| `.task-stats` | `display:flex; gap:26px; margin:10px 0 24px; padding:20px 0; border-top/bottom:1px solid var(--line)`; `>div{display:flex;align-items:center;gap:10px;font-size:13px}`; `span{color:var(--muted)}`; ≤720 `gap:19px; padding:15px 0; flex-wrap:wrap; >div{gap:7px;font-size:12px}` |
| `.source-row` | `display:flex; align-items:center; gap:14px; border-bottom:1px solid var(--line); padding:12px 0`; `:last-child{border:0}`; `>svg{color:var(--brand)}`; `p{font-size:12px;color:var(--muted)}`; `.status{margin-left:auto}`; `.grow{overflow-wrap:anywhere}`; `h3{font-size:14px}`; ≤720 `flex-wrap:wrap` |
| `.result` | `display:grid; grid-template-columns:210px minmax(0,1fr) auto; gap:22px; align-items:center; border-bottom:1px solid var(--line); padding:24px 0`; ≤720 `grid-template-columns:110px minmax(0,1fr); gap:13px; padding:20px 0; align-items:start`; `.result>.icon-btn{display:none}`; `.result .flex{flex-wrap:wrap;gap:5px}` |
| `.result h3` | `font-size:17px`; ≤720 `14px` |
| `.timestamp` | `color:var(--brand); background:var(--brand-soft); border-radius:5px; padding:6px 9px; font-size:12px; min-height:36px; display:inline-flex; align-items:center; gap:5px`; `svg{width:13px;height:13px}`; ≤720 `font-size:11px; min-height:44px; padding:6px 8px; min-width:44px` |
| `.match` | `font-size:12px; color:var(--green); display:inline-flex; align-items:center; gap:5px`; `svg{height:14px;width:14px}`; `.result .match` ≤720 `font-size:11px` |
| `.note` | `font-size:12px; color:var(--muted); display:flex; align-items:center; gap:8px; padding:12px 0`; `svg{width:16px;height:16px}`; ≤720 `font-size:11px` |
| `.error-msg` | `font-size:13px; color:var(--red); background:var(--soft); padding:12px; border-radius:8px; margin-top:15px` |
| `.inline-message` | `padding:14px 18px; background:var(--brand-soft); border-radius:10px; margin-bottom:20px; color:var(--brand); font-size:13px` |
| `.detail-grid` | `1fr 1fr`, `gap:18px`, `margin:25px 0`; `span{display:block;font-size:12px;color:var(--muted)}`; `strong{font-size:13px;font-weight:550}`; ≤720 `gap:13px` |
| `.steps` | `display:grid; gap:15px; border-top:1px solid var(--line); padding-top:20px`; `>div{display:flex;gap:12px;align-items:center;font-size:13px}`; `svg{color:var(--brand);width:18px;height:18px}` |
| `.theme-option` | `padding:10px; border:1px solid var(--line); border-radius:10px; text-align:left; font-size:12px`; `.active{border-color:var(--brand);color:var(--brand)}`; ≤720 `padding:7px` |
| `.chapter` | `display:flex; width:100%; gap:12px; align-items:center; text-align:left; border-radius:9px; padding:11px 10px; min-height:58px`; `:hover,.active{background:var(--brand-soft);color:var(--brand)}`; `span{font-size:12px;min-width:44px;tabular-nums;color:var(--muted)}`; `strong{font-size:13px;font-weight:500}` |
| `.description` | `font-size:14px; color:var(--muted); line-height:1.9; max-width:65ch`; ≤720 `font-size:13px` |
| `.player-center` | `position:absolute; left:50%; top:45%; transform:translate(-50%,-50%); z-index:1; border-radius:50%; background:#10192377; width:66px; height:66px; display:grid; place-items:center`; `:active{transform:translate(-50%,-50%)}`; `svg{width:30px;height:30px;fill:#fff2}`; ≤720 `53×53px` |
| `.player-controls` | `position:absolute; z-index:2; bottom:8px; left:18px; right:18px`; ≤720 `left:9px; right:9px`; `.flex{gap:4px;font-size:11px}`; `.icon-btn{color:white}`; `.grow{padding-left:5px;tabular-nums}`; ≤720 `.grow{font-size:10px}`, `.flex{gap:0}`, `.icon-btn{width:44px;min-height:44px}` |
| `.player-demo` | `position:absolute; top:14px; left:15px; background:#101923aa; padding:3px 9px; border-radius:4px; font-size:10px; z-index:1` |
| `.watch-progress .track` | `height:3px; background:#ffffff4a; border-radius:2px; overflow:hidden`; `span{display:block;background:#fff;height:100%}`; `small{display:block;color:#ecf0f4;font-size:10px;margin-top:7px}` |
| `.feature:after` | `background:linear-gradient(90deg,#0d1b2da6,transparent 95%),linear-gradient(0deg,#0b192dde,transparent 85%)` |
| `.feature-top` | `position:absolute; top:19px; left:22px; z-index:1; display:flex; align-items:center; gap:6px; font-size:11px; background:#182a3c66; padding:5px 9px; border-radius:5px`; `svg{width:13px;height:13px}` |
| `.feature-content` | `position:absolute; z-index:1; bottom:25px; left:28px; right:28px`; `>p{font-size:12px;color:#e3eaf1;margin:7px 0 20px}`; ≤1180 `left/right:22px`; ≤720 `bottom:20px; left/right:21px` |
| `.continue-item` | `display:flex; flex-direction:column; background:var(--surface); border-radius:12px; overflow:hidden; position:relative`; `.info{display:flex;align-items:center;gap:8px;padding:10px 14px}`; `.mini-progress{position:absolute;bottom:0;left:0;height:2px;background:#2463eb}`; `.thumb:after{content:"";position:absolute;inset:50% 0 0;background:linear-gradient(transparent,#0007)}`; ≤720 `.info{padding:10px;gap:0}`, `.info .icon-btn{display:none}` |
| `.playlist-item` | `display:flex; gap:10px; align-items:center; padding:12px 0`; `h3{font-size:12px}` (≤720 `13px`); `p{font-size:10px;color:var(--muted);margin-top:4px}` (≤720 `11px`); `.active{color:var(--brand)}` |
| `.demo-controller` | `position:fixed; z-index:40; bottom:20px; right:20px; padding:16px; background:var(--surface); border-radius:12px; box-shadow:var(--shadow); max-width:290px; border:1px solid var(--line)`; `p{font-size:11px;color:var(--muted);margin:7px 0 12px}`; `.tab{font-size:11px;padding:7px;min-height:36px}`; ≤720 `right:12px; bottom:20px (mobile.css); max-width:calc(100% - 24px)`; `.demo-controller .tab{min-height:44px}` |
| `.skip-link` | `position:fixed; top:-100px; left:12px; z-index:200; background:var(--surface); padding:12px`; `:focus{top:12px}` |
| `.login-layout` | `min-height:100dvh; display:grid; grid-template-columns:1.1fr 1fr; background:var(--surface)`; ≤720 `display:block` |
| `.login-art` | `position:relative; color:white; overflow:hidden`; `:after{background:linear-gradient(0deg,#11212fc7,transparent)}`; `>div{position:absolute;z-index:1;bottom:65px;left:55px;right:35px}`; ≤720 `height:220px`, `>div{left:28px;bottom:27px}` |
| `.login-form` | `padding:45px; display:flex; flex-direction:column; justify-content:center; max-width:480px; width:100%; margin:auto`; `.brand{padding:0;margin-bottom:40px}`; `>p{color:var(--muted);margin:10px 0 18px}`; `.btn{width:100%;margin-top:10px}`; ≤720 `padding:30px 28px; .brand{margin-bottom:26px}` |

---

## 6. Typography

### 6.1 Font stack

Declared once, on `:root`:

```css
font-family:"Segoe UI","PingFang SC","Microsoft YaHei",sans-serif;
font-synthesis:none;
```

`body` does **not** re-declare `font-family`, so everything inherits `:root`.
Base text: `body{font-size:14px; line-height:1.6}` (re-stated as `14px` in the ≤720 block, i.e. unchanged).
Form controls inherit via `button,input,select,textarea{font:inherit}`.
There is no second font family and no webfont (`@font-face`) anywhere.

### 6.2 Complete `font-size` value set used

```
9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 30, 32, 34, 40 (px)
```

### 6.3 Complete `font-weight` value set used

```
400, 500, 550, 600, 650, 700
```

(Note the two non-standard weights `550` and `650` — they are used deliberately and must be kept.)

### 6.4 Size / weight / line-height per usage

| Usage (selector) | Desktop `>720px` | `≤720px` | `≤359px` |
|------------------|------------------|----------|----------|
| `body` (base text) | `14px` / `400` / `1.6` | `14px` / `400` / `1.6` | = |
| `h1` | `28px` / `650` / `1.35`, `letter-spacing:-.03em` | `25px` / `650` / `1.35` | `.page-head h1` `23px` |
| `h2` | `19px` / `650` / `1.4`, `letter-spacing:-.02em` | `18px` / `650` / `1.4` | = |
| `h3` | `16px` / `600` / inherited `1.6` | `16px` / `600` | = |
| `small` | `12px` / inherited | `12px` | = |
| `.page-head p` | `12px` / `400` / `1.6`, `color:var(--muted)`, `margin-top:7px` | `12px`, `margin-top:5px` | = |
| `.page-head .date-chip` | `12px` / `400` / `1.6` | hidden | hidden |
| `.section-head .sub` | `12px` / `400` | hidden | hidden |
| `.section-head .text-link` | `12px` / `400`, `color:var(--muted)` | `12px`, `min-height:44px` | = |
| `.brand` | `22px` / `700` / `1.6`, `letter-spacing:-.8px` | `20px` (from ≤1180) | `18px` for `.mobile-brand`; `20px` inside `.mobile-top` |
| `.brand-sub` | `11px` / `400`, `letter-spacing:1px` | hidden | hidden |
| `.nav-label` | `11px` / `400` | — (sidebar hidden) | — |
| `.nav-link` | `14px` (inherited) / `500`; `.active` `600` | — | — |
| `.nav-link small` | `11px` / `400` | — | — |
| `.account strong` / `small` | `13px` / `650` · `10px` / `400` | — | — |
| `.prototype-tag` | `11px` / `400` | hidden (`≤1180`) | hidden |
| `.storage` | `11px` / `400` | — | — |
| `.btn` | inherited `14px` / `550` | `14px` / `550` | = |
| `.top-actions .btn` | `13px` / `550` | hidden | hidden |
| `.text-link` | `13px` / `400` | `13px` | = |
| `.tab` | `13px` / `400`; `.active` `600` | `12px`; `.mobile-content .tab` `12px` (inherited from `≤720`) | = |
| `.tab` inside `.settings-nav` | `13px` | `13px` | `13px` (`.settings-nav .tab{font-size:13px}` in the ≤720 block) |
| `.select` (native) | `13px` | `12px` | = |
| `.select-trigger` | `13px` / inherited `400` | `13px` | = |
| `.select-option` | `13px` / `400` (selected `550`) | `14px` | = |
| `.option-mark` | (icon) | — | — |
| `.global-search input` | `13px` / `400` | hidden | hidden |
| `.global-search kbd` | `11px` / `400` | hidden | hidden |
| `.search-box input` | `16px` / `400` | `14px` | = |
| `.search-hints button` | `12px` / `400` | `12px` | = |
| `.field` (label) | `13px` / `400`, `color:var(--muted)` | `13px` | = |
| `.field input`, `.field textarea` | inherited `13px` / `400` | = | = |
| `.mobile-search-form input` | — | `15px` | = |
| `.mobile-top .mobile-search-form input` | — | `14px` | = |
| `.drop-zone input` | `12px` | `12px` | = |
| `.media-card h3` | `14px` / `550` / `1.6` | `14px` / `550` | = |
| `.media-card p` | `12px` / `400` | `11px` / `400` | = |
| `.card-tag` | `9px` / `400` | `9px` | = |
| `.duration` | `10px` / `400`, `font-variant-numeric:tabular-nums` | `10px` | = |
| `.mobile-video h3` | — | `14px` / `400` / `1.5` | = |
| `.single-column .card-body h3` | `22px` / `600` / `1.4`, `letter-spacing:-.02em` | `18px` | `18px` |
| `.single-column .card-meta` | `13px` / `400` | `12px` | `11px` |
| `.single-column .card-description` | `15px` / `400` / `1.8` | `14px` / `1.7` | = |
| `.collection h3` | `17px` / `550` | `20px` | = |
| `.collection p` | `12px` / `400` | `12px` | = |
| `.collection-banner p` | size inherited (`14px` from `body`); rule sets only `color:#e1e8ef; margin:8px 0 16px` | `12px` | = |
| `.continue-item h3` | `13px` / `400` | `13px` | = |
| `.continue-item p` | `12px` / `400` | `11px` | = |
| `.task-row` (text) | `13px` / `400` | `13px` | = |
| `.task-row.table-head` | `11px` / `400` | hidden | hidden |
| `.task-name strong` | `14px` (inherited) / `550` | `14px` / `550` | `13px` (`.task-row .task-name strong`) |
| `.task-name small` | `12px` / `400` | `11px` | = |
| `.task-target` | inherited | `12px` | = |
| `.status` | `12px` / `400` | `11px` | = |
| `.table-end` | `12px` / `400` | `10px` | = |
| `.task-stats > div` / `b` / `span` | `13px` / `400` · `22px` / `600` · `13px` muted | `12px` · `20px` · `12px` | = |
| `.result h3` | `17px` / inherited | `14px` | = |
| `.result p` | `13px` / `400` | `12px` | = |
| `.result .match` | `12px` / `400` | `11px` | = |
| `.timestamp` | `12px` / `400` | `11px` | = |
| `.source-row h3` | `14px` | `14px` | = |
| `.source-row p` | `12px` / `400` | `12px` | = |
| `.source-strip h3` | `16px` (`h3`) | `14px` | = |
| `.source-strip p` | `12px` / `400` | `12px` | = |
| `.note` | `12px` / `400` | `11px` | = |
| `.setting-row h3` | `14px` / `550` | `14px` | = |
| `.setting-row p` | `12px` / `400`, `max-width:60ch` | `12px` | = |
| `.settings-section > .muted` | `13px` | `13px` (`.mobile-content …{font-size:13px}`) | = |
| `.profile-head p` | `13px` / `400` | `13px` | = |
| `.detail-grid span` / `strong` | `12px` / `400` · `13px` / `550` | = | = |
| `.theme-option` | `12px` / `400` | `12px` (`.mobile-content .theme-option{font-size:13px}`) | = |
| `.placeholder`/`input::placeholder` | `color:var(--muted); opacity:1` | = | = |
| `.note` in login form | `11px` | `11px` | = |
| `.player-title h1` | `23px` / `650` | `22px` | = |
| `.player-title p` | `12px` / `400` | `12px` | = |
| `.description` | `14px` / `400` / `1.9`, `max-width:65ch` | `13px` / `1.9` | = |
| `.chapter span` / `strong` | `12px` / `400` · `13px` / `500` | = | = |
| `.playlist-item h3` / `p` | `12px` · `10px` | `13px` · `11px` | = |
| `.player-controls .flex` / `.grow` | `11px` / `400` (grow `tabular-nums`) | `10px` | = |
| `.player-demo` | `10px` | `10px` | = |
| `.watch-progress small` | `10px`, `color:#ecf0f4` | = | = |
| `.feature-content h2` | `32px` / `550`, `letter-spacing:.06em`, line-height `1.4` (`h2`) | `30px` | `27px` |
| `.feature-content > p` | `12px`, `color:#e3eaf1` | `11px` | = |
| `.feature .btn` | `13px` / `550` | `13px`, `min-height:44px` | = |
| `.feature-top` | `11px` | `11px` | = |
| `.demo-link` | `10px` | `10px`, `min-height:44px` | = |
| `.login-art h1` | `40px` / `650` / `1.55`, `letter-spacing:.04em` | `26px` | = |
| `.login-art p` | `14px`, `color:#e4e9ed` | `12px` | = |
| `.mobile-top h1` | — | `16px` / `600`, nowrap + ellipsis | = |
| `.mobile-channels a` | — | `15px` | = |
| `.mobile-menu a` | — | `14px` | = |
| `.mobile-settings a` | — | `15px` | = |
| `.bottom-nav a, button` | — | `10px` | = |
| `.mobile-job-name` | — | `15px` / `400` / `1.5` | = |
| `.mobile-failure` | — | `12px` / `1.6` | = |
| `.mobile-result h3` / `details` | — | `16px` · `13px` | = |
| `summary` | — | inherited `14px`; `.mobile-player summary{font-size:14px;font-weight:500}` | = |
| `.empty-state p` / `.mobile-content .empty-state h2` | `14px` (inherited) | `13px` · `19px` | = |
| `dialog h2` | `21px` / `650` | `20px` | = |
| `dialog > p` | `13px` / `400` | `13px` | = |
| `#toast` | `13px` / `400` | `12px` | = |
| `.panel-title` | sets no `font-size` (contains an `h2`/`h3`); `display:flex; align-items:center; gap:10px; margin-bottom:20px` | = | = |
| `.error-msg` / `.inline-message` | `13px` / `400` | = | = |
| `.steps > div` | `13px` / `400` | = | = |
| `.file-picker` | `14px` / `400` | = | = |
| `.file-summary` / `.selected-file` / `.subtle-label` | `12px` / `400` | = | = |
| `.setting-row .select` | `13px` (`12px` ≤720) | `12px`, `max-width:120px` | = |

### 6.5 `mobile.css` typography overrides that beat the `≤720px` rules above

Because `mobile.css` loads last **and** its selectors carry one extra class, these win inside
`.mobile-content` / `.mobile-*` containers:

| Selector | Value | Beats |
|----------|-------|-------|
| `.mobile-content .setting-row h3` | `font-size:15px` | `.setting-row h3` 14px |
| `.mobile-content .setting-row p` | `font-size:13px; line-height:1.6` | `.setting-row p` 12px |
| `.mobile-content .settings-section > .muted` | `font-size:13px; margin:4px 0 20px` | `.settings-section>.muted` 13px |
| `.mobile-content .theme-option` | `font-size:13px; min-width:0` | `.theme-option` 12px |
| `.mobile-content .section-head h2` | `font-size:16px` | `h2` 18px |
| `.mobile-content .profile-head h1` | `font-size:18px` | `.profile-head h1` 24px → `h1` 25px |
| `.mobile-content .empty-state h2` | `font-size:19px` | `h2` 18px |
| `.mobile-content .collection h3` | `font-size:14px; font-weight:500` | `.collection h3` 20px |
| `.mobile-content .collection p` | `font-size:12px; margin-top:5px` | — |
| `.mobile-content .note` | `font-size:12px` | `.note` 11px |
| `.mobile-content .batch-bar` | `font-size:12px` | `.batch-bar` inherited 14px |
| `.mobile-content .empty-state` | `padding:40px 12px` | `.empty-state` `60px 15px` |
| `.mobile-content .panel` | `padding:16px` | `.panel` 19px |
| `.mobile-content .page-actions` | `display:flex; justify-content:flex-end; margin-bottom:12px` | — |
| `.mobile-content .section-head` | `margin:18px 0 12px` | `.section-head` `26px 0 14px` |
| `.mobile-content .settings-section` | `border:0; padding:0; background:none; box-shadow:none`; `> h2{display:none}` | — |

---

## 7. Focus, touch targets and reduced motion

### 7.1 Focus-visible rules (complete)

| Selector | Declaration |
|----------|-------------|
| `a, button, input, select, textarea` | `outline-offset: 4px` |
| `:focus-visible` (global) | `outline: 2px solid var(--brand)` |
| `.global-search:focus-within`, `.search-box:focus-within` | `outline: 2px solid var(--brand); outline-offset: 3px` |
| `.mobile-search-form:focus-within` | `outline: 2px solid var(--brand); outline-offset: 2px` |
| `.select-trigger:focus` | `outline: none` |
| `.select-trigger:focus-visible` | `outline: 2px solid var(--brand); outline-offset: 3px` |
| `.select-trigger.pointer-focus` | `outline: none!important` (mouse-selected; keeps keyboard ring) |
| `.media-select > .selector:focus-visible + .selection-box` | `outline: 2px solid var(--brand); outline-offset: 4px` |
| `.player-controls input[type=range]:focus-visible` | `outline: 2px solid #80a8ff; border-radius: 4px` |
| `.switch[aria-checked=true]:focus-visible` | `outline-offset: 5px` |
| `.field input:focus` | `border-color: var(--brand)` (no ring) |
| `.global-search input` | `outline: none!important` (ring moves to the wrapper) |
| `.search-box input` | `outline: none` (ring moves to the wrapper) |
| `.skip-link:focus` | `top: 12px` (slides into view from `top:-100px`) |

Also: `.media-card:focus-within .cover-play{opacity:1}` (focus reveals the play overlay).

### 7.2 Touch-target sizes (44px system)

`44px` is the recurring minimum. Complete inventory:

| Element | Target size |
|---------|-------------|
| `.icon-btn` | `44×44` |
| `.btn` | `min-height:44px` at ≤720 (42px base); `.top-actions .btn` 38px base |
| `.nav-link` | `min-height:44px` (48px at 721–900) |
| `.text-link`, `.back`, `.section-head .text-link`, `.demo-link` (≤720) | `min-height:44px` |
| `.tab` | `min-height:40px` base → `44px` at ≤720 |
| `.chapter` | `min-height:58px`; `.chapter span{min-width:44px}` |
| `.field input`, `.field textarea` | `min-height:44px` |
| `.select-trigger` | `min-height:44px`, `min-width:125px` (110px ≤720) |
| `.select-option` | `min-height:42px` base → `44px` ≤720 |
| `.file-picker` | `min-height:44px` |
| `.media-select` + `.selector` | `44×44` |
| `.media-card .cover` | `min-height:44px` at ≤720 |
| `.card-more` | `38×38` base → `44×44` ≤720 |
| `.view-toggle button` | `min-width:44px`, `min-height:40px` base → `height/min-height:44px` ≤720 |
| `.timestamp` | `min-height:36px` → `44px` and `min-width:44px` ≤720 |
| `.search-hints button` | `min-height:36px` → `44px` and `min-width:44px` ≤720 |
| `.switch` | visible `42×24`; hit area `:before{inset:-10px 0}`; ≤720 the element itself is `min-width:44px; height:44px` |
| `.player-controls .icon-btn` | `44px` wide / `min-height:44px` ≤720 |
| `.player-controls input[type=range]` | `height:44px` |
| `.modal-head > .icon-btn` | `min-height:44px` |
| `.mobile-top .btn`, `.mobile-top .avatar`, `.mobile-top .mobile-search-form`, `.mobile-search-form .icon-btn` | `min-height/height:44px`, avatar `44×44` |
| `.bottom-nav a, .bottom-nav button` | `min-height:50px; min-width:44px` |
| `.mobile-channels a` | `min-height:44px; min-width:44px` |
| `.mobile-menu a` | `min-height:52px`; `.mobile-menu-extra .btn` / `.mobile-panel-actions .btn` / `.mobile-sheet .tab` / `.demo-controller .tab` `44px` |
| `.mobile-settings a` | `min-height:62px` |
| `.mobile-job-name`, `.mobile-job .btn`, `.mobile-result .timestamp`, `summary` | `min-height:44px` |
| `.task-name`, `.task-row > button:last-child` | `min-height:44px` ≤720 |
| `.page-actions .btn` | `min-height:44px` ≤720 |
| `.single-column .card-actions > .btn` / `> .icon-btn` | `min-height:44px` (icon-btn `width:44px`) |
| `.more-grid a` | `min-height:84px` ≤720 |

### 7.3 Reduced motion

Two independent mechanisms:

1. **User/Setting driven (JS toggles a class on `<html>`)** — implemented in `app.js` from the
   "reduce-motion" demo switch:
   ```css
   .reduce-motion *{animation:none!important;transition:none!important}
   ```
2. **OS preference** — always active, independent of the class:
   ```css
   @media(prefers-reduced-motion:reduce){
     *,*:before,*:after{animation:none!important;transition:none!important;scroll-behavior:auto!important}
   }
   ```

A React port should keep both and must additionally neutralise the JS-driven playback
animation logic (`app.js` otherwise keeps updating `--played` and re-rendering the progress bar).

### 7.4 Miscellaneous global rules relevant to rendering

```css
*{box-sizing:border-box}
img{display:block;width:100%;height:100%;object-fit:cover}
svg{width:20px;height:20px;flex-shrink:0;fill:none;stroke:currentColor;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round}
a{color:inherit;text-decoration:none}
::selection{color:white;background:#2463eb}
*{scrollbar-width:thin;scrollbar-color:#9aa8ba66 transparent}
.hidden{display:none!important}
.muted{color:var(--muted)}
```

---

## 8. Override appendix — values that differ from a naive read

These are the cases where reading top-to-bottom gives the wrong answer.

| Selector / property | Naive value | **Effective value** | Why |
|---------------------|-------------|---------------------|-----|
| `.media-card p` `font-size` | `11px` (base) then `10px` (≤720) | **`12px` desktop, `11px` ≤720** | late non-media block sets `12px`; a later `≤720` block resets `11px` |
| `.continue-item p` `font-size` | `11px`, then `10px` ≤720 | **`12px` desktop, `11px` ≤720** | same pattern |
| `.continue-item h3` `font-size` | `13px`, then `12px` ≤720 | **`13px` at every width** | later `≤720` block sets `13px` |
| `.media-card h3` `font-size` | `14px`, then `13px` ≤720 | **`14px` at every width** | later `≤720` block sets `14px` (padding-right stays `24px`) |
| `.source-strip p` `font-size` | `12px`, then `11px` ≤720 | **`12px` at every width** | late non-media block resets `12px` |
| `.section-head .text-link` `font-size` | `12px`, then `11px` ≤720 | **`12px` at every width** (but `min-height:44px` at ≤720) | late non-media block resets `12px` |
| `.collection p` `font-size` | `11px` | **`12px` at every width** | late non-media block |
| `.page-head p` `font-size` | `13px` | **`12px` at every width** (`margin-top` 7px → 5px ≤720) | late non-media block |
| `.task-name small` `font-size` | `11px`, then `10px` ≤720 | **`12px` desktop, `11px` ≤720** | late non-media block + later `≤720` block |
| `.task-name strong` `font-size` | `12px` ≤720 | **`14px` ≤720; `13px` at ≤359** | later `≤720` block sets `14px`; `≤359` sets `.task-row .task-name strong{font-size:13px}` (higher specificity) |
| `.setting-row h3` / `p` | `13px` / `11px` ≤720 | **`14px` / `12px` ≤720** | later `≤720` block resets both |
| `.result p` `font-size` | `11px` ≤720 | **`12px` ≤720** | later `≤720` block |
| `.result .match` `font-size` | `10px` ≤720 | **`11px` ≤720** | later `≤720` block |
| `.page-foot` `font-size` ≤720 | `10px` | **`11px`** | later `≤720` block |
| `.view-toggle button` `width` ≤720 | `44px` (`styles.css`) | **`auto`** (with `min-width:44px`) | `controls.css`'s non-media `width:auto` is later in file order; `height:44px` and `min-height:44px` still give 44px |
| `.view-toggle button` `height` desktop | `34px` | **used height 40px** | `controls.css` `min-height:40px` beats `height:34px` |
| `.switch` background ≤720 | `#a0a9b7` / `#2463eb` | **`transparent!important`** on `.switch`; the visible track is `.switch:before{inset:10px 0;background:#a0a9b7}` and `[aria-checked=true]:before{background:#2463eb}` | `!important` + pseudo-element redesign for a 44px hit area |
| `#toast` `bottom` ≤720 | `86px` (`styles.css`) | **`20px`** | `mobile.css` loads last |
| `.demo-controller` `bottom` ≤720 | `86px` (`styles.css`) | **`20px`** | `mobile.css` loads last |
| `.single-column .media-select` inside `.mobile-content` | `top/left:10px` | **`top/left:6px`** | `.mobile-content .media-select` equal specificity, later file |
| `.mobile-brand` ≤359 | `18px` | **`18px`**, except inside `.mobile-top` where `.mobile-top .brand{font-size:20px}` wins (higher specificity) | `mobile.css` |
| `.top-actions .icon-btn` ≤720 | `42px` | **`44px`** | later `≤720` block |
| `.player-controls input[type=range]` `height` | `44px`; `styles.css` says `24px` and `20px` at ≤359 | **`44px` at every width** | `controls.css` declares `height:44px` (non-media and ≤720) after `styles.css`; the `≤359px` `height:20px` never wins |
| `.task-row > button:last-child` `font-size` ≤720 | `12px` | **`13px`** | later `≤720` block |
| `.sidebar` padding ≤720 | `25px 12px 16px` | irrelevant — `display:none` | — |
| `--side` ≤720 | `190px` (≤1180 rule) | **`0px`** | narrower media block later in file |

### 8.1 Hard-coded colors that do **not** follow the theme

These use literal values instead of tokens, so they look identical in light and dark mode —
reproduce exactly if pixel parity is the goal, but flag them as dark-mode risks:

| Rule | Literal |
|------|---------|
| `.btn.primary` | `background:#2463eb; color:#fff` |
| `.bottom-nav .upload-nav svg` | `background:#2463eb; color:#fff` |
| `.switch[aria-checked=true]` (base) and `.switch[aria-checked=true]:before` (≤720) | `background:#2463eb` |
| `::selection` | `background:#2463eb` |
| `.continue-item .mini-progress` | `background:#2463eb` |
| `.feature`, `.feature > img` overlay colors | `#23313e`, `#0d1b2da6`, `#0b192dde`, `#182a3c66`, `#e3eaf1`, `#ecf0f4` |
| `.collection` / `.collection:after` | `#34465b`, `#0a1722c9`, `#eef0f3` |
| `.player-screen` / `:after` | `#101721`, `#070e1eed`, `#10192377`, `#101923aa`, `#ffffff4a`, `#81aaff`, `#80a8ff` |
| `.duration` / `.single-column .duration` | `#101923b3`, `#0e172aca` |
| `.card-tag` | `background:#fffef0; color:#303c4d` |
| `.avatar` | `background:#e6edfb; color:#43649a` |
| `.storage-track span` | `#7d9ecb` |
| `.theme-preview*` | `#f2f4f8, #fff, #dce6fa, #111a28, #293244, #3d5277` |
| `dialog::backdrop` | `#111c2d70` |
| `.select` chevron data-URI | `stroke='%23657184'` |
| `.window scrollbar` | `scrollbar-color:#9aa8ba66 transparent` |
| `.select-menu` shadow | `#13243c26` (has a dark override) / `#0007` |
| `#toast` shadow | `#0002` |

---

## 9. Implementation checklist (React + TypeScript)

1. Port `:root` and `:root[data-theme=dark]` **verbatim** (§1.1/§1.2) into a global stylesheet;
   add *new* spacing/radius/motion/z-index tokens only as aliases of the exact values in §5.
2. Recreate the three stylesheets' load order semantics; if you consolidate into one file, keep the
   §8 override table as the source of truth for final values.
3. Implement the theme controller exactly as §2 (three states, live `matchMedia`, meta theme-color,
   `data-theme` always set).
4. Keep `550`/`650` font weights, `1.7` SVG stroke width, `tabular-nums` on time/progress text.
5. Keep every `44px` touch target in §7.2 — they are the accessibility contract of the prototype.
6. Keep both reduced-motion mechanisms, including the `.reduce-motion` root class.
7. Reproduce `.select-menu { position: fixed; z-index: 120 }` with floating positioning and
   `aria-expanded`/`aria-selected`/`aria-disabled`/`.highlighted`, since the CSS depends on those
   attribute selectors.
8. `--played` is **not** defined in CSS; it is written by JS on the range input
   (`element.style.setProperty('--played', '<0-100>%')`) and consumed by
   `::-webkit-slider-runnable-track{background:linear-gradient(to right,#80a8ff var(--played,0%),#ffffff5c var(--played,0%))}`.
   The React port must supply it too (or compute the track gradient directly).
