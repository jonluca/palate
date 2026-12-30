#!/bin/zsh
set -euo pipefail

wrapper="${0:A:h}/profile-thumbnail-scroll.sh"
source "${0:A:h}/fixtures/photos-profiler-wrapper/check.zsh"

print -r -- '{
  "schemaVersion": 1,
  "status": "ok",
  "configuration": { "mode": "thumbnail-scroll", "visionSampleCount": 0 },
  "thumbnailScroll": {
    "validation": {
      "globallyDisjointAssignments": true,
      "everyVisibleWindowCompletedExactly": true,
      "noRawIdentifiersEncoded": true,
      "logicalPreheatEmptyAfterEnd": true,
      "schedulerStateEmptyAfterCacheCleanup": true
    }
  }
}' > "$PALATE_PHOTOS_PROFILER_FAKE_REPORT"

run_case thumbnail-scroll 0
assert_option_value "--mode" "thumbnail-scroll"
assert_option_value "--scroll-visible-rows" "4"
assert_option_value "--scroll-ahead-rows" "3"
assert_option_value "--scroll-behind-rows" "1"
assert_option_value "--scroll-fling-windows" "4"
assert_option_value "--scroll-width" "480"
assert_option_value "--scroll-height" "480"
assert_option_value "--scroll-iterations" "4"
assert_option_value "--scroll-rss-sample-ms" "5"

assert_option_value "--scroll-timeout-ms" "30000"

plutil -replace configuration.mode -string photos "$PALATE_PHOTOS_PROFILER_FAKE_REPORT"
run_case wrong-mode 1 "Unexpected profiler mode"
print "Passed thumbnail-scroll defaults, validation and private report retention"
