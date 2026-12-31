#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
if (( $# > 1 )) || [[ $# == 1 && $1 != --check ]]; then
  echo "Usage: scripts/benchmark-library-scan.sh [--check]" >&2
  exit 2
fi
umask 077
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-scan.XXXXXXXX")"
build=${build:A}
app="$build/Palate Scan Benchmark.app"
executable="$app/Contents/MacOS/PalateScan"
interrupt() {
  # Interrupting open doesn't terminate its app. Only stop this run's executable.
  local pid
  for pid in $(ps -axo pid=,comm= | awk -v cmd="$executable" '$2 && substr($0, index($0, $2)) == cmd {print $1}'); do
    kill "$pid" 2>/dev/null || true
  done
  exit 130
}
trap 'rm -rf -- "$build"' EXIT
trap interrupt INT TERM HUP
mkdir -p "$app/Contents/MacOS"
cp scripts/fixtures/library-scan/Info.plist "$app/Contents/"

if (( $# == 0 )); then
  ln -s "$PWD"/assets/guide/michelin-catalog.json "$PWD"/assets/michelin-descriptions.sqlite "$build/"
  SCRIPT_INPUT_FILE_0="$build/michelin-catalog.json" \
    SCRIPT_INPUT_FILE_1="$PWD/assets/guide/michelin-catalog.sqlite" \
    SCRIPT_OUTPUT_FILE_0="$build/michelin-catalog.sqlite.lzma" \
    /bin/sh native/ios/Build/verify-guide.sh
  cp native/ios/Journal/DiningTimeZones.tzmap "$build"
fi
xcrun swift build --configuration release --target BatchAssetInfoCore
typeset -a objects
if [[ -f .build/release/BatchAssetInfoCore.o ]]; then
  objects=(.build/release/BatchAssetInfoCore.o)
else
  objects=(.build/release/BatchAssetInfoCore.build/*.swift.o)
fi
xcrun swiftc -O -whole-module-optimization -swift-version 6 -I .build/release -I .build/release/Modules "${objects[@]}" \
  native/ios/Storage/*.swift native/ios/Catalog/*.swift \
  native/ios/Journal/{JournalTimeZone,JournalVisit,JournalWrite,JournalPlace,MKMapItem+Journal}.swift \
  native/ios/Imports/{ProviderBooking,ReservationFields,ReservationGuideReader,ReservationHistory,ReservationImport,ReservationProvider}.swift \
  native/ios/Imports/{ReservationHTML,ReservationHTTP,ResyReservations,OpenTableReservations,TockReservations}.swift \
  native/ios/Calendar/{CalendarCandidate,PalateCalendar*}.swift modules/calendar-matching/ios/Core/*.swift \
  native/ios/Photos/{PhotoLibraryReading,PhotoLibraryReader,PhotoMetadataScanner,PhotoVisitGrouper,PhotoScanError,PhotoFoodAnalyzer}.swift \
  scripts/fixtures/library-scan/LibraryScanBenchmark.swift \
  -o "$executable"

# Launch through macOS so Photos and Calendars authorize the same named app.
codesign --force --sign - "$app"
touch "$build/report"
exec 3< "$build/report"
open -n -W --stdout "$build/report" --stderr "$build/errors" "$app" --args "$@" &
launcher=$!
while kill -0 "$launcher" 2>/dev/null; do
  cat <&3
  sleep 1
done
wait "$launcher"
cat <&3
# open reports a successful launch even if the app crashed or access was denied.
if [[ ! -f "$build/complete" ]]; then
  echo "Benchmark did not complete." >&2
  exit 1
fi
