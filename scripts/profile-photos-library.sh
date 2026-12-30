#!/bin/zsh
set -euo pipefail

source "${0:A:h}/profile-report.zsh"
APP_PATH="${PALATE_PHOTOS_PROFILER_APP:-$ROOT_DIR/.build/PalatePhotosProfiler.app}"
OPEN_COMMAND="${PALATE_PHOTOS_PROFILER_OPEN_COMMAND:-/usr/bin/open}"

if [[ $# -eq 0 ]]; then
  set -- \
    --batch-sizes 2000,500,250 \
    --iterations 5 \
    --warmup 1
fi

standalone=0
if [[ $# == 1 && "$1" == --change-scan-database=* ]]; then standalone=1; fi
AUTHORIZATION_TIMEOUT_SECONDS="${PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS:-}"
if [[ -n "$AUTHORIZATION_TIMEOUT_SECONDS" ]]; then
  if [[ "$AUTHORIZATION_TIMEOUT_SECONDS" != <-> ]] \
    || (( AUTHORIZATION_TIMEOUT_SECONDS < 1 || AUTHORIZATION_TIMEOUT_SECONDS > 300 )); then
    print -u2 "PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS must be an integer from 1 through 300"
    exit 2
  fi
  if (( ! standalone )); then
    set -- "$@" --authorization-timeout-ms "$(( AUTHORIZATION_TIMEOUT_SECONDS * 1000 ))"
  fi
fi

if [[ "${PALATE_SKIP_PHOTOS_PROFILER_BUILD:-0}" != "1" ]]; then
  zsh "$SCRIPT_DIR/build-photos-profiler.sh" >&2
fi
RESULT_PATH="${PALATE_PHOTOS_PROFILE_RESULT:-$ROOT_DIR/.build/photos-profile-$(date -u +%Y%m%dT%H%M%SZ).json}"
run_profiler "$APP_PATH" "$RESULT_PATH" "$OPEN_COMMAND" "$@"

if (( standalone )); then
  samples="$(report_value full array)"
  if [[ "$(report_value sourceReadOnly bool)" != true || "$(report_value appCheckpointUnchanged bool)" != true \
    || "$samples" != <1-> || "$(report_value delta array)" != "$samples" ]]; then
    print -u2 "Missing full or incremental read-only scan results"
    exit 1
  fi
  for (( i = 0; i < samples; i++ )); do
    if [[ "$(report_value full.$i.mode string)" != full || "$(report_value delta.$i.mode string)" != delta ]]; then
      print -u2 "Expected one full and one incremental scan in each pair. A full fallback cannot measure incremental reads."
      exit 1
    fi
  done
  exit 0
fi

sample_count="$(report_value configuration.visionSampleCount integer)"
if [[ "$sample_count" != <-> ]]; then
  print -u2 "Photos profiler success report is missing configuration.visionSampleCount"
  exit 1
fi
if (( sample_count > 0 )) && [[ "$(report_value vision.validation.exactOutcomeParity bool)" != true ]]; then
  print -u2 "Vision baseline/pipeline outcome parity failed"
  exit 1
fi

validate_report() {
  local section="$1" label="$2" key
  shift 2
  for key in "$@"; do
    if [[ "$(report_value "$section.validation.$key" bool)" != true ]]; then
      print -u2 "$label validation failed: $key"
      exit 1
    fi
  done
}

mode="$(report_value configuration.mode string)"
expected=photos
index=${argv[(I)--mode]}
if (( index )); then expected="${argv[index+1]:-}"; fi
if [[ "$mode" != "$expected" ]]; then
  print -u2 "Unexpected profiler mode '$mode' for $expected"
  exit 1
fi
case "$mode" in
  vision)
    for field in vision.validation.comparisonRuns vision.processedSampleCount; do
      if [[ "$(report_value "$field" integer)" != <1-> ]] || (( sample_count == 0 )); then
        print -u2 "Vision pipeline requires a positive sample count and measured $field"
        exit 1
      fi
    done
    ;;
  thumbnail-scroll)
    validate_report thumbnailScroll Thumbnail-scroll \
      globallyDisjointAssignments everyVisibleWindowCompletedExactly noRawIdentifiersEncoded \
      logicalPreheatEmptyAfterEnd schedulerStateEmptyAfterCacheCleanup
    ;;
  preview-cards)
    validate_report previewCards Preview-card \
      globallyDisjointAssignments counterbalancedRecencyExecutionAndGeometry mixedMediaCoverage \
      everyStripBecameRenderable everyRequestCompletedExactly matchingRequestedAndFinalDigests \
      validDecodedDimensions noUnexpectedOrStaleEvents candidateStoreSchedulerQuiescent \
      candidatePreheatUnused noRawIdentifiersEncoded
    ;;
esac
