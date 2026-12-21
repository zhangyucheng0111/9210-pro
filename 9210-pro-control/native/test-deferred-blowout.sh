#!/bin/bash
set -euo pipefail

NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHECK_DIR="$(mktemp -d)"
trap 'rm -rf "$CHECK_DIR"' EXIT
BUNDLE="$CHECK_DIR/DeferredBlowoutChecks.app"
mkdir -p "$BUNDLE/Contents/MacOS" "$CHECK_DIR/workspace"
cp -R "$NATIVE_DIR/Resources" "$BUNDLE/Contents/Resources"
cat > "$BUNDLE/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>harness</string>
<key>CFBundleIdentifier</key><string>local.lab.pipetter9210.blowoutchecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST

SOURCES=()
for SOURCE in "$NATIVE_DIR"/Sources/*.swift; do
  if [[ "$SOURCE" != */App.swift ]]; then
    SOURCES+=("$SOURCE")
  fi
done
swiftc -swift-version 5 -module-cache-path "$CHECK_DIR/cache" "${SOURCES[@]}" \
  "$NATIVE_DIR/Tests/DeferredBlowoutChecks.swift" -o "$BUNDLE/Contents/MacOS/harness"
"$BUNDLE/Contents/MacOS/harness" --workspace "$CHECK_DIR/workspace" --no-auto-connect
