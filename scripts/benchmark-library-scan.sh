#!/bin/zsh
set -euo pipefail

cd "${0:A:h:h}"
reuse=""
if [[ ${1:-} == --reuse && $# -ge 2 ]]; then
  reuse="$2"
  shift 2
  if [[ -z "$reuse" || "$reuse" == *[^a-zA-Z0-9_-]* ]]; then
    echo "Expected a saved benchmark ID." >&2
    exit 2
  fi
fi
if (( $# > 1 )) || [[ $# == 1 && $1 != --check ]]; then
  echo "Usage: scripts/benchmark-library-scan.sh [--reuse ID] [--check]" >&2
  exit 2
fi
umask 077
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-scan.XXXXXXXX")"
build=${build:A}
cache="$PWD/.build/library-scan"
bundle="Palate Scan Benchmark.app"
app="$build/$bundle"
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

# Only copy signed code. The app creates its journal beside its bundle.
if [[ -n "$reuse" ]]; then
  if [[ ! -d "$cache/$reuse/$bundle" || ! -f "$cache/$reuse/CDHash" ]]; then
    echo "No saved benchmark named $reuse in $cache." >&2
    exit 1
  fi
  ditto "$cache/$reuse/$bundle" "$app"
else
  revision=$(git rev-parse --short HEAD 2>/dev/null || echo local)
  if [[ -n "$(git status --porcelain -- native/ios modules scripts/fixtures/library-scan 2>/dev/null)" ]]; then
    revision+="-modified"
  fi
  mkdir -p "$app/Contents/MacOS"
  cp scripts/fixtures/library-scan/Info.plist "$app/Contents/"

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

  # A local development identity gives macOS a stable app requirement across
  # rebuilds. Keep ad hoc signing available on machines without a certificate.
  codesign --force --sign "${PALATE_BENCHMARK_SIGNING_IDENTITY:--}" "$app"
fi
codesign --verify --strict -R='identifier "com.jonluca.palate.scan-benchmark"' "$app"
codeHash=$(codesign -dv --verbose=4 "$app" 2>&1 | sed -n 's/^CDHash=//p')
[[ -n "$codeHash" ]] || exit 1

if [[ -n "$reuse" ]]; then
  if [[ "$codeHash" != "$(<"$cache/$reuse/CDHash")" ]]; then
    echo "The saved benchmark signature changed." >&2
    exit 1
  fi
  echo "Reusing $reuse with the current guide. Changes since that build are excluded."
  if (( $# == 0 )); then
    # Check permission without presenting UI or counting the check as a scan.
    open -n -W --stdout "$build/access" --stderr "$build/check-errors" "$app" --args --check
    if [[ ! -f "$build/complete" ]] || ! grep -Fxq 'PhotoKit full access true' "$build/access" ||
      ! grep -Fxq 'EventKit full access true' "$build/access"; then
      echo "Saved app lacks confirmed Photos and Calendar access. No scan started." >&2
      exit 1
    fi
    rm "$build/complete"
  fi
fi

if (( $# == 0 )); then
  ln -s "$PWD"/assets/guide/michelin-catalog.json "$PWD"/assets/michelin-descriptions.sqlite "$build/"
  SCRIPT_INPUT_FILE_0="$build/michelin-catalog.json" \
    SCRIPT_INPUT_FILE_1="$PWD/assets/guide/michelin-catalog.sqlite" \
    SCRIPT_OUTPUT_FILE_0="$build/michelin-catalog.sqlite.lzma" \
    /bin/sh native/ios/Build/verify-guide.sh
  cp native/ios/Journal/DiningTimeZones.tzmap "$build"
fi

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

# Preserve a known working app for unattended runs. Never replace a saved build.
if [[ -z "$reuse" && $# == 0 ]]; then
  mkdir -p "$cache"
  saved=$(mktemp -d "$cache/$revision-XXXXXXXX")
  ditto "$app" "$saved/$bundle"
  echo "$codeHash" > "$saved/CDHash"
  echo "Run this exact benchmark again with --reuse ${saved:t}"
fi
