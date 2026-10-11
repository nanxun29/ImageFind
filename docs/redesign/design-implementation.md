# Production design implementation

The approved prototype remains the visual authority. The production migration changes presentation, navigation, and reusable controls around real API-backed behavior. It retains business logic and advanced domain settings in App.tsx and keeps styles.css imported for business forms and existing page details.

## Source and cascade

main.tsx imports styles.css, tokens.css, desktop-shell.css, mobile-nav.css, then pages.css. This actual order takes precedence over stale migration comments in individual source files. tokens.css declares the current light/dark colors, type scale, radii, spacing, motion, safe-area values, and overlay levels. desktop-shell.css supplies the grouped desktop shell; mobile-nav.css supplies the 720px shell; pages.css applies approved page presentation and accessible Select/Sheet styles.

MobileShell.tsx measures the visible top bar and channels, selects real tag channels by video count, and exposes management navigation through the avatar sheet. MediaBrowser.tsx fetches paged /videos results, uses API thumbnail URLs, provides grid/single views, and persists each viewport's view independently under imagefind:library-views. Library sorting and source selection persist in sessionStorage. Its single view caps at 960px; titles are 22px on desktop and 18px on mobile. Desktop grid title and metadata/action rows are separate to prevent overlap.

components/ui/Select.tsx retains hidden native form controls under accessible themed combobox/listbox menus. components/ui/Sheet.tsx uses native modal dialogs, responsive geometry, dismissal, and focus restoration. components/ui/DialogAccessibility.tsx adapts legacy business dialogs for accessible modal behavior. App.tsx connects existing search, player, upload, settings, source, tag, collection, and task functionality to these presentations; no new backend feature is implied by this migration.

## Production and review evidence

Production uses real APIs and real thumbnail URLs. Photos and records in review screenshots and UI audit output are isolated test fixtures; they are not a production data source. The shared upload form is a singleton; mobile search prioritizes one match with expandable detail; player introduction folds on mobile; classified settings subroutes preserve advanced controls.

Review evidence includes .impeccable/review/desktop.png and mobile.png, and dist/ui-audit-0.5.50 captures covering both themes and desktop/mobile pages. Menu and single-column checks cover widths 320, 390, 430, 720, 768, and 1440px. The final reviewer disposition is ship: F1 title/action overlap and F2 incorrect delete icon have been resolved, with no open material findings. The detector ran once; its one warning was fixed without a rerun. Automated verification and its final counts are recorded separately in docs/redesign/verification.md; this implementation note does not substitute for those results.
