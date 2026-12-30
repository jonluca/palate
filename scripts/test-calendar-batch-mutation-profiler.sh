#!/bin/zsh
set -euo pipefail

exec zsh "${0:A:h}/test-native-core.sh" --filter 'CalendarBatchMutation(Core|ProfilerSupport)Tests'
