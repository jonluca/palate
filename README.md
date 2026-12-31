# Palate

Palate is a local-first iPhone dining journal. It groups photos into visits, identifies food on-device, matches restaurants and calendar reservations, and keeps a searchable offline Michelin guide. Restaurants, Review, Stats and Settings are the four main tabs.

## Run on iPhone

Open `native/ios/Palate.xcodeproj`, select **Palate** and run on an iPhone or simulator with iOS 17 or later. Xcode resolves the native Swift packages on the first build. The checked-in project is ready to use.

The Swift launcher also builds, installs and opens the app from the repository root.

```sh
./native/ios/Build/run.swift
./native/ios/Build/run.swift --simulator "iPhone 17 Pro" --configuration Release
./native/ios/Build/run.swift --device <device-identifier>
```

The app uses UIKit and SwiftUI for the interface, SQLite for the journal, PhotoKit and Vision for photos, EventKit for calendars, and MapKit for maps and search. Setting a Google Places key enables the additional search provider. Reservation sign-in uses the provider’s own website in the system WebKit view. Swift reads and normalizes the reservation history.

## Background photo scans

After you finish the first scan, Palate checks for new photos while your iPhone is idle. You can turn this off or see the last successful background check under **Settings → Photos → Background Photo Scans**. Palate only reads photos you’ve allowed it to access. It groups them into visits and runs food detection on the device. Photos that need an iCloud download stay queued for the next foreground scan.

iOS decides when to run each check and can interrupt it. Palate keeps saved progress and checks again when you open the app, even if background scans are off. New visits appear in Review for you to confirm.

## Upgrade an existing installation

Install the update over the existing app. The bundle identifier and the location of the journal in its sandbox remain the same. The native release opens `Documents/SQLite/photo_foodie.db` in place and applies schema changes in a transaction. Keep the old installation on the device until the update installs. Deleting the app deletes its local container.

The first open carries forward saved preferences, including calendar selection, review filters, API key, and onboarding and scan completion. Visits, notes, ratings, photos, restaurant assignments, import and dismissal history, and scan checkpoints stay in the journal. Existing pending review choices survive automatic guide updates. If an older installation lacks the completion flags, Palate recovers them from existing visits or a completed scan checkpoint. New and interrupted first scans retain their incomplete state. The app uses the same persistent WebKit session for each reservation provider.

An in-place upgrade from Expo 1.4.3 kept all 13 persisted preferences, journal records and import decisions through a guide refresh and a second launch. Separate migration checks covered 16 database fixtures from 1.0.0 through 1.4.3.

For new Resy imports, the native reader uses the name, local start time and party size displayed in account history. It derives a stable identifier, resolves the venue and time zone, and uses a two-hour duration when Resy omits an end time. Previously stored reservations keep their original identifiers and times.

## Local storage and performance

Palate keeps the static system launch artwork in place while the database actor prepares the journal and reads the first page. Its first journal screen already contains those rows. Subsequent pages use the database’s cached statements. SQLite WAL supports concurrent readers, spatial indexes bound map and matching queries, and exports use their own read snapshot. PhotoKit coalesces thumbnail work and preheats a bounded window ahead of visible cards.

In Instruments, use the `com.jonluca.palate` subsystem and the `Journal` signposts to examine local query and export intervals.

The [native performance audit](docs/native-performance-audit.md) covers catalog matching, photo scans, search, export memory, compiler flags, and the cost of keeping the journal in RAM.

### Initial native release compared with Expo

Both arm64 Release builds ran on the same iPhone 17 Pro simulator with iOS 26.5, 1,505 visits and 3,006 photo records. Six terminated-process launches per app measured the first application frame with XCTest. A separate five-launch series measured from the simulator launch command to the first saved restaurant name in screen captures. The intervals bracket the first matching frame. The detector searches the card region as the photo-update banner changes its height.

