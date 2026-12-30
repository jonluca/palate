#!/bin/zsh
set -euo pipefail

export PALATE_PHOTOS_PROFILE_RESULT="${PALATE_PHOTOS_PROFILE_RESULT:-${0:A:h:h}/.build/thumbnail-scroll-profile-$(date -u +%Y%m%dT%H%M%SZ).json}"
[[ "${1:-}" != -- ]] || shift
exec zsh "${0:A:h}/profile-photos-library.sh" \
  --mode thumbnail-scroll \
  --scroll-visible-rows 4 \
  --scroll-ahead-rows 3 \
  --scroll-behind-rows 1 \
  --scroll-fling-windows 4 \
  --scroll-width 480 \
  --scroll-height 480 \
  --scroll-iterations 4 \
  --scroll-timeout-ms 30000 \
  --scroll-rss-sample-ms 5 \
  "$@"
