#!/bin/bash
# kanata v1.13 prerelease binary, until stable 1.13.0 ships.
# Why: install-virtualhiddevice.sh always installs the latest VHID driver (8.x, protocol 7), which
# brew's kanata 1.12.x (protocol 5) cannot talk to (kanata README issue 7).
# It overwrites brew's symlink with a file at the same path (the one the launchd plist runs).
# Rollback: ln -sf ../Cellar/kanata/<version>/bin/kanata /opt/homebrew/bin/kanata
# When stable 1.13.0 ships: delete this script, then `brew link --overwrite kanata && brew upgrade kanata`.
# Bump KANATA_TAG + KANATA_ZIP_SHA256 to update every Mac on the next chezmoi apply/update.
# Retry a failed download manually: bash "$(chezmoi source-path)/run_onchange_after_install-kanata.sh"
# A changed binary needs a restart and fresh Input Monitoring/Accessibility grants (macOS pins the old one).
set -euo pipefail

KANATA_TAG=v1.13.0-prerelease-1
KANATA_ZIP_SHA256=f7b48a4e957d0127c9b306d573e35759fbbe47a46e9aecf71d5466631a885838
DEST="${KANATA_DEST:-/opt/homebrew/bin/kanata}"

# shortcut: arm64 only (README says Apple Silicon), add an x64 hash when an Intel Mac needs it
if [ "$(uname -s)-$(uname -m)" != Darwin-arm64 ]; then
  echo "  [WARN] kanata prerelease: arm64 macOS only, skipping"
  exit 0
fi
if [ ! -d "$(dirname "$DEST")" ]; then
  echo "  [WARN] kanata prerelease: $(dirname "$DEST") not found (brew missing?), skipping"
  exit 0
fi

url="https://github.com/jtroo/kanata/releases/download/$KANATA_TAG/macos-binaries-arm64.zip"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"; rm -f "$DEST.new.$$"' EXIT

echo "Installing kanata $KANATA_TAG..."
if ! (cd "$tmp" &&
  curl --connect-timeout 15 --max-time 180 --retry 2 -fsSLo kanata.zip "$url" &&
  echo "$KANATA_ZIP_SHA256  kanata.zip" | shasum -a 256 -c - >/dev/null &&
  unzip -q kanata.zip kanata_macos_arm64 &&
  test -x kanata_macos_arm64); then
  echo "  [WARN] kanata prerelease: download, checksum or package check failed; keeping existing kanata ($url)"
  exit 0
fi

# cmp follows a symlink, so brew's Cellar binary differs and gets replaced; our own copy is left alone.
if cmp -s "$tmp/kanata_macos_arm64" "$DEST"; then
  echo "kanata: $DEST already up to date"
  exit 0
fi

install -m 755 "$tmp/kanata_macos_arm64" "$DEST.new.$$"
mv -f "$DEST.new.$$" "$DEST"
echo "kanata: $DEST ($KANATA_TAG)"
echo "  restart after granting permissions: sudo launchctl kickstart -k system/local.kanata"
