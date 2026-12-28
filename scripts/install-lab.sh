#!/bin/bash
# Isolated local build. Never use the primary app's bundle ID or update path.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$HOME/Applications/Nexus Lab.app"
id=site.easonsi.nexus.lab
mkdir -p "$HOME/Applications"
stage=$(mktemp -d "$HOME/Applications/.nexus-lab.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Nexus Lab.app"
xcodegen generate
xcodebuild -project Nexus.xcodeproj -scheme Nexus -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$HOME/Library/Developer/Xcode/DerivedData/NexusLab" ONLY_ACTIVE_ARCH=YES \
  CODE_SIGNING_ALLOWED=NO -quiet build
ditto "$HOME/Library/Developer/Xcode/DerivedData/NexusLab/Build/Products/Debug/Nexus.app" "$app"
plist="$app/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$id" "$plist"
plutil -replace CFBundleDisplayName -string "Nexus Lab" "$plist"
plutil -replace CFBundleName -string "Nexus Lab" "$plist"
plutil -remove CFBundleURLTypes "$plist"
mv "$app/Contents/MacOS/Nexus" "$app/Contents/MacOS/NexusLab"
plutil -replace CFBundleExecutable -string NexusLab "$plist"
codesign --force --deep --sign - "$app"
codesign --verify --strict --deep -R="identifier \"$id\"" "$app"
if [[ -e "$dest" ]]; then
  [[ ! -L "$dest" && "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == "$id" ]] || exit 1
  if pgrep -x NexusLab >/dev/null; then
    swift -e 'import AppKit; for app in NSRunningApplication.runningApplications(withBundleIdentifier: "site.easonsi.nexus.lab") { app.terminate() }'
    for i in {1..20}; do pgrep -x NexusLab >/dev/null || break; sleep 0.5; done
    if pgrep -x NexusLab >/dev/null; then echo "Lab still running; install deferred"; exit 1; fi
  fi
  mv "$dest" "$stage/previous.app"
fi
if ! mv "$app" "$dest"; then
  if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$dest"; fi
  exit 1
fi
open -g "$dest"
