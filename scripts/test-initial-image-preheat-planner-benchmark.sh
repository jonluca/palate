#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
BENCHMARK="$SCRIPT_DIR/benchmark-initial-image-preheat-planner.sh"
BINARY="${SCRIPT_DIR:h}/.build/initial-image-preheat-planner/benchmark"
report="$("$BENCHMARK" --asset-count=4 --window-size=2 --window-step=1 --window-count=3 \
  --pixel-width=8 --pixel-height=8 --samples=2 --warmup=0)"

field() { plutil -extract "$1" raw -expect "$2" -o - - <<<"$report"; }
[[ "$(field accessesPhotoLibrary bool)" == false ]]
[[ "$(field independentFullWindowStarts.startsPerSample integer)" == 6 ]]
[[ "$(field overlappingPreheat.startsPerSample integer)" == 4 ]]
[[ "$(field overlappingPreheat.stopsPerSample integer)" == 2 ]]
[[ "$(field overlappingPreheat.retainedPerSample integer)" == 2 ]]

if error="$("$BINARY" --samples=9223372036854775807 --warmup=1 2>&1)"; then
  print -u2 "Expected overflowing sample work to fail."
  exit 1
fi
[[ "$error" == *"Samples plus warmup overflowed the bounded work model"* ]]

print -r -- "Initial-image preheat planner benchmark harness passed."
