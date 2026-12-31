import BatchAssetInfoCore
import Foundation

@main
struct PhotoRefreshTests {
  static func main() async throws {
    await BackgroundPhotoRefreshTests.run()
    let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let db = try PalateDatabase(url: dir.appendingPathComponent("fixture.db"))
    try await PhotoMetadataScannerTests.run(db)
    let scanner = PhotoMetadataScanner()
    let known = KnownLibrary(count: 513)
    let result = try await scanner.ingest(database: db, reader: known) {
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
      _ = try await scanner.ingest(database: db, reader: failure) { await failure.record($0, $1) }
      preconditionFailure("A failed page must not advance the checkpoint")
    } catch PhotoScanError.libraryUnresponsive {}
    let partial = await failure.progress
    precondition(partial == [0, 256])
    let interrupted = try await db.checkpoint()
    precondition(interrupted == checkpoint)

    for stopAt in [0, 256, 513] {
      let task = Task {
        try await scanner.ingest(database: db, reader: KnownLibrary(count: 513)) {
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
    _ = try await scanner.ingest(database: db, reader: KnownLibrary(count: 0)) {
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
    try await checkLargeLibrary(db, analyzer)
    try await checkDeferredRetries(db, analyzer)
    try await checkLocalLibrary(db, analyzer)
    try await checkInterruptedAnalysis(db, analyzer)
    try await checkOverlap(db, analyzer)
    try await checkKeywordResults(db, analyzer)
    try await checkBackground(db, analyzer)
    try await checkBufferedQueue(db, analyzer)
    try await checkGroupingResume(db, scanner)
  }

  private static func checkGroupingResume(_ db: PalateDatabase, _ scanner: PhotoMetadataScanner) async throws {
    try await db.write {
      try $0.script("""
        INSERT INTO photos(id,uri,creationTime,latitude,longitude) VALUES
          ('ignored','file',1,34,120), ('partial','file',2,34,NULL), ('invalid','file',3,92,120);
        INSERT INTO manually_unlinked_photos VALUES('ignored');
        """)
    }
    let unchanged = try await scanner.ingest(database: db, reader: KnownLibrary(count: 0)) { _, _ in }
    precondition(!unchanged.needsGrouping)
    try await db.write { try $0.execute("UPDATE photos SET longitude=120 WHERE id='partial'") }
    let pending = try await scanner.ingest(database: db, reader: KnownLibrary(count: 0)) { _, _ in }
    precondition(pending.needsGrouping)
    print("Passed grouping resume with excluded, incomplete and invalid photo locations")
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
    // The older journal only queued the first visit. Even with no new metadata,
    // the automatic scan must pick up the rest of the library.
    let delta = try await PhotoMetadataScanner().ingest(database: db, reader: KnownLibrary(count: 0)) { _, _ in }
    precondition(!delta.needsGrouping && delta.inserted == 0)
    let automatic = try await run(.automatic)
    precondition(automatic.analyzed == 135 && automatic.failed == 1 && automatic.food == 2)
    let attempt = try await db.read { try $0.first("SELECT attemptCount FROM automatic_photo_deep_scan_queue WHERE assetId='p0'") }
    precondition(attempt?.int("attemptCount") == 1)
    let retry = try await run(.visit("small"))
    precondition(retry.analyzed == 0 && retry.failed == 1)
    let queued = try await PhotoFoodAnalyzer.pendingCount(db, scope: .automatic)
    precondition(queued == 0)
    try await db.read { db in
      let failed = try db.first("SELECT foodDetectionFailureCount n FROM photos WHERE id='p0'")
      precondition(failed?.int("n") == 3)
      let excluded = try db.hasRow("SELECT 1 FROM photos WHERE id='p6' AND foodDetected IS NULL")
      precondition(excluded)
    }
    let full = try await run(.all)
    let positive = try await db.read { try $0.first("SELECT count(*) n FROM visits WHERE foodProbable=1") }
    precondition(full.analyzed == 1 && full.food == 0 && positive?.int("n") == 2)
    print("Passed automatic catch-up on an empty delta, visit exclusions and retry limits")
  }

  private static func checkLargeLibrary(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<10000)
        INSERT INTO photos(id,uri,creationTime,visitId)
          SELECT 'new'||i,'file',i,CASE WHEN i<10000 THEN 'large' END FROM n;
        """)
    }
    let full = try await analyzer.analyze(database: db, scope: .all, progress: { _, total in
      precondition(total == 10_001)
    }) { ids in
      ids.map { id in
        let label = ["new0", "new9999", "new10000"].contains(id) ? "plate" : "landscape"
        return .success(.init(assetId: id, labels: [.init(identifier: label, confidence: 0.9)]))
      }
    }
    precondition(full.analyzed == 10_001 && full.food == 3 && full.failed == 0)
    let repeatScan = try await analyzer.analyze(database: db, scope: .all, progress: { _, _ in }) { _ in
      preconditionFailure("A rescan should reuse completed analysis")
    }
    precondition(!repeatScan.changed)
    print("Passed full analysis of 10,001 photos including late matches and an ungrouped photo")
  }

  private actor PageLog {
    private(set) var pages: [[String]] = []
    func append(_ ids: [String]) -> Int {
      pages.append(ids)
      return pages.count
    }
  }

  private static func checkDeferredRetries(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<129)
        INSERT INTO photos(id,uri,creationTime)
          SELECT printf('retry%03d',i),'file',1000.5 FROM n;
        """)
    }
    let order = (0..<130).map { String(format: "retry%03d", $0) }
    let log = PageLog()
    let result = try await analyzer.analyze(database: db, scope: .all, progress: { _, _ in }) { ids in
      let count = await log.append(ids)
      return ids.compactMap { id in
        if id == "retry063" || (count <= 3 && (id == "retry064" || id == "retry129")) { return nil }
        return .success(.init(assetId: id, labels: []))
      }
    }
    let pages = await log.pages
    precondition(pages.count == 5 && pages.prefix(3).flatMap { $0 } == order)
    precondition(pages[3] == ["retry063", "retry064", "retry129"] && pages[4] == ["retry063"])
    precondition(result.analyzed == 129 && result.failed == 1)
    let failures = try await db.read {
      try $0.rows("SELECT foodDetectionFailureCount n FROM photos WHERE id LIKE 'retry%' ORDER BY id")
    }
    precondition(failures.enumerated().allSatisfy { $0.element.int("n") == ($0.offset == 63 ? 3 : 0) })
    print("Passed tied dates, deferred retries after all fresh work and persistent failure limits")
  }

  private static func checkInterruptedAnalysis(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<64)
        INSERT INTO photos(id,uri,creationTime) SELECT 'resume'||i,'file',i FROM n;
        """)
    }
    let scan = Task {
      try await analyzer.analyze(database: db, scope: .all, progress: { done, _ in
        if done == 64 { withUnsafeCurrentTask { $0?.cancel() } }
      }) { ids in ids.map { .success(.init(assetId: $0, labels: [])) } }
    }
    do {
      _ = try await scan.value
      preconditionFailure("An interrupted scan must not report completion")
    } catch is CancellationError {}
    let resumed = try await analyzer.analyze(database: db, scope: .automatic, progress: { _, _ in }) { ids in
      precondition(ids == ["resume64"])
      return ids.map { .success(.init(assetId: $0, labels: [])) }
    }
    precondition(resumed.analyzed == 1)
    print("Passed automatic resume from the last completed page of a paused library scan")
  }

  private static func checkOverlap(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<64)
        INSERT INTO photos(id,uri,creationTime) SELECT 'ahead'||i,'file',i FROM n;
        """)
    }
    let (started, begin) = AsyncStream<Void>.makeStream()
    let (stopped, end) = AsyncStream<Void>.makeStream()
    // Fail cleanly if a regression prevents the overlapping page from starting.
    let deadline = Task {
      try await Task.sleep(for: .seconds(5))
      begin.finish()
    }
    defer { deadline.cancel() }
    let scan = Task {
      try await analyzer.analyze(database: db, scope: .localLibrary, progress: { done, total in
        precondition(done == 64 && total == 65)
        // The second page should already be running even while this callback waits.
        for await _ in started { break }
        withUnsafeCurrentTask { $0?.cancel() }
      }) { ids in
        if ids == ["ahead64"] {
          begin.yield(())
          defer { end.yield(()) }
          try await Task.sleep(for: .seconds(5))
          preconditionFailure("An interrupted read-ahead should have been cancelled")
        }
        return ids.map { .success(.init(assetId: $0, labels: [])) }
      }
    }
    do {
      _ = try await scan.value
      preconditionFailure("A paused scan reported completion")
    } catch is CancellationError {}
    end.finish()
    var iterator = stopped.makeAsyncIterator()
    let cancelled = await iterator.next() != nil
    precondition(cancelled)
    let resumed = try await analyzer.analyze(database: db, scope: .localLibrary, progress: { _, _ in }) { ids in
      precondition(ids == ["ahead64"])
      return ids.map { .success(.init(assetId: $0, labels: [])) }
    }
    precondition(resumed.analyzed == 1)
    print("Passed cancellation of the overlapping page and exact resume after the last commit")
  }

  private static func checkKeywordResults(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        INSERT INTO photos(id,uri,creationTime) VALUES
          ('label0','file',1),('label1','file',2),('label2','file',3),('label3','file',4);
        """)
    }
    let result = try await analyzer.analyze(database: db, scope: .all, progress: { _, _ in }) { ids in
      ids.map { id in
        var labels = [PhotoAssetClassificationLabel]()
        if id != "label0" {
          labels.append(.init(identifier: " PLATE ", confidence: id == "label2" ? 0.1 : 0.3))
        }
        if id == "label3" {
          labels.append(.init(identifier: "outdoor", confidence: 1))
          labels.append(.init(identifier: "plate", confidence: 0.9))
        }
        return .success(.init(assetId: id, labels: labels))
      }
    }
    precondition(result.analyzed == 4 && result.food == 2)
    try await db.read { db in
      let rows = try db.rows("SELECT allLabels,foodLabels,foodConfidence FROM photos WHERE id LIKE 'label%' ORDER BY id")
      precondition(rows[0].string("allLabels") == "[]" && rows[0].string("foodLabels") == "[]")
      precondition(rows[1].string("allLabels") == rows[1].string("foodLabels"))
      precondition(rows[1].double("foodConfidence") == Double(Float(0.3)))
      precondition(rows[2].string("foodLabels") == "[]" && rows[2].double("foodConfidence") == 0)
      precondition(rows[3].double("foodConfidence") == Double(Float(0.9)))
      let data = Data((rows[3].string("foodLabels") ?? "").utf8)
      let matches = try JSONDecoder().decode([PhotoFoodAnalyzer.Label].self, from: data)
      precondition(matches.map(\.label) == [" PLATE ", "plate"])
    }
    print("Passed keyword reuse, per-photo thresholds, best confidence and label ordering")
  }

  private static func checkLocalLibrary(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<64)
        INSERT INTO photos(id,uri,creationTime,foodDetectionFailureCount)
          SELECT 'missing'||i,'file',i,2 FROM n;
        """)
    }
    let tracker = KnownLibrary(count: 65)
    let local = try await analyzer.analyze(database: db, scope: .localLibrary, progress: {
      await tracker.record($0, $1)
    }) { _ in [] }
    let progress = await tracker.progress
    precondition(progress == [64, 65] && local.failed == 65 && local.analyzed == 0)
    let remaining = try await PhotoFoodAnalyzer.pendingCount(db, scope: .all)
    precondition(remaining == 65)
    let online = try await analyzer.analyze(database: db, scope: .all, progress: { _, _ in }) {
      $0.map { .success(.init(assetId: $0, labels: [])) }
    }
    precondition(online.analyzed == 65 && online.failed == 0)
    print("Passed offline foreground deferral and subsequent online retry")
  }

  private static func checkBackground(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        INSERT INTO visits(id,status,startTime,endTime,centerLat,centerLon,foodProbable) VALUES
          ('meal','pending',2,5,1,1,0), ('offline','pending',1,1,1,1,1);
        INSERT INTO photos(id,uri,creationTime,visitId,foodDetectionFailureCount) VALUES
          ('cloud1','file',1,'offline',2), ('cloud2','file',2,'meal',0), ('cloud3','file',3,'meal',0),
          ('cloud4','file',4,'meal',0), ('local','file',5,'meal',0), ('rejected','file',6,'skip',0);
        """)
    }
    let log = PageLog()
    let result = try await analyzer.analyze(database: db, scope: .background, progress: { _, _ in }) { ids in
      _ = await log.append(ids)
      return ids.compactMap { id in
        guard id == "local" else { return nil }
        return .success(.init(assetId: id, labels: [.init(identifier: "plate", confidence: 0.9)]))
      }
    }
    let order = await log.pages.flatMap { $0 }
    precondition(order == ["local", "cloud4", "cloud3", "cloud2", "cloud1"])
    precondition(result.analyzed == 1 && result.food == 1 && result.failed == 4)
    try await db.read { db in
      let meals = try db.rows("SELECT foodProbable FROM visits WHERE id IN ('meal','offline')")
      let misses = try db.rows("SELECT foodDetectionFailureCount n FROM photos WHERE id LIKE 'cloud%' ORDER BY id")
      precondition(meals.compactMap { $0.int("foodProbable") } == [1, 1])
      precondition(misses.compactMap { $0.int("n") } == [2, 0, 0, 0])
    }
    let resumed = try await analyzer.analyze(database: db, scope: .automatic, progress: { _, _ in }) { ids in
      precondition(ids == ["cloud1", "cloud2", "cloud3", "cloud4"])
      return ids.map { .success(.init(assetId: $0, labels: [])) }
    }
    precondition(resumed.analyzed == 4)
    print("Passed background visit update, cloud deferral and foreground resume without lost retries")
  }

  private static func checkBufferedQueue(_ db: PalateDatabase, _ analyzer: PhotoFoodAnalyzer) async throws {
    try await db.write {
      try $0.script("""
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<1035)
        INSERT INTO photos(id,uri,creationTime,visitId)
          SELECT printf('q%04d',i),'file',i/3,CASE WHEN i IN (4,5) THEN 'small' END FROM n;
        INSERT INTO automatic_photo_deep_scan_queue(assetId,attemptCount)
          SELECT id,id='q0009' FROM photos WHERE id LIKE 'q%';
        """)
    }
    let log = PageLog()
    let tracker = KnownLibrary(count: 1036)
    let result = try await analyzer.analyze(database: db, scope: .automatic, progress: {
      await tracker.record($0, $1)
    }) { ids in
      let first = await log.append(ids) == 1
      precondition(first ? ids.count == 4 : (1...32).contains(ids.count))
      if first {
        try await db.write {
          try $0.script("""
            UPDATE visits SET status='rejected' WHERE id='small';
            UPDATE photos SET foodDetected=0 WHERE id='q0006';
            DELETE FROM automatic_photo_deep_scan_queue WHERE assetId='q0007';
            UPDATE photos SET foodDetectionFailureCount=3 WHERE id='q0008';
            """)
        }
      }
      return ids.compactMap { id in
        id == "q0000" ? nil : .success(.init(assetId: id, labels: []))
      }
    }
    let expected = Array(0...3) + Array(10...1035) + [9]
    let progress = await tracker.progress
    precondition(progress.first == 4 && progress.last == 1036 && progress == progress.sorted())
    let seen = await log.pages.flatMap { $0 }
    precondition(seen == expected.map { String(format: "q%04d", $0) })
    precondition(result.analyzed == expected.count - 1 && result.failed == 1)
    print("Passed large queue, live exclusions, stable ties and no same-run retry of failed photos")
  }
}
