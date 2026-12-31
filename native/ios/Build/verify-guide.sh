#!/bin/sh
# The tracker patches byte ranges in the original SQLite file. Preserve every byte.
set -eu
set -o pipefail
manifest=$SCRIPT_INPUT_FILE_0
catalog=$SCRIPT_INPUT_FILE_1
packed=$SCRIPT_OUTPUT_FILE_0
field() { /usr/bin/plutil -extract "$1" raw -expect "$2" -o - "$manifest"; }
version=$(field version string)
published=$(field publishedAt string)
digest=$(/usr/bin/openssl dgst -sha256 -r < "$catalog")
if [ "$version" != "${digest%% *}" ] || [ "$version" != "$(field artifact.sha256 string)" ] ||
   [ -z "$published" ] || [ "$(field schemaVersion integer)" != 1 ] ||
   [ "$(field artifact.url string)" != "/v1/catalog/releases/$version.sqlite" ] ||
   [ "$(field artifact.byteLength integer)" != "$(/usr/bin/stat -f %z "$catalog")" ]; then
  echo "error: Bundled Michelin catalog does not match its release manifest" >&2
  exit 1
fi

/usr/bin/compression_tool -encode -a lzma < "$catalog" > "$packed"
if ! /usr/bin/compression_tool -decode -a lzma < "$packed" | /usr/bin/cmp -s - "$catalog"; then
  echo "error: Compressed Michelin catalog failed verification" >&2
  exit 1
fi
