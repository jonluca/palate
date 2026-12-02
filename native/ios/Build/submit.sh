#!/bin/sh
# Archive, upload native symbols, and submit the signed app to App Store Connect.
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
: "${PALATE_SENTRY_DSN:?Load the production Palate reporting DSN.}"
: "${SENTRY_AUTH_TOKEN:?Load the private native symbol-upload token.}"
case "$PALATE_SENTRY_DSN" in
  *[!A-Za-z0-9:/@._%-]*) echo 'Invalid character in the production DSN.' >&2; exit 1 ;;
  https://?*@?*/*) ;;
  *) echo 'A production HTTPS Sentry DSN is required.' >&2; exit 1 ;;
esac
command -v sentry-cli >/dev/null
export SENTRY_ORG="${SENTRY_ORG:-jonluca-apps}"
export SENTRY_PROJECT="${SENTRY_PROJECT:-palate}"
export SENTRY_URL="${SENTRY_URL:-https://errors.watchtrader.net/}"
archive_dir=$(mktemp -d "${TMPDIR:-/tmp}/palate-archive.XXXXXX")
archive="$archive_dir/Palate.xcarchive"
cd "$root"
./scripts/refresh-guide.swift
config="$archive_dir/Reporting.xcconfig"
trap 'rm -f "$config"' EXIT
# A literal double slash starts a comment in xcconfig.
(umask 077; printf 'PALATE_SENTRY_DSN = https:/$()/%s\n' "${PALATE_SENTRY_DSN#https://}" > "$config")
xcodebuild -project native/ios/Palate.xcodeproj -scheme Palate -configuration Release \
  -xcconfig "$config" -destination 'generic/platform=iOS' -allowProvisioningUpdates -archivePath "$archive" archive
sentry-cli debug-files upload "$archive/dSYMs"
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$archive_dir/export" \
  -allowProvisioningUpdates -exportOptionsPlist native/ios/Build/Upload.plist
