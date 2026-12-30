#!/bin/zsh
set -euo pipefail

product=PalateCalendarEventKitMutationProfiler
display_name="Palate Calendar EventKit Mutation Profiler"
app="${PALATE_CALENDAR_EVENTKIT_MUTATION_PROFILER_APP:-}"
identifier="${PALATE_CALENDAR_EVENTKIT_MUTATION_PROFILER_BUNDLE_IDENTIFIER:-com.jonluca.palate.calendar-eventkit-mutation-profiler}"
identity="${PALATE_CALENDAR_EVENTKIT_MUTATION_PROFILER_CODE_SIGN_IDENTITY:--}"
calendar_usage="$display_name creates and removes synthetic events in a temporary calendar to measure native Calendar performance."
full_access_usage="$display_name creates, validates, and removes synthetic events in a uniquely named temporary calendar."
source "${0:A:h}/build-profiler.zsh"
