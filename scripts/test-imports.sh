#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-imports.XXXXXX")"
trap 'rm -rf -- "$build"' EXIT

ln -s "$PWD"/assets/guide/michelin-catalog.* "$PWD"/assets/michelin-descriptions.sqlite "$build/"
cp native/ios/Journal/DiningTimeZones.tzmap "$build"
xcrun swiftc -whole-module-optimization -swift-version 6 \
  native/ios/App/PalateNavigation.swift native/ios/Storage/*.swift \
  native/ios/Journal/{JournalTimeZone,JournalVisit,JournalWrite,JournalPlace,MKMapItem+Journal}.swift \
  native/ios/Imports/{ProviderBooking,ReservationFields,ReservationGuideReader,ReservationHistory,ReservationImport,ReservationProvider}.swift \
  native/ios/Imports/{ReservationHTML,ReservationHTTP,ResyReservations,OpenTableReservations,TockReservations}.swift \
  native/ios/Catalog/{GuideRelease,GuideDelta,GuideUpdates}.swift \
  native/ios/Calendar/{CalendarCandidate,PalateCalendar+Import,PalateCalendar+Export}.swift \
  native/ios/Photos/PhotoVisitGrouper.swift \
  modules/calendar-matching/ios/Core/*.swift \
  scripts/fixtures/imports/*.swift -o "$build/test"
"$build/test"
