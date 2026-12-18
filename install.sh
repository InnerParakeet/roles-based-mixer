#!/bin/bash
# Roles Based Mixer: one-line installer (no compiling, no developer tools).
#   curl -fsSL https://raw.githubusercontent.com/InnerParakeet/roles-based-mixer/main/install.sh | bash
# Downloads the ready-made plugin from the latest GitHub release, checks it, and puts it in
# ~/Library/Application Support/SpliceKit/plugins/com.innerparakeet.rolebus/
# To remove it:  curl -fsSL https://raw.githubusercontent.com/InnerParakeet/roles-based-mixer/main/install.sh | bash -s uninstall
set -e
REPO="InnerParakeet/roles-based-mixer"
BASE="https://github.com/$REPO/releases/latest/download"
DEST="$HOME/Library/Application Support/SpliceKit/plugins/com.innerparakeet.rolebus"

say()  { printf '%s\n' "$*"; }
fail() { printf '\nStopped: %s\n' "$*" >&2; exit 1; }

if pgrep -x "Final Cut Pro" >/dev/null 2>&1; then
  fail "Final Cut Pro is open. Quit Final Cut Pro, then run this again."
fi

if [ "$1" = "uninstall" ]; then
  rm -rf "$DEST"
  say "Roles Based Mixer removed. Saved mixes inside your libraries stay (harmless)."
  exit 0
fi

[ "$(uname -m)" = "arm64" ] || fail "Roles Based Mixer needs a Mac with Apple silicon (M1 or later)."
MAJOR=$(sw_vers -productVersion | cut -d. -f1)
[ "$MAJOR" -ge 14 ] 2>/dev/null || fail "Roles Based Mixer needs macOS 14 (Sonoma) or later."
[ -d "$HOME/Library/Application Support/SpliceKit" ] || [ -d "$HOME/Applications/SpliceKit" ] || \
  fail "SpliceKit was not found. Install SpliceKit first (it patches your copy of Final Cut Pro), open it once, then run this again."

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
say "Downloading Roles Based Mixer..."
curl -fsSL -o "$TMP/RolesBasedMixer.zip" "$BASE/RolesBasedMixer.zip"        || fail "could not download the plugin. Check your internet connection."
curl -fsSL -o "$TMP/RolesBasedMixer.zip.sha256" "$BASE/RolesBasedMixer.zip.sha256" || fail "could not download the checksum."
WANT=$(awk '{print $1}' "$TMP/RolesBasedMixer.zip.sha256")
GOT=$(shasum -a 256 "$TMP/RolesBasedMixer.zip" | awk '{print $1}')
[ -n "$WANT" ] && [ "$WANT" = "$GOT" ] || fail "the download is damaged (checksum mismatch). Please try again."

ditto -x -k "$TMP/RolesBasedMixer.zip" "$TMP/x"
SRC="$TMP/x/com.innerparakeet.rolebus"
[ -f "$SRC/RoleBus.dylib" ] && [ -f "$SRC/plugin.json" ] || fail "the download is incomplete. Please try again."

mkdir -p "$DEST"
rm -f "$DEST/RoleBus.dylib"          # a fresh file, never written over the old one
rm -rf "$DEST/manual"
cp -R "$SRC/." "$DEST/"
xattr -dr com.apple.quarantine "$DEST" 2>/dev/null || true

say ""
say "Roles Based Mixer is installed."
say "Open your SpliceKit copy of Final Cut Pro and look for Splices > Roles Based Mixer."
say "The manual is under Splices > Roles Based Mixer > Roles Based Mixer Help."
