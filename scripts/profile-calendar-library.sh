#!/bin/zsh
set -euo pipefail

source "${0:A:h}/profile-report.zsh"
APP_PATH="${PALATE_CALENDAR_PROFILER_APP:-$ROOT_DIR/.build/PalateCalendarLibraryProfiler.app}"

if [[ "${PALATE_SKIP_CALENDAR_PROFILER_BUILD:-0}" != "1" ]]; then
  zsh "$SCRIPT_DIR/build-calendar-library-profiler.sh" >&2
fi

RESULT_PATH="${PALATE_CALENDAR_PROFILE_RESULT:-$ROOT_DIR/.build/calendar-library-profile-$(date -u +%Y%m%dT%H%M%SZ).json}"
run_profiler "$APP_PATH" "$RESULT_PATH" /usr/bin/open "$@"
