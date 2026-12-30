#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-imports.XXXXXX")"
trap 'rm -rf -- "$build"' EXIT

ln -s "$PWD"/assets/guide/michelin-catalog.* "$PWD"/assets/michelin-descriptions.sqlite "$build/"
cp native/ios/Journal/DiningTimeZones.tzmap "$build"
xcrun swiftc -whole-module-optimization -swift-version 6 \
  native/ios/Storage/{SQLiteConnection,SQLiteConnection+distance,SQLValue,SQLRow,StorageError,PalateSchema}.swift \
  native/ios/Storage/{PalateDatabase,PalateDatabase+catalog,PalateDatabase+migration,PalateDatabase+preferences,PalateDatabase+export,ExportWriter,CatalogProjection,PalateStore}.swift \
  native/ios/Journal/{JournalTimeZone,JournalVisit,JournalWrite,JournalPlace,MKMapItem+Journal}.swift \
  native/ios/Imports/{ProviderBooking,ReservationFields,ReservationGuideReader,ReservationHistory,ReservationImport,ReservationProvider}.swift \
  native/ios/Imports/{ReservationHTML,ReservationHTTP,ResyReservations,OpenTableReservations,TockReservations}.swift \
  native/ios/Catalog/{GuideRelease,GuideDelta,GuideUpdates}.swift \
  native/ios/Calendar/{CalendarCandidate,PalateCalendar+Import,PalateCalendar+Export}.swift \
  native/ios/Photos/PhotoVisitGrouper.swift \
  modules/calendar-matching/ios/{Core/*.swift,MutationCore/*.swift,CalendarEventKit*.swift} \
  scripts/fixtures/imports/*.swift -o "$build/test"
"$build/test"
