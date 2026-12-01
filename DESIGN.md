---
name: ImageFind
description: A restrained blue, content-first interface for operating a private media library.
colors:
  brand: "#2463eb"
  brand-soft: "#eaf0fe"
  background: "#f8fafc"
  surface: "#ffffff"
  surface-soft: "#f0f3f7"
  surface-2: "#f7f9fc"
  surface-3: "#eef1f6"
  text: "#182132"
  muted: "#657184"
  line: "#e7ebf0"
  line-strong: "#d6dce5"
  brand-strong: "#1d55d5"
  success: "#18785b"
  warning: "#956119"
  danger: "#b93d4d"
  dark-background: "#10151e"
  dark-surface: "#181f2b"
  dark-surface-soft: "#222c3a"
  dark-surface-2: "#1c2431"
  dark-surface-3: "#26313f"
  dark-text: "#edf2f9"
  dark-muted: "#a0adc0"
  dark-line: "#2b3646"
  dark-line-strong: "#3a4658"
  dark-brand: "#80a8ff"
  dark-brand-soft: "#243653"
  dark-brand-strong: "#9cbaff"
  dark-success: "#7cd7b1"
  dark-warning: "#efc77f"
  dark-danger: "#ff9aa8"
  primary-action: "#2463eb"
  primary-action-hover: "#1d55d5"
  primary-action-text: "#ffffff"
typography:
  headline:
    fontFamily: '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
    fontSize: "28px"
    fontWeight: 650
  title:
    fontFamily: '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
    fontSize: "19px"
    fontWeight: 650
  body:
    fontFamily: '"Segoe UI", "PingFang SC", "Microsoft YaHei", sans-serif'
    fontSize: "14px"
    fontWeight: 400
    lineHeight: 1.6
  label:
    fontSize: "12px"
  tiny:
    fontSize: "11px"
rounded:
  field: "8px"
  button: "9px"
  cover: "10px"
  panel: "12px"
  feature: "14px"
  dialog: "16px"
  pill: "999px"
spacing:
  control-gap: "8px"
  inline-gap: "12px"
  grid-gap: "18px"
  stack-gap: "20px"
  panel-padding: "24px"
components:
  mobile-topbar:
    height: "52px"
    backgroundColor: "{colors.surface}"
  mobile-channel:
    height: "44px"
    textColor: "{colors.muted}"
  mobile-channel-active:
    height: "44px"
    textColor: "{colors.brand}"
  select-trigger:
    backgroundColor: "{colors.surface}"
    textColor: "{colors.text}"
    rounded: "{rounded.button}"
    padding: "10px 13px"
  media-cover:
    backgroundColor: "{colors.surface-soft}"
    rounded: "{rounded.cover}"
---

# Design System: ImageFind

## Overview

**Creative North Star: "The Private Media Console"**

ImageFind feels like a private-media application: content leads, operational state is explicit, and controls remain quiet until needed. A cool neutral canvas and one blue action voice support the media rather than competing with it. Light and dark themes preserve the same semantic roles.

The approved code-led authority is `prototype/web-redesign/index.html` and `prototype/web-redesign/styles.css`. Production carries that direction into real API-backed screens while retaining existing business forms and advanced settings. This document records the built system, not a new visual identity.

**Key Characteristics:**

- Content-first media layouts with grouped desktop navigation.
- One blue action voice and neutral application chrome.
- Responsive re-composition at 720px with top navigation and no fixed bottom bar.
- Accessible selection menus, modal sheets, and at least 44px touch targets.

## Colors

The frontmatter records production values from `frontend/src/tokens.css`. Brand blue identifies actions and selection; cool neutral surfaces distinguish layers without decorative color. The dark theme changes surfaces, text, borders, and semantic tones. Solid primary actions retain the light primary blue and white text in both themes.

**The Semantic Color Rule.** Green means success or healthy activity, amber means caution, and red means failure or destructive action; none is used as decoration.

**The Content Carries Color Rule.** Media covers provide most page color. Application chrome stays neutral so content, state, and actions remain distinct.

## Typography

The system uses the operating-system UI sans stack with Chinese-native fallbacks. Frontmatter sizes describe the reusable token scale; page presentation overrides it where the approved composition calls for a different hierarchy. Production page headings are 30px with a 1.3 line height on desktop and 18px on mobile. Desktop library grid titles are 17px; the centered single-column view uses 22px titles. Mobile media grid titles use 14px, regular weight, and a 1.5 line height; mobile single-column titles use 18px. Duration remains compact on the cover.

Names wrap within their available width. Desktop library titles own a full row; metadata and action controls occupy a separate row so long titles cannot overlap controls. Dense operational data keeps labels and tabular numbers readable rather than shrinking type to fit.

## Layout

