#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9210-studio-theme.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT

# StudioTheme.swift references AppModel and shared controls. Link their types
# without the app entry point, bundle, workspace, or any launch-time behavior.
SOURCES=()
for FILE in Sources/*.swift; do
  if [[ "$FILE" != Sources/App.swift ]]; then SOURCES+=("$FILE"); fi
done
swiftc -swift-version 5 -j 4 -module-cache-path "${STUDIO_THEME_TEST_CACHE:-$ROOT/cache}" \
  "${SOURCES[@]}" Tests/StudioThemeChecks.swift -o "$ROOT/checks"
"$ROOT/checks"
