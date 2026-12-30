#!/bin/zsh
set -euo pipefail

export PALATE_PHOTOS_PROFILE_RESULT="${PALATE_PHOTOS_PROFILE_RESULT:-${0:A:h:h}/.build/initial-image-preheat-profile-$(date -u +%Y%m%dT%H%M%SZ).json}"
[[ "${1:-}" != -- ]] || shift
exec zsh "${0:A:h}/profile-photos-library.sh" \
  --mode initial-image-preheat \
  "$@"
