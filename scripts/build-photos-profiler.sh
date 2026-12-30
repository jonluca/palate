#!/bin/zsh
set -euo pipefail

product=PalatePhotosProfiler
display_name="Palate Photos Profiler"
app="${PALATE_PHOTOS_PROFILER_APP:-}"
identifier=com.jonluca.palate.photos-profiler
identity="${PALATE_PHOTOS_PROFILER_CODE_SIGN_IDENTITY:--}"
photo_usage="$display_name reads photo metadata and thumbnails to measure native Photos performance."
source "${0:A:h}/build-profiler.zsh"
