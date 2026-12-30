#!/bin/zsh
set -euo pipefail

source "${0:A:h}/profile-report.zsh"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
run_status=0
xcrun swift run --package-path "$ROOT_DIR" --configuration release \
  PalateCalendarBatchMutationProfiler "$@" >"$report" || run_status=$?
save_report "${PALATE_CALENDAR_BATCH_MUTATION_PROFILE_RESULT:-$ROOT_DIR/.build/calendar-batch-mutation-profile.json}" "$run_status" "$@"
