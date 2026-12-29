# Architecture

## Overview

Three parts: the Mac app records and acts on one Mac, the server holds every Mac's data
and serves it, and the CLI and web app read it.

```
Nexus.app (each Mac)                 services/server (devcloud)               readers
  pomodoro, tracker, settings  ──sync──▶ records per user ──▶ day summaries ──▶ cli/ (nexus), web app (/app)
  in nexus.db (SQLite)        ◀──────── (last write wins)                 └──▶ /export → sonar → intake raw
```

The app is one process: status item, popover, main window, palette panel, and the
background services. It is an `LSUIElement` app (no Dock icon) that becomes `.regular` while
the main window is open. Opening Nexus while it runs (Raycast, Spotlight, Finder, `open -a
Nexus`) reaches `applicationShouldHandleReopen`, which shows the main window.

- **Platform**: macOS 13.0+. SwiftUI for content, AppKit where SwiftUI cannot express it
  (NSPanel palette, NSStatusItem with a drop target, NSPopover). No `MenuBarExtra`: it
  hides the status button (needed for drops) and re-renders the label on every 1 Hz
  pomodoro tick (SADR-002).
- **State**: `ObservableObject` services owned by `AppEnvironment`; views read them and
  call their methods. No IPC.
- **Persistence**: one GRDB SQLite database, `nexus.db`, for pomodoro, tracker, uploader
  history, and settings.

## Target Layout

`project.yml` (XcodeGen) declares the app target `Nexus`, the hosted test bundle
`NexusTests`, and the local package `Packages/NexusSync` (sync logic, tested on Linux).

```
Nexus/
├── App/            NexusApp (@main NexusMain; bare under XCTest), AppDelegate (status item, popover), AppEnvironment (services)
├── Core/           Paths, Logger, Config (settings in nexus.db), ConfigSchema (AppConfig), Permissions,
│                   Notifications, HotKey (Carbon), URLScheme (nexus://), CommandRegistry, Database/ (GRDB, migrations)
├── Features/
│   ├── Pomodoro/   PomodoroService (state machine), PomodoroRepository, commands, popover and edit views
│   ├── Stats/      pomodoro stats and activity calendar
│   ├── Tracker/    TrackerService (poll, merge), ActiveAppProbe (AX), ContextEnricher, IdleDetector, TrackerRepository, views
│   ├── Memory/     MemoryWatchService (pressure source, 10 s samples), MemorySampler (proc_pid_rusage), NotifyGate, MachineEventLog
│   ├── Uploader/   UploaderService, ImageCompressor (ImageIO), GitHubUploader, status-item drop view, views
│   ├── Palette/    PaletteController, PalettePanel (NSPanel), PaletteSearch, PaletteView
│   ├── Settings/   one form per tab, Sync tab
│   ├── Sync/       SyncConnection (sync.json), SyncCoordinator (owns NexusSync's SyncEngine)
│   └── MainWindow/ window controller, routes, sidebar
└── Resources/      Assets.xcassets, Info.plist
```

## App Lifecycle

```
NexusMain.main()                    under XCTest: bare NSApplication, nothing below
AppDelegate.applicationDidFinishLaunching
  Log.writeLaunchBanner()
  AppEnvironment.init                open nexus.db (migrations), build services
  status item + popover
  AppEnvironment.bootstrap()
    attach main window and palette   synchronous, before any await
    config.bootstrap()               settings from nexus.db (imports a legacy config.json once)
    pomodoro, tracker, uploader, memory watch bootstrap
    register commands, install nexus:// handler and the palette hotkey
    sync.start()
```

## Data Layout

Keyed by the bundle id `site.easonsi.nexus` (frozen: Accessibility grants and backups
follow it), resolved through `FileManager` (SADR-015):