| Measurement | Expo 1.4.3 | Native 1.5.0 |
| --- | ---: | ---: |
| First application frame, mean | 0.612 s | 0.535 s |
| First saved restaurant visible, median interval | 1.126–1.177 s | 0.862–0.908 s |
| First actual PhotoKit thumbnail, median interval | 1.135–1.186 s | 0.864–0.923 s |
| Settled physical memory | 118.4 MB | 41.1 MB |
| Uncompressed arm64 iPhone Release build | 162.2 MB | 66.1 MB |

For the PhotoKit measurement, six placeholder identifiers were replaced by identifiers for local fixture images, preserving all visit and photo counts. Both apps had photo access and had previously displayed the images. [Per-launch results](docs/launch-benchmark.json) · [Recorded launch frames](docs/launch-comparison.png)

A separate in-place installation over the populated Expo app displayed its first saved restaurant in 0.902–0.952 s on the very first native launch, including the migration.

### Native performance follow-up

Restaurant search reads the local journal and guide immediately after an edit. The place picker still coalesces requests to Apple Maps. The journal prefetches the next 64 restaurants as the last eight come into view, and a background data refresh preserves the requested page range. PhotoKit delivers thumbnails directly to native image views using the shared request and preheat cache.

All three Release builds were measured again on the same iPhone 17 Pro simulator and the same 1,505-visit journal. XCTest measured the first application frame over six terminated-process launches. Screenshots from five additional launches per build bracketed the first visible saved restaurant. The thumbnail series used the six real PhotoKit images described above.

| Measurement | Expo 1.4.3 | Previous native | Optimized native |
| --- | ---: | ---: | ---: |
| First application frame, mean | 625 ms | 562 ms | 549 ms |
| First saved restaurant, median interval | 1,143–1,190 ms | 925–978 ms | 874–925 ms |
| First real thumbnail, median interval | — | 913–969 ms | 900–955 ms |
| Local search, final edit to visible matching guide card | — | 245–293 ms | 61–108 ms |
| Settled physical memory | 118.4 MB | 41.3 MB | 41.4 MB |

The search measurement spans seven separate launches per native build, from the final text edit to the first visible matching card. The time intervals for real thumbnails overlap. [Per-run measurements](docs/native-performance.json) · [Recorded launch frames](docs/native-launch-frames.png)

On a larger journal with 240 saved restaurants, the optimized app displayed the first card in 875–924 ms, compared with 901–949 ms previously. Both builds scrolled to the final restaurant. Their settled footprints there were 47.5 MB and 47.9 MB respectively. The optimized app briefly measured 95.5 MB during a live guide update that rebuilt a 41 MB catalog from a 380 KB patch. With that guide already installed, three launches per build measured median footprints of 41.75 MB optimized and 41.55 MB previously after 30 seconds on the first page.

The following medians compare the initial native implementation with the optimized Swift and SQLite code on Apple silicon. The journal held 12,000 visits, 36,000 photo records and a 30,484-entry guide.

| Operation | Previous native | Optimized native |
| --- | ---: | ---: |
| All-time Stats, 6,000 confirmed visits | 57.74 ms | 14.28 ms |
| Stats for 2024, 2,196 confirmed visits | 22.83 ms | 6.60 ms |
| Review, first 64 pending cards with a warm cache | 17.01 ms | 13.48 ms |
| Worldwide map, all restaurants | 40.06 ms | 10.84 ms |
| Worldwide map, visited restaurants | 26.89 ms | 1.00 ms |
| New York City map, visited restaurants | 2.24 ms | 0.33 ms |
| Group 3,853 incoming photos into 248 visits | 2.77 s | 84 ms |

These are data-layer measurements on macOS. Photo grouping uses the spatial index before looking up each nearby restaurant. The large speedup occurred on databases without SQLite planner statistics. With statistics already collected by `ANALYZE`, grouping took 83 ms before and 87 ms after. Photo assignments and ranked suggestions matched in both cases. The map returned the same ordered pins, visit counts and totals across 2,940 comparisons.

