# Native profilers

Palate’s macOS profilers exercise the same Swift photo and calendar components as the iOS app. Run the following commands from the repository root with Xcode selected.

| Workload | Command |
| --- | --- |
| Existing native test suites | `swift test --configuration release` |
| Calendar matching against an exhaustive reference | `zsh scripts/profile-calendar-matching.sh` |
| Calendar mutation orchestration with an in-memory backend | `zsh scripts/profile-calendar-batch-mutation.sh` |
| Calendar queries against a local EventKit store | `zsh scripts/profile-calendar-library.sh` |
| EventKit commit batching in a temporary calendar | `zsh scripts/profile-calendar-eventkit-mutation.sh` |
| Photo metadata and incremental library reads | `zsh scripts/profile-photos-library.sh` |
| Vision classification | `zsh scripts/profile-vision-pipeline.sh` |
| First visible images and thumbnail scrolling | `zsh scripts/profile-initial-images.sh`, `zsh scripts/profile-thumbnail-scroll.sh` |
| Journal preview cards and image preheating | `zsh scripts/profile-preview-cards.sh`, `zsh scripts/profile-initial-image-preheat.sh` |
| Preheat planner with a synthetic fixture | `zsh scripts/benchmark-initial-image-preheat-planner.sh` |

The synthetic match and mutation profilers run without access to a personal library. The PhotoKit and EventKit library profilers use signed local app wrappers so macOS can grant access to the chosen library. The EventKit mutation profiler creates and removes a temporary calendar. Use the argument definitions in the corresponding `Sources` target for workload sizes, repetitions, and warm-up options.

```sh
zsh scripts/profile-calendar-matching.sh --visits 2000 --events 20000 --iterations 7 --warmup 2
```

Use matching datasets, build configurations and authorization states for comparisons. The command-line profilers measure their specified local operations. App launch and first visible content are measured in the iOS app.