Desktop uses an 80px top bar and grouped sidebar around a wide content canvas capped at 1660px. The sidebar is 218px; at 721–900px its navigation centers icons and hides labels while retaining the current sidebar width. Page padding is 32px 40px 28px by default, 28px 26px at widths up to 1180px, and 40px 56px at widths of at least 1600px. The library grid has four desktop columns, three at 721–1000px, and two on mobile. Its single-column view is centered and capped at 960px, with large 16:9 covers.

At 720px and below, the shell uses a 52px top bar plus safe-area inset, followed by a 44px fixed Home / Library / Collections strip on applicable content pages. The home stream begins immediately beneath navigation as two columns of 16:9 covers and compact titles. Secondary screens use their own top title or search composition. There is no fixed bottom navigation. Actual navigation height is measured into `--mobile-nav-height` so page content clears the shell. Very narrow layouts retain three evenly distributed touch targets. Account actions are grouped by records, transfers, and management; upload is available in the library.

**The Recomposition Rule.** At the mobile breakpoint, navigation, filters, administrative controls, and content density re-compose for touch; they do not merely wrap a desktop toolbar.

The production cascade in `frontend/src/main.tsx` is `styles.css` → `tokens.css` → `desktop-shell.css` → `mobile-nav.css` → `pages.css`. Tokens and presentation overrides load after legacy rules. Existing business form CSS remains imported, and existing App business logic continues to serve the advanced functionality. Production migration details live in `docs/redesign/design-implementation.md`.

## Elevation & Depth

Most depth comes from surfaces and dividers. Floating selection menus, modal sheets, and notices use shadows to mark real overlay layers. The token surface shadow is `0 20px 70px #14243c24` in light mode and `0 20px 70px #0008` in dark mode. The token popover shadow is `0 22px 60px #101d342b`, with dark counterpart `0 22px 60px #0009`. The implemented select menu and shared sheet also carry their own local shadows, recorded in the sidecar.

**The Flat-by-Default Rule.** Lists and navigation stay flat; shadow marks a real raised layer.

## Shapes

Reusable field, button, cover, panel, feature, and dialog radii are defined in the frontmatter. Mobile covers deliberately tighten to 5px; mobile bottom sheets use 20px upper corners. Pills belong to compact state and circular forms to avatars and status indicators. Shared selects have 9px trigger corners and 10px menu corners. These local presentation values are documented as implemented exceptions rather than changing the token scale.

## Components

### Navigation and channels

Desktop navigation groups media destinations and management destinations. Mobile top navigation combines brand, search entry, and avatar; the avatar opens management navigation in a modal sheet. Channels include 首页, up to three real tags ordered by descending video count (ties by Chinese name then ID), and 合集. Empty tags are excluded; an empty library does not create sample channels.

### Media browsing

Covers lead; duration sits on the cover and titles remain readable below. Desktop single-column records include description and actions. Mobile single-column records emphasize cover and title. Grid and single-column preferences persist independently for desktop and mobile; library sort and source filters persist in the session. Filters and management controls move into sheets on mobile. Covers use real API thumbnail URLs, and missing artwork gets a neutral placeholder.

### Inputs and selection

Fields use neutral surfaces and borders with a blue focus treatment. The shared custom Select presents a themed combobox and listbox while retaining a hidden native select for form values and validation. Options keep real backend values, grouping, selected state, and disabled state. Arrow keys, Home/End, Enter/Space, Escape, Tab, and character navigation work through the accessible trigger. Menus remain inside the active dialog when applicable and stay within the viewport.

### Sheets and dialogs

The shared Sheet uses a native modal dialog, centers on desktop, and rests at the bottom on mobile. It restores focus to its opener, closes with Escape or a backdrop action, and closes when the mobile breakpoint changes. Legacy business dialogs gain names, modal semantics, focus trapping, and focus restoration through the accessibility adapter. Filter, administration, avatar, and item actions use these existing modal patterns.

### Search, player, upload, and settings

Mobile search shows a compact primary match with expandable supporting detail and sheet-based filters. Mobile player actions retain necessary operations; introduction folds behind a readable summary. Upload opens a single existing upload form. Settings use classified subroutes while preserving advanced controls and domain terminology. Status and failure feedback reflects actual API state; do not invent backend capabilities or progress.

## Do's and Don'ts

### Do:

- **Do** preserve the approved prototype's blue neutral, content-first direction.
- **Do** keep real task state and domain terminology visible where decisions happen.
- **Do** maintain keyboard access, visible focus, and 44px touch targets.
- **Do** keep independent desktop and mobile library view preferences.
- **Do** use real API data and thumbnail URLs in production.

### Don't:

- **Don't** add a fixed mobile bottom bar or delay the initial media stream with decorative content.
- **Don't** use semantic status colors as general accents.
- **Don't** let titles overlap action controls or shrink text to resolve overflow.
- **Don't** ship fixture media, synthetic channels, invented backend actions, or unmeasured progress.
- **Don't** claim legacy business CSS or all App logic has been replaced.

