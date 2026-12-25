#!/usr/bin/env bash
# Exercise the save contract in both runtimes without a user library.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d "${TMPDIR:-/tmp}/coursive-canvas.XXXXXXXX")
export COURSIVE_CANVAS_CASES="$scratch/snapshots.jsonl"
trap 'rm -f "$COURSIVE_CANVAS_CASES"; rmdir "$scratch"' EXIT
(cd app && flutter test --no-pub --reporter expanded test/canvas_save_chaos_test.dart)
test -s "$COURSIVE_CANVAS_CASES"
(cd daemon && go test -count=1 -race -v -run '^TestInteractionSnapshots$' ./internal/canvas)
