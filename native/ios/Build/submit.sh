#!/bin/sh
# Archive, upload native symbols, and submit the signed app to App Store Connect.
set -eu
root=$(cd "$(dirname "$0")/../../.." && pwd)
archive_dir=$(mktemp -d "${TMPDIR:-/tmp}/palate-archive.XXXXXX")
archive="$archive_dir/Palate.xcarchive"
cd "$root"
./scripts/refresh-guide.swift
set --
if [ -n "${PALATE_SENTRY_DSN:-}" ]; then
  : "${SENTRY_AUTH_TOKEN:?Load the private native symbol-upload token.}"
  : "${SENTRY_URL:?Set the active collector URL for private symbols.}"
  case "$PALATE_SENTRY_DSN" in
    *[!A-Za-z0-9:/@._%-]*) echo 'Invalid character in the production DSN.' >&2; exit 1 ;;
    https://?*@?*/*) ;;
    *) echo 'A production HTTPS Sentry DSN is required.' >&2; exit 1 ;;
  esac
  command -v sentry-cli >/dev/null
  export SENTRY_ORG="${SENTRY_ORG:-jonluca-apps}" SENTRY_PROJECT="${SENTRY_PROJECT:-palate}"
  config="$archive_dir/Reporting.xcconfig"
  trap 'rm -f "$config"' EXIT
  # A literal double slash starts a comment in xcconfig.
  (umask 077; printf 'PALATE_SENTRY_DSN = https:/$()/%s\n' "${PALATE_SENTRY_DSN#https://}" > "$config")
  set -- -xcconfig "$config"
fi
xcodebuild -project native/ios/Palate.xcodeproj -scheme Palate -configuration Release \
  "$@" -destination 'generic/platform=iOS' -allowProvisioningUpdates -archivePath "$archive" archive
if [ -n "${PALATE_SENTRY_DSN:-}" ]; then sentry-cli debug-files upload "$archive/dSYMs"; fi
# Xcode's rsync starts a second rsync via PATH. Both must support Apple extended attributes.
PATH="/usr/bin:/bin:/usr/sbin:/sbin:$PATH" \
xcodebuild -exportArchive -archivePath "$archive" -exportPath "$archive_dir/export" \
  -allowProvisioningUpdates -exportOptionsPlist native/ios/Build/Upload.plist
