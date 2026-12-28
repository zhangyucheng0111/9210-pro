#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(mktemp -d "${TMPDIR:-/tmp}/9210-program-folders.XXXXXX")"
trap 'rm -rf "$ROOT"' EXIT
SOURCES=(
  Sources/{Core,Editing,ProgramEditing,StepReordering,StepSummary,ManualControls,ExecutionPolicy,Transport,Settings,Compiler}.swift
  Sources/{SegmentedAspiration,SegmentedAspirationProgram,ManualSegmentedPosition,DeferredBlowout,ProgramExchange}.swift
)
swiftc -swift-version 5 -j 4 -module-cache-path "$ROOT/cache" \
  "${SOURCES[@]}" Tests/ProgramFolderChecks.swift -o "$ROOT/checks"
"$ROOT/checks"
