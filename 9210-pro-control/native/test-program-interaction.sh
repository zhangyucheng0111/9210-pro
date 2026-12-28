#!/bin/bash
set -euo pipefail
NATIVE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HARNESS_DIR="$(mktemp -d "${TMPDIR:-/tmp}/9210-program-interaction.XXXXXX")"
trap 'rm -rf "$HARNESS_DIR"' EXIT
APP="$HARNESS_DIR/ProgramInteractionChecks.app"
CHECK=ProgramInteractionChecks
if [[ "${1:-}" == --layout ]]; then CHECK=StepLayoutChecks; fi
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$HARNESS_DIR/swift-cache" "$HARNESS_DIR/workspace"
cp -R "$NATIVE_DIR/Resources/." "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd"><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.lab.pipetter9210.programinteractiontests</string><key>CFBundleExecutable</key><string>harness</string></dict></plist>
PLIST
SOURCES=()
for SOURCE in "$NATIVE_DIR"/Sources/*.swift; do
  if [[ "$SOURCE" != */App.swift ]]; then
    SOURCES+=("$SOURCE")
  fi
done
swiftc -swift-version 5 -j 4 -module-cache-path "$HARNESS_DIR/swift-cache" \
  "${SOURCES[@]}" "$NATIVE_DIR/Tests/$CHECK.swift" -o "$APP/Contents/MacOS/harness"
"$APP/Contents/MacOS/harness" --workspace "$HARNESS_DIR/workspace" --no-auto-connect
