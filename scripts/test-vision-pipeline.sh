#!/bin/zsh
set -euo pipefail

exec zsh "${0:A:h}/test-native-core.sh" --filter 'BatchAssetInfoCoreTests.*PhotoAsset(Classification|VisitFoodDetection)'
