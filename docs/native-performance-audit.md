# Native iOS performance audit

December 2, 2026. The control was native commit `35e15a8` on the same machine and data as each candidate. The app opens its existing journal, imports, selections and offline guide in place. The changes use the existing schema and package dependencies.

## Launch with the same journal

Expo 1.4.3, the native control and the updated Release ran on the same iPhone 17 Pro simulator with iOS 26.5. Each used 1,200 confirmed visits, 305 pending visits, 3,006 photo records and the same 12 persisted preferences. Native was installed over Expo and the optimized native app over the control. Photos permission was granted before measurement. Each column has six terminated-process XCTest launches and six separate screen-recorded launches with warm OS caches. The intervals bracket the first frame containing the saved restaurant's name.

| Metric | Expo | Native control | Updated native |
|---|---:|---:|---:|
| First app frame, XCTest mean | 0.601 s | 0.534 s | 0.534 s |
| First saved card, median sampled interval | 1.125–1.174 s | 0.724–0.775 s | 0.724–0.773 s |

The updated native app still presents the populated journal ahead of Expo. Both native intervals overlap. The large gains in the search, import and export kernels apply when those operations run. The runs used a seeded journal and a simulator with local photo permissions. [Individual measurements](native-performance-audit.json)

## Work removed

| Release workload | Control | Updated |
|---|---:|---:|
| Recompute suggestions for 192 eligible visits, iOS simulator | 18.86 s | 10.79 ms |
| Recompute suggestions for 5,900 eligible visits, macOS | 33.51 s | 102.76 ms |
| Normalize 30,777 guide names, iOS simulator | 641 ms / 277 MiB | 202 ms / 52 MiB |
| Export 12,000 visits and 36,000 photo records to JSON, iOS simulator | 357 ms / 95 MiB | 293 ms / 42 MiB |
| Prepare an empty-journal scan of 10,006 PhotoKit assets, iOS simulator | 222 ms / 11.61 MiB | 78 ms / 2.94 MiB |
| Deliver the first 1,000 metadata records from that scan | 239 ms | 94 ms |
| Deliver all 10,006 metadata records | 402 ms | 245 ms |
| Plan a Vision rescan of 100 eligible photos out of 39,853, iOS simulator | 6.9–8.7 ms | 0.17–0.20 ms |

MiB for normalization and export is peak process resident memory. The PhotoKit figure is the change in process physical footprint during preparation. Each measures a different kind of memory cost. The iOS SQL, export and normalization numbers are medians of four alternating Release pairs. The 5,900-visit run is one full transaction per implementation on macOS. Running the smaller 192-visit case four times per implementation on macOS also gave 1,079 ms and 10.30 ms. The magnitude of the old query regression depended on the SQLite runtime.

