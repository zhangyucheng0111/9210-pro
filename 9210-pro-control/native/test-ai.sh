#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9210-ai.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
APP="$ROOT/AIChecks.app"
mkdir -p "$APP/Contents/MacOS" "$ROOT/workspace"
cp -R Resources "$APP/Contents/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>checks</string>
<key>CFBundleIdentifier</key><string>local.lab.pipetter9210.aichecks</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
SOURCES=()
for FILE in Sources/*.swift; do
  if [[ "$FILE" != Sources/App.swift ]]; then SOURCES+=("$FILE"); fi
done
swiftc -swift-version 5 -j 4 -module-cache-path "${AI_TEST_CACHE:-$ROOT/cache}" \
    "${SOURCES[@]}" Tests/AIChecks.swift -o "$APP/Contents/MacOS/checks"
"$APP/Contents/MacOS/checks" --workspace "$ROOT/workspace" --no-auto-connect
