#!/bin/zsh
set -euo pipefail

export PALATE_PHOTOS_PROFILE_RESULT="${PALATE_PHOTOS_PROFILE_RESULT:-${0:A:h:h}/.build/preview-cards-profile-$(date -u +%Y%m%dT%H%M%SZ).json}"
[[ "${1:-}" != -- ]] || shift
exec zsh "${0:A:h}/profile-photos-library.sh" \
  --mode preview-cards \
  --preview-visible-cards 4 \
  --preview-width 1200 \
  --preview-height 320 \
  --preview-iterations 12 \
  --preview-timeout-ms 30000 \
  --preview-rss-sample-ms 5 \
  "$@"
