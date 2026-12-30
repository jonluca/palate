#!/bin/zsh
set -euo pipefail

export PALATE_PHOTOS_PROFILE_RESULT="${PALATE_PHOTOS_PROFILE_RESULT:-${0:A:h:h}/.build/vision-pipeline-profile.json}"
[[ "${1:-}" != -- ]] || shift
exec zsh "${0:A:h}/profile-photos-library.sh" \
  --mode vision --batch-sizes 500 --iterations 20 --warmup 2 --max-assets 4400 \
  --vision-sample 200 --vision-concurrency 2 --vision-pipeline-depth 4 "$@"
