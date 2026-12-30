#!/bin/zsh
set -euo pipefail

product=PalateCalendarLibraryProfiler
display_name="Palate Calendar Library Profiler"
app="${PALATE_CALENDAR_PROFILER_APP:-}"
identifier=com.jonluca.palate.calendar-library-profiler
identity="${PALATE_CALENDAR_PROFILER_CODE_SIGN_IDENTITY:--}"
calendar_usage="$display_name reads event timing metadata to measure native Calendar performance."
source "${0:A:h}/build-profiler.zsh"