**Catalog updates.** The old execution plan could scan the current edition of the guide separately for every pending visit. The query now enumerates eligible visits, probes the spatial R-tree and looks up only those restaurant rows. Within 84° of the equator it also bounds longitude, with the full range allowed near the date line and poles. Exact distance, the 100 m primary threshold, 200 m eligibility, deterministic ordering and the five-suggestion limit still decide the result. Old and new outputs matched for candidate IDs, ranking, distances, primary IDs, metadata and saved selections. Separate fixtures covered both sides of the date line, the polar fallback and points around both cutoffs. These timings cover suggestion regeneration, a stage of installing a guide. [SQLite join order](https://www.sqlite.org/optoverview.html#manual_control_of_query_plans_using_cross_join) · [SQLite R-tree](https://www.sqlite.org/rtree.html)

**Calendar and reservation names.** A compiled, anchored expression screens for all the existing reservation prefixes in a single pass. Matching text still goes through the original ordered rules. A failed individual regex match now returns the input string before Foundation allocates replacement text. Every normalized result matched the control on the entire bundled guide and 2,400 generated multilingual or prefixed event titles. Six alternating macOS Release pairs measured 597 → 201 ms and 259 → 35 MiB peak RSS on the guide. Event-title cleanup measured 329 → 183 ms and 135 → 34 MiB.

**Export.** CSV requests only its output columns. JSON writes encoded bytes directly and releases temporary Foundation objects after each visit. The reader still holds a consistent SQLite snapshot while writing to a temporary file. Six macOS Release pairs measured 302 → 275 ms and 73 → 19 MiB for full JSON. Without photos, JSON used 67 → 14 MiB. CSV took 130 → 118 ms. CSV bytes matched, as did all decoded JSON fields, arrays and ordering after excluding the export timestamp. Checks covered all status filters, empty results and both photo settings. [Apple on autorelease pools in loops](https://developer.apple.com/library/archive/documentation/Cocoa/Conceptual/MemoryMgmt/Articles/mmAutoreleasePools.html)

**Photos and Vision.** With zero exclusions, a scan can page directly through PhotoKit's retained fetch result. Journals with known assets still apply the existing exclusion rules. Five fresh process pairs read an actual simulator PhotoKit library of 10,000 generated images and six stock assets. All returned metadata and ordering matched. For Vision, a bounded probe of the pending index decides whether to count photos only for the affected visits or use the existing dense scan. The query streams candidates directly into its ordered plan. The measured gain covers selecting work before inference. The classifier, its sampling rule and photo download policy are unchanged.

## Interactive search

Home can refine its previous guide results when the complete result fit within the 50-row limit and the guide revision, search scope and success state still match. An ASCII extension can only narrow that complete result. Capped pages, refreshes, edits that change Unicode composition, and other mismatches take the full lookup path. The saved-restaurant picker chooses between a confirmed-visit scan for sparse histories and filtering names first for denser ones. The second plan hydrates and counts only the displayed page. A nine-density comparison put the crossover near one confirmed visit per three restaurants.

| Warm iOS 26.5 simulator workload | Control | Updated |
|---|---:|---:|
| Picker, broad term, 240 restaurants and 6,000 confirmations | 6.816 ms | 0.659 ms |
| Picker, specific term on that journal | 4.005 ms | 0.145 ms |
| Picker, no match on that journal | 3.900 ms | 0.125 ms |
| Picker, broad term, 12,240 restaurants and 12,005 confirmations | 14.363 ms | 6.134 ms |
| Picker, broad term, 12,240 restaurants and five confirmations | 0.034 ms | 0.031 ms |
| Guide, nine edits including typing, deletion and repeat | 56.874 ms | 40.934 ms |

These are medians from 20 measured runs of each set of reads. On the sparse fixture a specific lookup moved from 0.018 to 0.022 ms. Keeping the table count inside its own scalar subquery lets SQLite answer it using its fast count operation. The first guide read still searches the catalog. On six synthetic host fixtures, 828 ordered picker pages, 852 incremental guide steps and 276 single guide reads matched the control. Cases included results outside the first 50, combining marks, deletion, changed membership, renamed restaurants and changed revisions. A direct failure replay forced the guide sort to fail, then a saved-page append to fail, repaired the connection and retried. The next prefix returned all 50 expected guide results.

## Memory and cache policy

| Warm workload on a 31.9 MiB macOS journal | File-backed WAL | Private SQLite copy in RAM |
|---|---:|---:|
| Setup | 2.77 ms | 15.76 ms |
| Physical footprint growth | 2.9 MiB | 37.8 MiB |
| Guide search | 6.34 ms | 6.21 ms |
| Saved-place picker | 0.71 ms | 0.74 ms |
| City map | 1.52 ms | 1.52 ms |
| World map | 11.83 ms | 11.86 ms |

Eleven fresh macOS processes per configuration measured setup and warm reads. The RAM copy used roughly 35 MiB more to perform the same reads. File-backed WAL also preserves the normal writer and coherent export snapshots. The shipping SQLite connection requests an 8 MiB pager target, memory-backed temporary storage and a 64 MiB mapping. On the iOS 26.5 simulator, Apple SQLite 3.51.0 reported a compile-time maximum mapping of 20 MiB. Requests for zero, 20 and 64 MiB read back as zero, 20 and 20 MiB. The connection also reported a five-second busy timeout, an 8 MiB pager target, 4 KiB pages, WAL, NORMAL synchronization, in-memory temp storage and foreign keys enabled. SQLite faults mapped pages as needed. Prepared statements and column lookups are reused in a bounded 96-entry cache. A larger application-level cache needs a measured hit rate, byte budget and an invalidation key tied to the underlying data. The app's last good guide stays on disk and can be used offline. [SQLite memory mapping](https://www.sqlite.org/mmap.html) · [SQLite pragmas](https://www.sqlite.org/pragma.html)

The image preheater has separate limits of 24 request keys and 16 MiB of estimated pixels. In the simulator, two displays of the same asset, size and fill mode issued one image request. Changing the fill mode issued a second. Sixty preheat candidates produced 24 active requests, then zero after releasing the view. A PhotoKit library mutation invalidated the cache and the next display issued a fresh request. More selective invalidation might benefit busy libraries, once there is a measured miss rate attributable to unrelated edits. Gallery preheating already covers the current image and two neighbors on either side. [PhotoKit caching](https://developer.apple.com/documentation/photos/phcachingimagemanager) · [NSCache cost limits](https://developer.apple.com/documentation/foundation/nscache/totalcostlimit)

The Vision comparison included empty, sparse, medium and fully pending journals. At 100 pending rows, SQLite VM instructions fell from 665,798 to 9,889 with statistics present. At 39,853 pending, elapsed time was 46.52 → 45.52 ms under the same conditions. The dense query path avoids penalizing a first scan. Adding an autorelease pool every 256 assets on the half-known library saved about 2.3 MiB at peak and added about 11 ms, so the indexed scan retains its existing implementation.

## Compiler and dependency decisions

Six generic-device arm64 archives used Xcode 27.2 and Swift 6.4.2, the locked packages and the same baseline source. These are installed executable sizes. The local ZIP uses the same compression for each variant. Apple applies its own thinning, signing and compression.

| App target | Executable | Sum of 40 query CPU medians | Stats, 6,000 confirmed visits |
|---|---:|---:|---:|
| Shipping speed optimization and WMO | 9,535,936 B | 118.27 ms | 14.56 ms |
| Size optimization and WMO | 9,098,048 B | 116.28 ms | 15.50 ms |
| Speed and Swift ThinLTO | 9,550,272 B | 116.86 ms | 14.54 ms |
| Speed and Swift full LTO | 9,468,416 B | 115.94 ms | 14.90 ms |

- **Keep `-O -whole-module-optimization`.** Size mode saved 437,888 executable bytes, 0.74% of the installed app and 0.53% of the compressed payload. Its map queries were faster and its Stats report was slower in all eight paired runs. Full LTO saved 67,520 executable bytes and also had a slower median Stats report. The existing Archive strips dead code and symbols, retains an external dSYM and has testability disabled. The Clang-only ThinLTO archive produced the same executable size as the control. The measured Swift variants used the actual Swift driver LTO flags. [Xcode build settings](https://developer.apple.com/documentation/xcode/build-settings-reference) · [Swift WMO](https://www.swift.org/blog/whole-module-optimizations/) · [Swift size optimization](https://www.swift.org/blog/osize/)
- **Keep safety checks and compiler-selected inlining.** A blanket `-Ounchecked`, unsafe floating-point math, forced inlining, or cross-module library evolution adds a correctness or size tradeoff without a demonstrated Palate gain. PGO is worth testing only with profiles spanning launch, large journals, scrolling, imports and Stats on devices. The same workload diversity matters for adopting a faster query aggregate as a shipping default.
- **Keep system SQLite and the offline guide.** The two bundled SQLite guides account for 49,524,736 bytes, 83.2% of the control archive, and both have zero free pages. Repacking for a smaller binary would need to preserve versioned artifact hashes, last-good fallback and offline launch. A GRDB migration could make a future reader pool easier to maintain. Current timings give no performance reason to rewrite this layer. A macOS trigram FTS5 prototype on 30,484 names took 225 ms to build and added 2,146,304 bytes. Its MATCH query found zero rows for “ma” where literal search found 2,931. Both found 171 for “mas”. A future FTS path would need a short-term fallback, Unicode parity and a budget for maintaining the index. [GRDB performance](https://github.com/groue/GRDB.swift/wiki/Performance) · [SQLite FTS5](https://sqlite.org/fts5.html)
- **Keep the existing image pipeline.** PhotoKit already decodes to request size, batches asset resolution, coalesces in-flight requests and preheats a bounded window. The disposable final-image cache has a 32 MiB cost target and a 64-image count target. The separate cache holds up to 256 asset handles. An additional Nuke/Kingfisher image cache would need a separate remote-image workload to justify its cost. [Apple's caching image manager](https://developer.apple.com/documentation/photos/phcachingimagemanager) · [Nuke's supported workloads](https://github.com/kean/Nuke)
- **Keep domain data structures small.** The standard library's arrays, dictionaries and sets serve the current hot paths. A specific front-removal queue, priority queue or ordered-collection hotspot is a reason to consider Swift Collections. The measured improvements here came from touching fewer records and allocating fewer temporary objects. [Swift Collections](https://github.com/apple/swift-collections)
- **Retain configured crash reporting.** All 60 load commands in the device executable reference Apple libraries. The link map assigns about 1.78 MB of instructions to Sentry and 0.98 MB to Firebase/Google/Promises. Four pre-main C/C++ constructors come from Sentry and nine Objective-C load hooks come from the SDKs together. An archive with Sentry removed saved 3.04 MB installed and 1.21 MB compressed, and lost its configured crash collector. A distinct no-collector distribution would be a product choice. Firebase configuration is already deferred until after the journal frame. Measuring these hooks on a signed device is necessary to assign them a launch cost. [Apple launch guidance](https://developer.apple.com/documentation/xcode/reducing-your-app-s-launch-time)

## Next measurements

The [calendar and reservation import profile](import-performance.md) follows up on the enrichment, reservation review and Resy pagination items below.

| Priority | Workload | Experiment and decision criterion |
|---|---|---|
| 1 | Physical-device launch, scrolling and photo analysis | Capture cold, warm and resumed launches, time to saved content, p95 frame hitches, peak physical footprint, thermal state and power during a sustained scan. Measure how far an in-flight PhotoKit download or Vision page can exceed the automatic scan’s 30-second soft budget. Include an older supported phone, a large library and iCloud-only assets. Use the saved-content signposts, SwiftUI Instruments, Allocations and Power Profiler. |
| 2 | Calendar enrichment across launches | A per-process UUID invalidates the persisted miss cache on relaunch. Measure repeat EventKit reads with identical selections. Cross-launch reuse needs a reliable invalidation signal for calendar edits made while Palate was closed. |
| 3 | Reservation import and foreground contention | One unresolved reservation can normalize the whole guide while holding the database actor. Measure concurrent Home and import waits. Compare a version-keyed normalized-name lookup with a dedicated read snapshot, including guide replacement and additional memory. |
| 4 | Resy pagination | The WebKit importer can create a full web archive every 350 ms while waiting for another page. Profile a delayed response and compare a cheap DOM-change probe plus one final snapshot. Check partial pages, authentication and cancellation. |
| 5 | Catalog networking and export remnants | Guide refresh has an ETag and coalesces requests, and the 15-minute successful-check timer resets on relaunch. Count avoidable requests before choosing a persisted freshness policy. A killed export can leave a partial file. Measure retained disk use and verify the handling of active concurrent exports before restoring the old age-based sweep. |

The Home list already pages 64 saved restaurants at a time and uses identifiable rows, cancellation and a generation check when applying results. If SwiftUI Instruments shows unrelated work after a journal change, compare the current single store revision with separate revisions for visit membership, guide edition and presentation. Preserve the behavior of edits that affect several screens. Measure view-update count and hitch duration before adopting a finer invalidation scheme. [Apple on SwiftUI performance](https://developer.apple.com/videos/play/wwdc2025/306/)

For field results, track launch distributions, hangs, memory and energy by build using MetricKit and Xcode Organizer. Use signposts for time to the first populated card and work queued behind a long database operation. The simulator results above cannot establish battery savings, production p95, or iCloud download time. The paired iPhone required its passcode. The freshly built macOS profiler reported undetermined Photos authorization, so this pass measured the generated simulator library. [MetricKit](https://developer.apple.com/documentation/metrickit) · [SwiftUI Instruments](https://developer.apple.com/videos/play/wwdc2025/306/) · [Power Profiler](https://developer.apple.com/documentation/xcode/measuring-your-app-s-power-use-with-power-profiler) · [Apple memory guidance](https://developer.apple.com/documentation/xcode/reducing-your-app-s-memory-use)

The repository includes native profilers for matching, PhotoKit reads, Vision, thumbnail scrolling and preheating. Use the same data, Release configuration and permission state for comparisons. [Profiler commands and fixtures](../NativeProfiler/README.md)
