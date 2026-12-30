# Calendar and reservation import profiling

December 2, 2026. Palate 1.5.0 build 94 contains the spinner removal and the earlier native performance work. The import profiles below compare that code with the subsequent changes on main. [Per-run measurements](import-performance-samples.json)

## App opening

Palate displayed an animated UIKit loading screen unconditionally while SQLite prepared the first journal page. A second spinner could appear when automatic photo refresh began after launch. Build 94 uses the same static artwork as the system launch screen until the app can present the saved journal, onboarding or recovery. Automatic photo refresh still reports its status and percentage.

A disposable simulator reproduced the old spinner by holding a writer transaction while the app opened a journal that needed migration. With the same lock, the updated app displayed only the static artwork. Releasing the lock restored the populated journal. A simulated incompatible database brought up the recovery action. Repairing that fixture and tapping Try Again restored the saved cards. A clean installation reached onboarding.

The three arm64 Release builds opened the same journal of 1,200 confirmed visits, 305 pending visits and 3,006 photo records on an iPhone 17 Pro simulator running iOS 26.5. Twelve terminated-process XCTest launches per build ran in counterbalanced order. A separate screen capture series bracketed the first saved restaurant name. It used eight interleaved launches per native build and six Expo launches. All 12 fixture preferences survived the native upgrade.

| Measurement | Expo 1.4.3 | Native control | Build 94 |
|---|---:|---:|---:|
| First frame, mean | 0.608 s | 0.531 s | 0.528 s |
| First saved card, median sampled interval | 1.096–1.143 s | 0.793–0.844 s | 0.749–0.798 s |

## Calendar enrichment and import

Five alternating pairs of Release runs used an actual EventKit store on a disposable iOS 26.5 simulator, 3,000 journal visits and 9,000 restaurant suggestions. Enrichment attaches calendar events to existing visits. Calendar import searches past reservations and presents new visits to approve. These operations have separate timings.

| Operation | Build 94 | Updated |
|---|---:|---:|
| Enrichment, empty selected calendar | 43.55 ms | 15.68 ms |
| Enrichment, empty calendar after relaunch | 43.85 ms | 17.22 ms |
| Enrichment, mixed calendar on the first pass | 142.66 ms | 114.29 ms |
| Enrichment, mixed calendar after relaunch | 94.15 ms | 36.36 ms |
| Import candidates after relaunch, derived guide index already on disk | 323.06 ms | 151.35 ms |
| Forced candidate refetch in the same process | 59.40 ms | 79.40 ms |

On relaunch the updated app still fetched all 355 matching raw EventKit records in the mixed fixture. It first compares event and visit times. Only visits that could overlap need their ordered restaurant suggestions and detailed matching. The matcher runs outside the journal actor. The writer verifies that the visit and its suggestions still match the input and that calendar authorization and selection remain current before committing. All five pairs produced the same answers. Each import found and accepted 284 reservations. Retrying accepted zero.

Four pairs on a dense fixture with 768 visits overlapping 160 events linked all 768 visits in both builds. Full enrichment took 103.66 ms before and 104.55 ms after. Queuing the 64-card Home query during ranking took 0.875 ms before and 0.846 ms after. In separate runs, changing the calendar selection or cancelling while a writer was busy prevented stale links and miss records from being committed. With the reading app terminated, a separate EventKit process added, moved, retitled and deleted an event. The next launch reflected each edit despite the retained SQLite miss records.

