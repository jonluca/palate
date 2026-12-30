# Bundle a SwiftPM executable so macOS can grant it library access.
ROOT_DIR=${0:A:h:h}
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
swift_bin="$(xcrun --find swift)"
build=("$swift_bin" build --package-path "$ROOT_DIR" --configuration release)
"${build[@]}" --product "$product"
binary="$("${build[@]}" --show-bin-path)/$product"

app="${app:-$ROOT_DIR/.build/$product.app}"
if [[ -e "$app" && ! -f "$app/Contents/MacOS/$product" ]]; then
  print -u2 "Refusing to replace an unrelated item at $app"
  exit 1
fi

# Leave an existing build usable if packaging or signing fails.
mkdir -p -- "${app:h}"
stage="$(mktemp -d "${app:h}/.palate-profiler.XXXXXX")"
bundle="$stage/$product.app"
cleanup() {
  if [[ -d "$stage/previous" && -d "$bundle" ]]; then
    if [[ -e "$app" ]] || ! mv -- "$stage/previous" "$app"; then
      print -u2 "Previous build preserved at $stage/previous"
      return
    fi
  fi
  rm -rf -- "$stage"
}
trap cleanup EXIT
plist="$bundle/Contents/Info.plist"
/usr/bin/install -d "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
/usr/bin/install -m 755 "$binary" "$bundle/Contents/MacOS/$product"
/usr/bin/plutil -create xml1 "$plist"
add_string() { /usr/bin/plutil -insert "$1" -string "$2" "$plist"; }
add_string CFBundleDisplayName "$display_name"
add_string CFBundleExecutable "$product"
add_string CFBundleIdentifier "$identifier"
add_string CFBundleInfoDictionaryVersion 6.0
add_string CFBundleName "$product"
add_string CFBundlePackageType APPL
add_string CFBundleShortVersionString 1.0
add_string CFBundleVersion 1
add_string LSMinimumSystemVersion 13.0
add_string NSPrincipalClass NSApplication
/usr/bin/plutil -insert LSUIElement -bool true "$plist"
if [[ -n "${photo_usage:-}" ]]; then
  add_string NSPhotoLibraryUsageDescription "$photo_usage"
else
  add_string NSCalendarsUsageDescription "$calendar_usage"
  add_string NSCalendarsFullAccessUsageDescription "${full_access_usage:-$calendar_usage}"
fi

/usr/bin/codesign --force --deep --sign "$identity" --identifier "$identifier" --timestamp=none "$bundle"
/usr/bin/codesign --verify --deep --strict --verbose=2 "$bundle"
if [[ -e "$app" ]]; then
  mv -- "$app" "$stage/previous"
fi
mv -- "$bundle" "$app"
print -r -- "$app"
