#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [[ ! -x "$DEVELOPER_DIR/usr/bin/xcodebuild" ]]; then
  print -u2 "Xcode developer directory was not found at $DEVELOPER_DIR"
  exit 1
fi

CONFIGURATION="${PALATE_XCODE_CONFIGURATION:-Debug}"
CODE_SIGNING_ALLOWED="${PALATE_CODE_SIGNING_ALLOWED:-NO}"
IPHONEOS_DEPLOYMENT_TARGET="${PALATE_IPHONEOS_DEPLOYMENT_TARGET:-17.0}"
# The checked-in iOS target is iPhone-only. Override that setting only for this
# macOS validation artifact so Xcode emits an app that macOS can run as
# Designed for iPad, without changing the production Xcode project.
TARGETED_DEVICE_FAMILY="1,2"
DERIVED_DATA_PATH="${PALATE_DERIVED_DATA_PATH:-$ROOT_DIR/.build/xcode-macos-$CONFIGURATION-$CODE_SIGNING_ALLOWED}"
CONFIGURATION_PRODUCTS_PATH="$DERIVED_DATA_PATH/Build/Products/$CONFIGURATION-iphoneos"
typeset -a provisioning_arguments
provisioning_arguments=()
typeset -a code_signing_arguments
code_signing_arguments=()
if [[ "${PALATE_ALLOW_PROVISIONING_UPDATES:-0}" == "1" ]]; then
  provisioning_arguments+=("-allowProvisioningUpdates")
fi

if [[ "$CODE_SIGNING_ALLOWED" == "NO" ]]; then
  code_signing_arguments+=("CODE_SIGNING_ALLOWED=NO")
elif [[ "$CODE_SIGNING_ALLOWED" != "YES" ]]; then
  print -u2 "PALATE_CODE_SIGNING_ALLOWED must be YES or NO"
  exit 1
fi

cd "$ROOT_DIR"
"$DEVELOPER_DIR/usr/bin/xcodebuild" \
  -project native/ios/Palate.xcodeproj \
  -scheme Palate \
  -configuration "$CONFIGURATION" \
  -destination "platform=macOS,name=My Mac" \
  -derivedDataPath "$DERIVED_DATA_PATH" \
  "IPHONEOS_DEPLOYMENT_TARGET=$IPHONEOS_DEPLOYMENT_TARGET" \
  "TARGETED_DEVICE_FAMILY=$TARGETED_DEVICE_FAMILY" \
  "${code_signing_arguments[@]}" \
  "${provisioning_arguments[@]}" \
  build \
  -quiet

APP_PATH="$CONFIGURATION_PRODUCTS_PATH/Palate.app"
if [[ ! -d "$APP_PATH" ]]; then
  print -u2 "The requested $CONFIGURATION app was not built at $APP_PATH"
  exit 1
fi
if [[ ! -s "$APP_PATH/Palate" ]]; then
  print -u2 "Built app is missing its executable at $APP_PATH/Palate"
  exit 1
fi

INFO_PLIST="$APP_PATH/Info.plist"
if [[ ! -f "$INFO_PLIST" ]]; then
  print -u2 "Built app is missing its Info.plist at $INFO_PLIST"
  exit 1
fi
UIDEVICE_FAMILIES_JSON="$(/usr/bin/plutil -extract UIDeviceFamily json -o - "$INFO_PLIST" 2>/dev/null || true)"
UIDEVICE_FAMILIES_JSON="${UIDEVICE_FAMILIES_JSON//[[:space:]]/}"
case "$UIDEVICE_FAMILIES_JSON" in
  '[2]'|'[2,'*|*',2,'*|*',2]') ;;
  *)
    print -u2 "Built app must include iPad (2) in UIDeviceFamily; found ${UIDEVICE_FAMILIES_JSON:-missing}"
    exit 1
    ;;
esac
PHOTO_USAGE_DESCRIPTION="$(/usr/bin/plutil -extract NSPhotoLibraryUsageDescription raw -o - "$INFO_PLIST" 2>/dev/null || true)"
if [[ -z "$PHOTO_USAGE_DESCRIPTION" ]]; then
  print -u2 "Built app is missing NSPhotoLibraryUsageDescription"
  exit 1
fi
CALENDAR_USAGE_DESCRIPTION="$(/usr/bin/plutil -extract NSCalendarsFullAccessUsageDescription raw -o - "$INFO_PLIST" 2>/dev/null || true)"
if [[ -z "$CALENDAR_USAGE_DESCRIPTION" ]]; then
  print -u2 "Built app is missing NSCalendarsFullAccessUsageDescription"
  exit 1
fi

if [[ "$CODE_SIGNING_ALLOWED" == "YES" ]]; then
  /usr/bin/codesign --verify --deep --strict --verbose=2 "$APP_PATH"
fi

print "$APP_PATH"
