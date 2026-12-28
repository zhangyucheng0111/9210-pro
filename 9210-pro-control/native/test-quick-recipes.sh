#!/bin/bash
set -euo pipefail
# The optional argument is a workspace fixture. Only a private copy is ever read by the test.
if [[ $# -gt 1 ]]; then echo "usage: $0 [workspace-fixture.json]" >&2; exit 2; fi
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9210-quick-recipes.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
if [[ $# -eq 1 ]]; then cp "$1" "$ROOT/workspace.json"; fi
cd "$(dirname "$0")"
SOURCES=(
  Sources/{Core,Editing,ProgramEditing,StepReordering,StepSummary,ManualControls,ExecutionPolicy,Transport,Settings,Compiler}.swift
  Sources/{SegmentedAspiration,SegmentedAspirationProgram,ManualSegmentedPosition,DeferredBlowout,QuickRun,ProgramDeck}.swift
)
swiftc -swift-version 5 -j 4 -module-cache-path "${QUICK_TEST_CACHE:-$ROOT/cache}" \
  "${SOURCES[@]}" Tests/QuickRecipeChecks.swift -o "$ROOT/checks"
"$ROOT/checks" "$PWD/Resources" "$ROOT"
swiftc -swift-version 5 -j 4 -module-cache-path "${QUICK_TEST_CACHE:-$ROOT/cache}" \
  "${SOURCES[@]}" Tests/ProgramDeckChecks.swift -o "$ROOT/decks"
"$ROOT/decks"
