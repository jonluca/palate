#!/bin/zsh
set -euo pipefail

cd "$(dirname "$0")/.."
build="$(mktemp -d "${TMPDIR:-/tmp}/palate-refresh.XXXXXX")"
trap 'rm -rf -- "$build"' EXIT
xcrun swift build --configuration release --target BatchAssetInfoCore
typeset -a objects
if [[ -e .build/release/BatchAssetInfoCore.o ]]; then
  objects=(.build/release/BatchAssetInfoCore.o)
else
  objects=(.build/release/BatchAssetInfoCore.build/*.swift.o)
fi
xcrun swiftc -whole-module-optimization -swift-version 6 -I .build/release -I .build/release/Modules "${objects[@]}" \
  native/ios/Storage/{SQLiteConnection,SQLiteConnection+distance,SQLValue,SQLRow,StorageError,PalateSchema}.swift \
  native/ios/Photos/{BackgroundPhotoRefresh,PhotoLibraryReading,PhotoLibraryReader,PhotoMetadataScanner,PhotoScanError,PhotoFoodAnalyzer}.swift \
  scripts/fixtures/photo-refresh/*.swift -o "$build/test"
"$build/test"
