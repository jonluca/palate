import BatchAssetInfoCore
import Foundation

@main
struct PhotoRefreshTests {
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let db = try PalateDatabase(url: dir.appendingPathComponent("fixture.db"))
    let scanner = PhotoMetadataScanner()
    let known = KnownLibrary(count: 513)
    let result = try await scanner.ingest(database: db, automatic: true, reader: known) {
      await known.record($0, $1)
    }
    let events = await known.progress
    let ranges = await known.ranges
    precondition(events == [0, 256, 512, 513])
    precondition(ranges == [0..<256, 256..<512, 512..<513])
    precondition(!result.needsGrouping && result.inserted == 0)
    let checkpoint = try await db.checkpoint()
    precondition(checkpoint.contains("next"))
    print("Passed malformed checkpoint recovery and progress across known-only pages")

    let failure = KnownLibrary(count: 600, failAt: 256)
    do {
      _ = try await scanner.ingest(database: db, automatic: true, reader: failure) { _, _ in }
      preconditionFailure("A failed page must not advance the checkpoint")
    } catch PhotoScanError.libraryUnresponsive {}
    let interrupted = try await db.checkpoint()
    precondition(interrupted == checkpoint)

    for stopAt in [0, 256, 513] {
      let task = Task {
        try await scanner.ingest(database: db, automatic: true, reader: KnownLibrary(count: 513)) {
          done, _ in
          if done == stopAt { withUnsafeCurrentTask { $0?.cancel() } }
        }
      }
      do {
        _ = try await task.value
        preconditionFailure("A paused scan must not advance the checkpoint")
      } catch is CancellationError {}
      let stored = try await db.checkpoint()
      precondition(stored == checkpoint)
    }
    _ = try await scanner.ingest(database: db, automatic: true, reader: KnownLibrary(count: 0)) {
      _, _ in
    }
    let resumed = try await db.checkpoint()
    precondition(resumed != checkpoint)
    print("Passed failed and paused reads, final page cancellation and empty delta resume")

    let (entered, waiting) = AsyncStream<CheckedContinuation<Int, Never>>.makeStream()
    let paused = Task {
      try await PhotoLibraryReader.read {
        await withCheckedContinuation { waiting.yield($0) }
      }
    }
    var pending = entered.makeAsyncIterator()
    let held = await pending.next()!
    paused.cancel()
    do {
      _ = try await paused.value
      preconditionFailure("Pausing must release the caller before PhotoKit returns")
    } catch is CancellationError {}
    held.resume(returning: 1)
    print("Passed pause while waiting on a non-cancellable photo read")

    // Simulate a PhotoKit call that cannot be interrupted, then return a late value.
    let (started, ready) = AsyncStream<CheckedContinuation<Int, Never>>.makeStream()
    let delayed = Task {
      try await PhotoLibraryReader.read(timeout: .milliseconds(100)) {
        await withCheckedContinuation { ready.yield($0) }
      }
    }
    var iterator = started.makeAsyncIterator()
    let late = await iterator.next()!
    do {
      _ = try await delayed.value
      preconditionFailure("A stalled read should time out")
    } catch PhotoScanError.libraryUnresponsive {}
    late.resume(returning: 42)
    let next = try await PhotoLibraryReader.read { 43 }
    precondition(next == 43)
    print("Passed unresponsive read deadline, late result isolation and retry")

