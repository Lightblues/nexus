# nexus

macOS menu bar toolkit — Pomodoro timer, image uploader, time tracker, command palette.

Native AppKit + SwiftUI single-binary app. The Electron implementation is archived at the `legacy/electron` git tag.

## Quick Reference
- **Install**: `brew install --cask lightblues/tap/nexus`
- **Where**: code is written on devcloud (`/data/projects/app/nexus`); the app builds only on macOS, so every push to `main` is built, launched and DMG-checked by CI on `macos-15` (`gh run watch`, `gh run view --log-failed`) and published as the `nexus@beta` cask, which Macs on `scripts/beta.sh install` pick up within 10 min. SADR-018.
- **Dev on a Mac**: `xcodegen generate && open Nexus.xcodeproj` → ⌘R
- **Build DMG**: `./scripts/build-mac.sh` → `dist/Nexus-<version>.dmg`
- **Test**: `./scripts/ci-checks.sh unit` on a Mac (CI runs it on every push); `services/server`: `npm test`; `Packages/NexusSync`: see `.ea/docs/sync.md`
- **Local testing**: use `./scripts/install-lab.sh` for Nexus Lab in ~/Applications. Never interrupt a running primary app to install a test build. Honor the per-Mac defer-update-while-running flag (see .ea/docs/architecture.md).
- **Signed release validation**: preserve the SADR-018 signing identity on every Mac. After pushing main, wait for the nexus-beta tag and cask to match the change, run `./scripts/beta.sh update` on enrolled Macs and check `./scripts/verify-install-identity.sh /Applications/Nexus.app`. Enroll a new Mac with `./scripts/beta.sh install`. Keep ad-hoc and Xcode builds out of /Applications. Do not copy signing keys to test machines or reset privacy grants.
- **Release**: bump `CFBundleShortVersionString` in `project.yml`, tag `nexus-vX.Y.Z`, push → CI builds DMG, creates GitHub Release, bumps Homebrew cask
- **Bundle ID**: `site.easonsi.nexus` (frozen — Mackup + AX permission continuity)
- **Data**: `~/Library/Application Support/site.easonsi.nexus/nexus.db` (records and settings, no config file) and `sync.json`; `~/Library/Caches/...` (thumbnails); `~/Library/Logs/...` (main.log). See SADR-015.
- **Docs** (shared `.ea/` layout, forge-run `references/ea-layout.md`): `.ea/docs/README.md` is the index of what the code does now; `.ea/roadmap.md` what comes next; `.ea/log/decisions.md` the SADRs (append-only); `.ea/log/YYYY-MM-DD-*.md` discussions and incidents. The Electron app is at the `legacy/electron` git tag. A behavior or contract change updates `.ea/docs/` in the same commit.

## Commands
- **Test**: `cd services/server && npm test` (PGlite); `cd cli && npm test`; Swift app: `./scripts/ci-checks.sh unit` on a Mac
- **Typecheck**: `cd services/server && npx tsc -p .`; `cd cli && npm run typecheck`
- **Build**: `./scripts/build-mac.sh` (Mac only); `cd cli && npm run bundle`
- **Deploy (server)**: commit, then `sudo systemctl restart nexus` and `curl -s https://nexus.easonsi.site/health`. Keys: `printf %s "$V" | secrets set services/nexus.env KEY`, `secrets render env services/nexus.env /etc/nexus/env`, restart. The unit reads `/etc/nexus/env`; no production `.env` in the checkout
- **Admin**: `cd services/server && npm run admin -- users` (reads `/etc/nexus/env` if present)

## Coding Style
- Compact and type-hinted
- Minimal docstrings (only for public methods with non-obvious logic)
- Simple and clear, avoid over-engineering
- Language: English

## Swift Environment
- Project generator: **XcodeGen** (`project.yml` → `Nexus.xcodeproj`, gitignored)
- Min macOS: 13.0 (SwiftUI Charts, `MenuBarExtra` cohort)
- Package manager: **SwiftPM** (deps declared in `project.yml`: GRDB 7, local `Packages/NexusSync`)
- Toolchain: CI builds on `macos-15` with Xcode 16.4; GRDB 7 needs Xcode 16+ (7.9+ need 16.3+). See SADR-017.
- Swift mode: 5.9, strict concurrency `minimal`
- `Packages/NexusSync` (sync logic) builds and tests on Linux; command in `.ea/docs/sync.md` → Swift client

## Git
- Commit finished work yourself once its checks pass (build and tests as relevant), one commit per logical change in the repository's commit style, then push `main`. No separate review step is needed.
- Forge issues: `.ea/issues/` is synced by the forge server and is not committed.
- Only use `gh` CLI tools after user approval

<!-- forge:forge:start -->
This repository is developed with forge: its docs, roadmap and decisions are in `.ea/`, its work is forge issues (`forge ls`). Read the `forge` skill (`forge setup` installs it) before writing, dispatching, executing or closing an issue.
<!-- forge:forge:end -->