| Kind | Location | Contents |
|---|---|---|
| User data | `~/Library/Application Support/site.easonsi.nexus/` | `nexus.db` (+ `-wal`, `-shm`): records and the `settings` table; `sync.json` (this Mac's sync connection, mode 0600) |
| Regenerable | `~/Library/Caches/site.easonsi.nexus/` | `uploader-thumbnails/` |
| Logs | `~/Library/Logs/site.easonsi.nexus/` | `main.log` + 4 rotated generations; `beta-update.log` on beta Macs |
| baton events | `~/.baton/machine-events/` | memory-pressure episodes as JSONL, in baton's format, 7 days (`memory.md`) |
| UI state | `~/Library/Preferences/site.easonsi.nexus.plist` | window frame autosave |

Settings are rows (`settings`: dotted key → JSON), the same keys sync uses; there is no
config file to hand-edit. Change them in Settings or with `nexus config set` (through the
server). A `config.json` from v1.3.1 or earlier is imported on first launch and renamed
`config.json.imported`.

## Logging

OSLog (subsystem `site.easonsi.nexus`, categories `pomodoro`, `tracker`, `uploader`,
`palette`, `app`, `config`, `sync`) and a file mirror at `main.log` (5 MB × 4). Each
launch writes `===== Launched Nexus vX.Y.Z (build N, pid=P) =====`.

## Permissions (`Core/Permissions.swift`)

| Permission | Asked when |
|---|---|
| Accessibility | The tracker starts enabled but untrusted: the system prompt on Open Settings, one reminder after 10 min until granted (`tracker.md`) |
| Notifications | First notification |
| Apple Events, per browser | First URL read from that browser |

## Distribution

- `scripts/build-mac.sh`: `xcodebuild archive` (Release, `arm64 x86_64`), export, sign,
  DMG. Fails on a broken signature or a missing architecture.
- Signing: CI signs with a stable self-signed identity (SADR-018), to preserve the
  signing identity across upgrades; local builds are ad-hoc. No Developer ID, no
  notarization; the cask strips quarantine.
- CI (`.github/workflows/build.yml`), on every push to `main` and pull request: unit tests
  (`ci-checks.sh unit`), build, launch check, DMG check. A push to `main` replaces the
  `nexus-beta` pre-release and the `nexus@beta` cask; a `nexus-v*` tag publishes a release
  and the `nexus` cask. On a Mac, `scripts/beta.sh install` follows the beta.
- Tests: `NexusTests` (XCTest) is hosted in Nexus.app, which starts no services under
  XCTest, so the suite never touches the user's data. It covers pure logic and the
  settings store on an in-memory database.


## Permissions and updates

SADR-018 uses the same designated requirement for stable and rolling beta builds. The bundle ID alone is insufficient. A local ad-hoc build ties identity to the code hash, which changes across builds. Alternating that build with the cask can invalidate grants. The publishing DMG check and scripts/install-local.sh both run scripts/verify-install-identity.sh against the mounted app before publication or replacement. A missing signing secret or mismatched certificate blocks publication. A planned identity change requires explicit migration.

1. On each new Mac enroll once with scripts/beta.sh install. The user agent checks the tap every ten minutes. Keep signing material in CI. Keep the local transcription runtime separate on each machine.
2. Push changes to main. Check that the nexus-beta tag points at the intended commit and the cask version has advanced before forcing scripts/beta.sh update. Verify the installed cask version and run scripts/verify-install-identity.sh /Applications/Nexus.app. If the release is delayed, keep the existing app. If an earlier local install replaced an up-to-date cask, reinstall the signed cask once.
3. Per user and Mac, grant only needed privileges. Tracker uses Accessibility. Recording needs Microphone and Screen & System Audio Recording. Grant them to the installed copy in System Settings and reopen if requested. A denied capture offers a link to the relevant pane. A silent app track does not indicate a denied permission.
4. The signing check establishes continuity of identity only. Device policies, revocation and macOS reauthorization can still require user interaction. Never transfer a privacy database between Macs.

## Side-by-side testing (nexus-031)

Use `./scripts/install-lab.sh` for local tests. It builds an ad-hoc Debug copy under `~/Applications/Nexus Lab.app` (flask icon in the menu bar, executable NexusLab, identifier site.easonsi.nexus.lab). Reinstallation asks only Lab to quit. Keep signed Nexus in /Applications. Local rebuilds can require renewed Lab permissions. Use the signed channel to validate update identity.

Lab uses separate Application Support, caches, logs, preferences, database and recording paths. Lab falls back to the primary legacy ASR-eval runtime until it installs its own Speech environment. Summary runtimes are separate. Lab skips background service bootstrap, notification setup, sync, URL registration and global shortcuts. OS audio devices and external apps like WeType are still shared. A running Lab session does not authorize changes to them.

On a beta Mac, place an empty `defer-update-while-running` file beside the installed updater in `~/Library/Application Support/site.easonsi.nexus/` to defer updates until a poll finds the main app closed. Remove the marker to restore automatic restarts. This needs an updated beta.sh in that directory. Do not run beta install merely to deploy local test changes.