    let analyzer = PhotoFoodAnalyzer()
    typealias Callback = @Sendable ([PhotoAssetClassificationOutcome]) -> Void
    let (callbacks, pendingPage) = AsyncStream<Callback>.makeStream()
    let (cancellations, cancelled) = AsyncStream<Void>.makeStream()
    let analysis = Task {
      try await analyzer.classifyPage { @Sendable complete in
        pendingPage.yield(complete)
      } cancel: { @Sendable in
        cancelled.yield()
      }
    }
    var pages = callbacks.makeAsyncIterator()
    let finishLate = await pages.next()!
    analysis.cancel()
    do {
      _ = try await PhotoLibraryReader.read(timeout: .seconds(2)) { try await analysis.value }
      preconditionFailure("Cancelling analysis must release the caller without a completion")
    } catch is CancellationError {
    } catch PhotoScanError.libraryUnresponsive {
      finishLate([])
      preconditionFailure("Pause still waits for the classification callback")
    }
    cancelled.finish()
    var stops = cancellations.makeAsyncIterator()
    let stopped = await stops.next() != nil
    precondition(stopped)
    let retried = try await analyzer.classifyPage { @Sendable complete in
      finishLate([.failure(assetId: "late", message: "cancelled")])
      complete([.failure(assetId: "new", message: "unavailable")])
    } cancel: { @Sendable in
      preconditionFailure("Completed analysis was cancelled")
    }
    precondition(retried.map(\.assetId) == ["new"])
    print("Passed cancellation during food analysis, late result isolation and retry")
    try await checkAnalysis(db, analyzer)
  }

  private static func checkAnalysis(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.execute(PalateSchema.pendingVisionIndex)
      try $0.script(
        """
        ALTER TABLE photos ADD COLUMN allLabels TEXT;
        INSERT INTO food_keywords(keyword,createdAt) VALUES(' plate ',1);
        INSERT INTO visits(id,status,startTime,endTime,centerLat,centerLon) VALUES
          ('small','pending',1,2,1,1),('skip','rejected',3,4,1,1),('large','confirmed',5,6,1,1);
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<136)
        INSERT INTO photos(id,uri,creationTime,visitId)
          SELECT 'p'||i,'file',i,CASE WHEN i<6 THEN 'small' WHEN i=6 THEN 'skip' ELSE 'large' END FROM n;
        INSERT INTO automatic_photo_deep_scan_queue(assetId) SELECT id FROM photos WHERE creationTime<7;
        """)
    }
    func run(_ scope: PhotoFoodAnalyzer.Scope) async throws -> PhotoFoodAnalyzer.Result {
      try await analyzer.analyze(database: db, scope: scope, progress: { _, _ in }) { ids in
        ids.reversed().compactMap { id in
          guard id != "p0" else { return nil }  // Unavailable in Photos.
          let label = id == "p1" || id == "p7" ? "PLATE" : "landscape"
          return .success(.init(assetId: id, labels: [.init(identifier: label, confidence: 0.8)]))
        }
      }
    }
    let automatic = try await run(.automatic)
    precondition(automatic.analyzed == 5 && automatic.failed == 1 && automatic.food == 1)
    let attempt = try await db.read { try $0.first("SELECT attemptCount FROM automatic_photo_deep_scan_queue WHERE assetId='p0'") }
    precondition(attempt?.int("attemptCount") == 1)
    let retry = try await run(.visit("small"))
    precondition(retry.analyzed == 0 && retry.failed == 1)
    let queued = try await PhotoFoodAnalyzer.pendingCount(db, scope: .automatic)
    precondition(queued == 0)
    try await db.write { db in
      let failed = try db.first("SELECT foodDetectionFailureCount n FROM photos WHERE id='p0'")
      precondition(failed?.int("n") == 3)
      try db.execute("UPDATE photos SET foodDetected=0 WHERE id='p6' AND foodDetected IS NULL")
      precondition(db.changes == 1)
    }
    let quick = try await run(.quick)
    let full = try await run(.all)
    let positive = try await db.read { try $0.first("SELECT count(*) n FROM visits WHERE foodProbable=1") }
    precondition(quick.analyzed == (PhotoAssetVisitFoodDetectionStrategy.resolve() == .rank3BulkTailV1 ? 1 : 26))
    precondition(quick.analyzed + full.analyzed == 130 && quick.food == 1 && positive?.int("n") == 2)
    print("Passed automatic exclusions, retry limits, quick sampling and multi-page food analysis")
  }
}
