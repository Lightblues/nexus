#!/usr/bin/env bash
# SADR-018. Check both the signature and the designated requirement macOS stores
# for future upgrades. Run before stopping the installed app or publishing a DMG.
set -euo pipefail
app="${1:?expected a path to Nexus.app}"
requirement='identifier "site.easonsi.nexus" and certificate leaf = H"836e1c14186c44a42e130b0f0edec020039f351a"'
if ! codesign --verify --deep --strict "$app" ||
   ! codesign --verify -R="$requirement" "$app" ||
   ! codesign -dr - "$app" 2>&1 | grep -Fqx "designated => $requirement"; then
  echo "Nexus signing identity mismatch. Refusing to install or publish this build." >&2
  echo "Use scripts/beta.sh update on a beta Mac, or scripts/beta.sh install to enroll." >&2
  exit 1
fi
echo "Verified Nexus release identity."
