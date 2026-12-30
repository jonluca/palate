# Native profilers

Palate’s macOS profilers exercise the same Swift photo and calendar components as the iOS app. Run the following commands from the repository root with Xcode selected.

| Workload | Command |
| --- | --- |
| All Swift package tests in Release | `./scripts/test-native-core.sh` |
| Calendar matching against an exhaustive reference | `./scripts/profile-calendar-matching.sh` |
| Calendar mutation orchestration with an in-memory backend | `./scripts/profile-calendar-batch-mutation.sh` |
| Calendar queries against a local EventKit store | `./scripts/profile-calendar-library.sh` |
| EventKit commit batching in a temporary calendar | `./scripts/profile-calendar-eventkit-mutation.sh` |
| Photo metadata | `./scripts/profile-photos-library.sh` |
| Full and incremental reads against an existing journal | `./scripts/profile-photos-library.sh --change-scan-database=/absolute/path/to/photo_foodie.db` |
| Vision classification | `./scripts/profile-vision-pipeline.sh` |
| First visible images and thumbnail scrolling | `./scripts/profile-initial-images.sh`, `./scripts/profile-thumbnail-scroll.sh` |
| Journal preview cards and image preheating | `./scripts/profile-preview-cards.sh`, `./scripts/profile-initial-image-preheat.sh` |
| Preheat planner with a synthetic fixture | `./scripts/benchmark-initial-image-preheat-planner.sh` |

The synthetic calendar profilers need no library access. The batch mutation profiler measures process CPU time. The PhotoKit and EventKit profilers use signed local apps to request access. Use `--change-scan-database=PATH` alone for a read-only comparison that leaves the journal checkpoint intact. The EventKit mutation profiler creates and removes a temporary calendar. Run a wrapper with `--help` for options.

```sh
./scripts/profile-calendar-matching.sh --visits 2000 --events 20000 --iterations 7 --warmup 2
```

Use matching datasets, build configurations and authorization states for comparisons. The command-line profilers measure their specified local operations. App launch and first visible content are measured in the iOS app.

Check Vision parity on macOS. In iOS 26.5 and 27.0 simulator tests, revision 1 of `VNClassifyImageRequest` produced different labels on repeated calls with identical pixels. Revision 2 returned the same labels for unrelated fixtures. The profiler treats mismatches as failures.
