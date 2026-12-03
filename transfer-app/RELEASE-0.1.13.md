# Independent Android transfer app 0.1.13

The previous public APK, 0.1.12 (10801), was built from
`710bcde4450d5bd89eabc0bab3efb5150c5a3894` on the Android acceptance branch.
That branch and main had diverged, so its package did not contain the later
main-branch interface changes. This release brings the transfer app's Android
background scheduling fixes into main without importing unrelated mobile changes.

## Changes

- Phone file browsing defaults to one pane. A single location picker controls
  the active pane; two-pane browsing remains available on demand and on wide
  screens. Copy and move keep an explicit source and destination.
- Transfers use compact rows with details on demand. Selection mode centralizes
  the pause, resume, retry and delete icons. Narrow screens retain every filter.
- Settings separates connection setup, network shares, transfer preferences,
  storage and application information. About reports the installed version,
  build number and source commit provided by the Android build.
- The UI engine survives Activity recreation, and the worker remains available
  while the application is visible. This preserves navigation and prevents
  secure-storage requests from losing their plugin during resource changes.
  Background job leases still end as soon as their payload work is idle.
  UI refresh polling runs only while the application is resumed, so the retained
  interface cannot repeatedly wake the worker after the user leaves.
- Clearing finished history or deleting a task commits locally without requiring
  network access or starting a payload transfer lease. Downloaded output and
  original user files remain protected unless the corresponding local deletion
  option is explicitly selected.
- Remote temporary-object cleanup uses a separate persistent outbox. It checks
  the original server, account, binding and object identity before deletion,
  pauses when the app is hidden or offline, and cannot reclaim promoted output.
  Storage permission failures remain visible locally instead of reporting a
  misleading network retry. Background maintenance does not inflate transfer
  progress or task counts.

## Verification

The Flutter regression suite covers real phone-width RAR navigation, single- and
dual-pane operations, transfer selection, settings navigation, offline deletion,
legacy task migration, retained downloads, remote cleanup identity and shutdown
cancellation. Native scheduling tests cover lease/stop precedence, LAN and VPN
connectivity, stale network callbacks and interrupted transfers.

`integration_test/transfer_ui_smoke_test.dart` runs the actual Android shell and
worker against its local SQLite database, captures key screens and verifies that
clearing finished history preserves an unfinished task while offline.
When running it with `flutter drive`, pass `--no-start-paused`; the app launches
a second Flutter engine for its worker, which otherwise waits at the debugger's
startup breakpoint. Screenshots are returned in the driver's response data.

Distribution builds target ARM64 only by default. The release verification tool
checks application ID, version, ABI, non-debuggable status, native alignment and
the signing certificate against the previous APK. CI derives a monotonically
increasing version code from Git history and embeds its full source commit.