A later comparison with native commit `716ca63` measured a selected-year Stats refresh at 50.94 ms before and 6.97 ms after on an iOS 26.5 simulator with 6,000 confirmed visits. On the varied 12,000-visit journal, Quick Actions took 61.38 ms before and 46.63 ms after in optimized Swift on macOS. The December measurements include the Expo launch comparison and the photo preheating checks. [Benchmark data](docs/native-performance.json)

## Offline guide

Xcode verifies the catalog against its release manifest, compresses it with LZMA and checks that it expands byte for byte. The app also bundles 29,639 historical descriptions in independently compressed blocks of 512 restaurant IDs. Opening a restaurant decodes only its block.

On first use, Palate streams the bundled catalog into a temporary file, verifies its length and SHA-256, then installs it in the same backup-excluded directory used for downloads. Subsequent launches reuse the local SQLite file. The app can rebuild a missing or unreadable cache offline. Background updates apply verified deltas to the original SQLite bytes and replace the active file after a successful update. An unchanged manifest needs no download. [Tracker manifest](https://michelin-guide-tracker.jonlucadecaro96.workers.dev/v1/catalog/manifest)

With the December 31 guide and Swift `-Osize` in Release, the signed arm64 app measured 21.39 MB, down from 62.80 MB in build 101. Local ZIPs at the same compression level measured 15.82 MB and 21.73 MB respectively. Apple’s download sizes can differ. The extracted catalog uses 44.45 MB of app data. Before the first guide update, the app and guide together use about 3 MB more space than build 101. After an update, both versions keep a downloaded catalog, so the smaller bundle saves about 41 MB.

```sh
./scripts/refresh-guide.swift --verify
./scripts/refresh-guide.swift
```

Refresh verifies the hash, byte count, SQLite integrity and required columns before swapping the seed directory. If a downloaded guide cannot be opened, the app falls back to the bundled guide.

## Development and distribution

After changing Xcode source membership, run `xcodegen generate` from `native/ios` and keep the generated project with the change. Run the macOS checks from the repository root.

- `swiftlint lint --strict` flags duplicate conditions, redundant code, `as!`, `try!` and functions with complexity above 10. Switch cases are excluded from that limit so enum switches can stay exhaustive. It also flags `Binding($draft)`, which can crash when SwiftUI reads a dismissed field after its draft becomes nil.
- `./scripts/test-native-core.sh` runs the Release tests for the shared photo and calendar code.
- `./scripts/test-journal-visits.sh` checks paging, Review, merges, photo assignments, visit dates and Stats.
- `./scripts/test-imports.sh` checks provider parsing, calendar and reservation imports, exports, guide patches and recovery.
- `./scripts/test-photo-refresh.sh` checks scan progress, checkpoint recovery, cancellation and unresponsive reads with a simulated library.
- `./scripts/benchmark-library-scan.sh --check` checks Photos and Calendar permissions for the Mac benchmark app without prompting. Omit `--check` to time a fresh PhotoKit, EventKit and Vision scan. macOS may request full access to both libraries again after a rebuild. The benchmark attempts each photo and video once using local thumbnails, prints elapsed times and aggregate counts, and removes its temporary journal on exit. Compare runs with the same asset, match and failure counts. The timer excludes compilation, permission prompts and UI rendering.
  A successful scan saves the signed app and its code hash under `.build/library-scan/` and prints a build ID. Use `./scripts/benchmark-library-scan.sh --reuse ID` to run that exact executable with the current guide and a fresh journal. It checks access first and stops if either permission is missing. Add `--check` to check permissions only. A reused build excludes later source edits.
  For repeated profiling, set `PALATE_BENCHMARK_SIGNING_IDENTITY` to the same local Apple Development signing identity for each build. This lets macOS recognize the benchmark after code changes. By default the script signs each build ad hoc.

The distribution command is `./native/ios/Build/submit.sh`. It refreshes the bundled guide, archives the app, uploads native symbols and sends the signed build to App Store Connect. [Release reporting configuration](docs/crash-reporting.md)
