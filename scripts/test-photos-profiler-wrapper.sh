#!/bin/zsh
set -euo pipefail

wrapper="${0:A:h}/profile-photos-library.sh"
source "${0:A:h}/fixtures/photos-profiler-wrapper/check.zsh"
report="$PALATE_PHOTOS_PROFILER_FAKE_REPORT"

print -r -- '{"schemaVersion":1,"status":"error","authorizationStatus":"notDetermined"}' > "$report"
run_case permission-error 1
print -r -- '{"schemaVersion":1,"status":"ok"}' > "$report"
run_case missing-configuration 1 "Photos profiler success report is missing configuration.visionSampleCount"

print -r -- '{
  "schemaVersion": 1,
  "status": "ok",
  "configuration": { "mode": "photos", "visionSampleCount": 200 },
  "vision": { "validation": { "exactOutcomeParity": true } }
}' > "$report"
run_case success 0
PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS=300 run_case timeout-forwarding 0
assert_option_value --authorization-timeout-ms 300000

for timeout in 0 301 not-a-number; do
  PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS="$timeout" run_case "invalid-$timeout" 2 \
    "PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS must be an integer from 1 through 300"
done
for type in '-bool false' '-string true'; do
  plutil -replace vision.validation.exactOutcomeParity ${=type} "$report"
  run_case "parity-$type" 1 "Vision baseline/pipeline outcome parity failed"
done

print -r -- '{
  "status": "ok", "sourceReadOnly": true, "appCheckpointUnchanged": true,
  "full": [{ "mode": "full" }, { "mode": "full" }], "delta": [{ "mode": "delta" }, { "mode": "delta" }]
}' > "$report"
PALATE_PHOTOS_AUTHORIZATION_TIMEOUT_SECONDS=5 run_case change-scan 0 "" --change-scan-database=sample.sqlite
if grep -q -- --authorization-timeout-ms "$PALATE_PHOTOS_PROFILER_FAKE_ARGUMENTS"; then exit 1; fi
plutil -replace delta.1.mode -string full "$report"
run_case full-fallback 1 "full fallback" --change-scan-database=sample.sqlite
plutil -replace delta.1.mode -string delta "$report"
plutil -replace appCheckpointUnchanged -bool false "$report"
run_case changed-checkpoint 1 "read-only scan results" --change-scan-database=sample.sqlite

wrapper="${0:A:h}/profile-vision-pipeline.sh"
print -r -- '{
  "status": "ok", "configuration": { "mode": "vision", "visionSampleCount": 10 },
  "vision": { "processedSampleCount": 10, "validation": { "exactOutcomeParity": true, "comparisonRuns": 2 } }
}' > "$report"
run_case vision 0
assert_option_value --vision-pipeline-depth 4
plutil -replace vision.validation.comparisonRuns -string 2 "$report"
run_case invalid-comparison-count 1 comparisonRuns
print "Passed profiler report retention, private permissions, parity, standalone scans and timeout checks"
