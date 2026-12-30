#!/bin/zsh
set -euo pipefail

exec zsh "${0:A:h}/test-native-core.sh" --filter \
  'PhotosProfilerSupportTests.*(PhotoAsset(Classification|Vision|VisitFoodDetection)|PhotoLibrary(AuthorizationResolution|VisionProfiler)|VisionOutcomeParityValidator|ProfilerArguments|PhotosProfilerRunner)'
