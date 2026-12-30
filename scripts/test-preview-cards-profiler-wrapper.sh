#!/bin/zsh
set -euo pipefail

wrapper="${0:A:h}/profile-preview-cards.sh"
source "${0:A:h}/fixtures/photos-profiler-wrapper/check.zsh"

print -r -- '{
  "schemaVersion": 1,
  "status": "ok",
  "configuration": { "mode": "preview-cards", "visionSampleCount": 0 },
  "previewCards": {
    "validation": {
      "globallyDisjointAssignments": true,
      "counterbalancedRecencyExecutionAndGeometry": true,
      "mixedMediaCoverage": true,
      "everyStripBecameRenderable": true,
      "everyRequestCompletedExactly": true,
      "matchingRequestedAndFinalDigests": true,
      "validDecodedDimensions": true,
      "noUnexpectedOrStaleEvents": true,
      "candidateStoreSchedulerQuiescent": true,
      "candidatePreheatUnused": true,
      "noRawIdentifiersEncoded": true
    }
  }
}' > "$PALATE_PHOTOS_PROFILER_FAKE_REPORT"

run_case preview-cards 0
assert_option_value "--mode" "preview-cards"
assert_option_value "--preview-visible-cards" "4"
assert_option_value "--preview-width" "1200"
assert_option_value "--preview-height" "320"
assert_option_value "--preview-iterations" "12"
assert_option_value "--preview-timeout-ms" "30000"
assert_option_value "--preview-rss-sample-ms" "5"


plutil -replace configuration.mode -string photos "$PALATE_PHOTOS_PROFILER_FAKE_REPORT"
run_case wrong-mode 1 "Unexpected profiler mode"
print "Passed preview-cards defaults, validation and private report retention"
