#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-visits.XXXXXX")"
trap 'rm -rf -- "$build"' EXIT

cp native/ios/Journal/DiningTimeZones.tzmap "$build"
xcrun swiftc -swift-version 6 \
  native/ios/Storage/{SQLiteConnection,SQLiteConnection+distance,SQLValue,SQLRow,StorageError,PalateSchema}.swift \
  native/ios/Journal/{JournalRead,JournalWrite,JournalVisit,JournalVisitDetails,JournalPlace,JournalTimeZone}.swift \
  native/ios/Journal/{JournalStats,JournalStats+insights,JournalStats+timing}.swift \
  native/ios/Journal/{JournalNearby,JournalReviewManifest,PreparedReviewName,JournalPageWindow,JournalReviewQueue,JournalReviewRow,JournalWrite+photos,ReviewSwipeTrack}.swift \
  modules/calendar-matching/ios/Core/*.swift \
  scripts/fixtures/journal-visits/*.swift \
  -o "$build/test"
"$build/test"
