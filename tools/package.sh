#!/bin/bash
# Build the release dylib and pack the ready-made download:
#   build/dist/RolesBasedMixer.zip (+ .sha256), holding com.innerparakeet.rolebus/{RoleBus.dylib, plugin.json, README.md, LICENSE, manual/}
set -e
ROOT="$(cd "$(dirname "$0")/.." && pwd)"; cd "$ROOT"
tools/install.sh build
STAGE=build/dist/stage/com.innerparakeet.rolebus
rm -rf build/dist; mkdir -p "$STAGE"
cp build/release/RoleBus.dylib "$STAGE/RoleBus.dylib"
cp plugin-release.json "$STAGE/plugin.json"
cp README.md LICENSE "$STAGE/"
cp -R manual "$STAGE/manual"; rm -f "$STAGE/manual/build.py"
find "$STAGE" -name .DS_Store -delete
(cd build/dist/stage && ditto -c -k --norsrc --noextattr --noacl --keepParent com.innerparakeet.rolebus ../RolesBasedMixer.zip)
(cd build/dist && shasum -a 256 RolesBasedMixer.zip > RolesBasedMixer.zip.sha256)
rm -rf build/dist/stage
ls -l build/dist; cat build/dist/RolesBasedMixer.zip.sha256
