# Product

<!-- impeccable:product-schema 1 -->

## Platform

adaptive

## Users

ImageFind serves people who keep a private video library on a NAS or other self-hosted storage. The primary user is the library owner; household members may browse the same trusted collection without entering a public community.

## Product Purpose

ImageFind makes a large private media library easy to browse, search, resume, and organize. Its defining job is finding an exact moment inside a video from natural-language descriptions, subtitles, OCR, people, and metadata.

## Positioning

ImageFind combines the fast browsing rhythm of a modern mobile video feed with private-library semantics and evidence-backed exact-moment search. It is neither a public social network nor a passive poster wall.

## Operating Context

Users browse on phones, use tablets for longer search and organization sessions, and manage local, WebDAV, or AList-backed media sources. The mobile product must work in light and dark themes and respect iOS and Android safe areas.

## Capabilities and Constraints

- Primary navigation is Home, Search, Add, Library, and Me.
- Search returns videos and exact moments with timestamps and concise evidence.
- Playback supports resume, timeline seeking, subtitle tracks, saved moments, local favorites, and offline caching.
- NAS health, transfers, indexing, models, diagnostics, backup, and API tokens live behind the account/workbench area rather than on Home.
- The current deliverable is an offline high-fidelity HTML/CSS/JavaScript prototype for a future Flutter implementation.
- Mobile design may use backend API capabilities and fields, but must not read or reuse the existing Web frontend or its visual assets.
- Cover imagery is intentionally non-authoritative in this prototype; two simple project-local treatments are sufficient.

## Brand Commitments

- Product name: ImageFind.
- Tone: trustworthy private memories.
- Preserve a Bilibili-like interaction rhythm where it helps scanning and thumb ergonomics, but do not use public-community language or fake social metrics.
- The central Add action uses one solid brand color, never a two-color treatment.

## Evidence on Hand

The prototype contains backend-shaped mock records for videos, collections, people, tags, sources, transfers, jobs, models, and exact-moment search. There is no approved photography, testimonial, public audience metric, or social graph to fabricate.

## Product Principles

1. Private truth over community theater.
2. Reach the remembered moment quickly and show why it matched.
3. Keep everyday browsing calm; move system administration into the workbench.
4. Preserve native safe areas, readable type, and reliable touch targets on every device class.
5. Let tablets become useful workspaces instead of enlarged phones.

## Accessibility & Inclusion

Functional text is at least 14px, metadata is at least 12px, and interactive targets are at least 44pt on iOS or 48dp on Android. Keyboard focus, reduced motion, contrast, safe areas, and text clipping are part of prototype acceptance.