The purgeable on-disk index contains normalized guide restaurant names and IDs. On this guide it occupied 332,943 bytes. A rebuild took about 387–395 ms against a 323 ms baseline import, so the first import after eviction or a guide change is slower. A missing, truncated or checksum-invalid cache rebuilt correctly. Adding, renaming and removing active or historical guide rows under the same edition also produced the expected ordered candidates. It checks a digest of the active and historical guide rows, the normalization version, app build, OS and locale before reuse. Validating that digest costs time on a forced refetch, as the table shows. EventKit is read afresh after relaunch so changes made while the app was closed can affect the next result. Apple’s store identifier identifies the database, and a change notification calls for refetching accessed events. [Event store identity](https://developer.apple.com/documentation/eventkit/ekeventstore/eventstoreidentifier) · [EventKit change notifications](https://developer.apple.com/documentation/eventkit/ekeventstorechangednotification)

## Reservation review

The fallback for a booking without coordinates normalized every current and historical guide name on the same SQLite actor used by Home. A hit and a miss both paid for the full scan. The provider review screen now owns a read-only connection and a normalized name index. The index is built on demand and its connection uses a WAL snapshot. A change to the database triggers a rescan. Names whose bytes match can reuse their normalized form. Closing the review releases the reader.

Three paired Release runs on the iOS 26.5 simulator used 12,000 visits and 30,492 projected guide rows. The harness supplied an empty MapKit response to exercise the offline fallback. The timings exclude provider network latency. Times are medians. The foreground measurement requested the normal 64-card Home page while a cold import was in progress.

| Operation | Build 94 | Updated |
|---|---:|---:|
| First offline name lookup | 228.7 ms | 209.5 ms |
| Repeat review with the same names | 226.8 ms | 5.7 ms |
| Previously unseen name with no match | 225.0 ms | 5.3 ms |
| Repeated hit | 226.7 ms | 5.3 ms |
| Review after an ordinary journal save | 223.8 ms | 12.4 ms |
| Concurrent Home read during the first lookup | 226.0 ms | 4.7 ms |

The helper's retained physical footprint after the first lookup rose from 11.52 to 13.91 MiB. Peak footprint rose from 21.56 to 24.52 MiB. Releasing the review's reader after writes reduced footprint from 14.11 to 12.19 MiB. A smaller 256-name cache took about 230 ms for new misses and after journal saves. The index contains guide names and row identifiers. Review exclusions and final matches are read from the same snapshot. When the existing normalizer produces an empty key for a restaurant name, lookups now compare its original trimmed characters. This preserves distinct names such as 寿司 and 麺屋. Provider source IDs keep their existing format.

### Saving and applying selections

Eight counterbalanced optimized arm64 macOS runs per version used the same fresh synthetic journal. The 240 bookings spanned Resy, Tock and OpenTable equally. Every run checked all selected source IDs and restaurants, 80 guide matches, 80 located bookings without a guide match, 16 reused pending visits and 80 dismissal fingerprints. Retrying added zero visits and left zero pending reviews.

| Operation | Build 94 | Updated |
|---|---:|---:|
| Save 240 bookings for review | 1.77 ms | 1.81 ms |
| Reload 240 bookings | 2.45 ms | 2.48 ms |
| Approve 160 bookings | 10.42 ms | 10.49 ms |
| Dismiss 80 bookings | 0.76 ms | 0.76 ms |
| Retry all 240 | 1.01 ms | 1.02 ms |

The write timings are effectively unchanged. The measured reservation gains come from locating bookings and reading provider pages.

### Resy pagination

The old reader archived and parsed the entire account page after a fixed wait. WebKit can receive another page between polls, or mount the past-history section before its first cards appear. The updated reader watches for native layout changes and checks the card count and loading state in WebKit’s isolated client world. Full archives still supply booking details. The importer validates the provider origin and account path, checks for shrinking history and restores the original scroll position on exit. [WebKit content worlds](https://developer.apple.com/documentation/webkit/wkcontentworld/defaultclient)

Each synthetic page ran three times per build in a real iOS 26.5 simulator WKWebView. No provider account or live network requests were part of these measurements.

| Page behavior | Build 94 | Updated |
|---|---:|---:|
| 23 records, pages arrive promptly | 746 ms | 377 ms |
| 13 records, next page starts late | 10 records | 13 records |
| 13 records, fixed page height | 10 records | 13 records |
| Cards appear after the section mounts | Error | 3 records |
| History ends at exactly 10 | 358 ms, 2 archives | 1,541 ms, 1 archive |

A permanently visible loader timed out in 20 seconds with one archive and 27 lightweight checks. Disabling the status probe still returned all 13 records through the archive fallback. Cancellation, sign-out, exact-empty history, malformed rows and the wrong origin were checked. The build measured above waited 1.5 seconds for activity. A silent 1.25-second delay returned all 13 records. A silent 2.2-second delay returned only 10.

On December 30, the reader switched to observing rendered cards and waiting for layout before restoring the scroll position. In three more iOS 26.5 simulator runs, the silent 2.2-second case and a page that started with a visible loader both returned all 13 records. Resy exposes no explicit end marker at multiples of ten. The reader now allows 2.5 seconds without a loader or new cards, so a longer silent delay can still truncate the result.
