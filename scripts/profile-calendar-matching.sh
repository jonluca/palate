#!/bin/zsh
set -euo pipefail

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
exec xcrun swift run --package-path "${0:A:h:h}" --configuration release PalateCalendarProfiler "$@"
