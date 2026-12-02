#!/bin/sh
# Verify the bytes Xcode actually copied. The build system caches this phase by input.
set -eu
manifest=$SCRIPT_INPUT_FILE_0
catalog=$SCRIPT_INPUT_FILE_1
version=$(/usr/bin/plutil -extract version raw "$manifest")
expected=$(/usr/bin/plutil -extract artifact.sha256 raw "$manifest")
digest=$(/usr/bin/shasum -a 256 "$catalog")
if [ "$version" != "${digest%% *}" ] || [ "$version" != "$expected" ] ||
   [ "$(/usr/bin/plutil -extract schemaVersion raw "$manifest")" != 1 ] ||
   [ "$(/usr/bin/plutil -extract artifact.byteLength raw "$manifest")" != "$(/usr/bin/stat -f %z "$catalog")" ]; then
  echo "error: Bundled Michelin catalog does not match its release manifest" >&2
  exit 1
fi
printf '%s\n' "$version" > "$SCRIPT_OUTPUT_FILE_0"
