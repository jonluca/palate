import BatchAssetInfoCore
import Foundation
import Photos

actor PhotoFoodAnalyzer {
  enum Scope: Equatable, Sendable {
    case quick, all, automatic, visit(String)
  }

  struct Label: Codable, Sendable {
    let label: String
    let confidence: Float
    var normalized: String { label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
  }

  struct Result: Sendable {
    let analyzed: Int
    let failed: Int
    let food: Int

    var summary: String {
      func photos(_ count: Int, _ adjective: String = "") -> String {
        "\(count.formatted()) \(adjective)photo\(count == 1 ? "" : "s")"
      }
      guard analyzed > 0 else {
        return failed > 0 ? "Could not analyze \(photos(failed))." : "No photos available to deep scan."
      }
      let found = "Found \(photos(food, "food ")) in \(photos(analyzed, "analyzed "))."
      return failed > 0 ? found + " \(photos(failed)) could not be analyzed." : found
    }
  }

  private struct Candidate: Sendable {
    let id: String
    let visit: String?
    var wave = 0
  }

  private struct Detection: Sendable {
    let id: String
    let labels, foodLabels: SQLValue
    let confidence: Double
    var isFood: Bool { confidence > 0 }
  }

  func analyze(
    database: PalateDatabase, scope: Scope,
    progress: @Sendable (Int, Int) async -> Void
  ) async throws -> Result {
    let options = try PhotoAssetClassificationOptions(
      confidenceThreshold: 0.3, maximumLabelCount: 50)
    // Shutting down one paused scan must leave the next scan usable.
    lazy var pipeline = PhotoAssetClassificationPipeline()
    return try await analyze(database: database, scope: scope, progress: progress) { ids in
      let assets = try await PhotoLibraryReader.read {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        return fetch.objects(at: IndexSet(integersIn: 0..<fetch.count))
      }
      guard !assets.isEmpty else { return [] }
      return try await classifyPage { complete in
        pipeline.classify(assets: assets, options: options, completion: complete)
      } cancel: {
        pipeline.shutdown()
      }
    }
  }

  func analyze(
    database: PalateDatabase, scope: Scope, progress: @Sendable (Int, Int) async -> Void,
    classify: ([String]) async throws -> [PhotoAssetClassificationOutcome]
  ) async throws -> Result {
    let keywords = try await database.read { db in
      Set(
        try db.rows("SELECT keyword FROM food_keywords WHERE enabled=1")
          .compactMap {
            $0.string("keyword")?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
          })
    }
    let automatic = scope == .automatic
    let started = ContinuousClock.now
    var processed = 0
    var failed = 0
    var food = 0
    var positiveVisits = Set<String>()
    let adaptive = scope == .quick && PhotoAssetVisitFoodDetectionStrategy.resolve() == .rank3BulkTailV1
    // A sampled plan is read once so a successful negative result cannot shift the next
    // candidate's rank on a subsequent page. Deep scans page the live pending index.
    var plan: ArraySlice<Candidate> = scope == .quick ? try await Self.samplePlan(database)[...] : []
    var retries: [Candidate] = []
    var queue: ArraySlice<Int64> = []
    let total: Int
    if automatic {
      queue = try await Self.automaticQueue(database)
      total = queue.count
    } else {
      total = scope == .quick ? plan.count : try await Self.pendingCount(database, scope: scope)
    }
    while true {
      try Task.checkCancellation()
      if automatic, started.duration(to: .now) >= .seconds(30) { break }
      let page: [Candidate]
      if !retries.isEmpty {
        try await Task.sleep(for: .milliseconds(250))
        page = retries
      } else if scope == .quick {
        guard let next = plan.first else { break }
        let wave = plan.prefix(64).prefix { $0.wave == next.wave }
        plan.removeFirst(wave.count)
        page = wave.filter { !positiveVisits.contains($0.visit ?? "") }
        if page.isEmpty { continue }
      } else {
        page = automatic
          ? try await Self.automaticPage(database, queue: &queue)
          : try await Self.pendingPage(database, scope: scope)
        if page.isEmpty { break }
      }
      let ids = page.map(\.id)
      let outcomes = try await classify(ids)
      let detections = try outcomes.compactMap { result -> Detection? in
        guard case .success(let classification) = result else { return nil }
        let labels = classification.labels.map {
          Label(label: $0.identifier, confidence: $0.confidence)
        }
        let matches = labels.filter { $0.confidence >= 0.3 && keywords.contains($0.normalized) }
        return Detection(
          id: classification.assetId, labels: try .json(labels),
          foodLabels: try .json(matches),
          confidence: Double(matches.lazy.map(\.confidence).max() ?? 0))
      }
      let success = Set(detections.map(\.id))
      let misses = ids.filter { !success.contains($0) }
      let retryIDs = try await Self.save(detections, ids: ids, misses: misses, automatic: automatic, in: database)
      retries = page.filter { retryIDs.contains($0.id) }
      let positives = detections.lazy.filter(\.isFood)
      if adaptive {
        let foodIDs = Set(positives.map(\.id))
        positiveVisits.formUnion(page.compactMap { $0.wave < 4 && foodIDs.contains($0.id) ? $0.visit : nil })
      }
      food += positives.count
      failed += misses.count - retryIDs.count
      processed += detections.count
      await progress(min(total, processed + failed), total)
    }
    return Result(analyzed: processed, failed: failed, food: food)
  }

  private static func save(
    _ detections: [Detection], ids: [String], misses: [String], automatic: Bool, in database: PalateDatabase
  ) async throws -> Set<String> {
    try await database.write { db in
      try Task.checkCancellation()
      for result in detections {
        try db.execute(
          """
          UPDATE photos SET foodDetected=?,foodLabels=?,foodConfidence=?,allLabels=?,foodDetectionFailureCount=0
          WHERE id=? AND foodDetected IS NULL
          """,
          [
            .integer(result.isFood ? 1 : 0), result.foodLabels, .real(result.confidence),
            result.labels, .text(result.id),
          ])
      }
      var retry = Set<String>()
      if !misses.isEmpty {
        let missing = try SQLValue.json(misses)
        try db.forEach(
          """
          UPDATE photos SET foodDetectionFailureCount=MIN(\(PalateSchema.foodRetryLimit),foodDetectionFailureCount+1)
          WHERE id IN (SELECT value FROM json_each(?)) AND foodDetected IS NULL
          RETURNING id, foodDetectionFailureCount
          """, [missing]
        ) { row in
          if !automatic, let id = row.string("id"), let n = row.int("foodDetectionFailureCount"),
            n < PalateSchema.foodRetryLimit { retry.insert(id) }
        }
        if automatic {
          try db.execute(
            """
            UPDATE automatic_photo_deep_scan_queue SET attemptCount=attemptCount+1
            WHERE assetId IN (SELECT value FROM json_each(?))
            """, [missing])
        }
      }
      let payload = try SQLValue.json(ids)
      try db.execute(
        """
        DELETE FROM automatic_photo_deep_scan_queue WHERE assetId IN (SELECT value FROM json_each(?))
        AND NOT EXISTS (SELECT 1 FROM photos p WHERE p.id=assetId AND \(PalateSchema.pendingVision))
        """, [payload])
      try db.execute(
        """
        \(Self.updateVisits)
        AND id IN (SELECT visitId FROM photos WHERE id IN (SELECT value FROM json_each(?)))
        """, [payload])
      return retry
    }
  }

  // Shutdown suppresses the pipeline's completion, so Pause must unblock the
  // caller independently. A late result can only reach this page's stream.
  func classifyPage(
    start: (@escaping @Sendable ([PhotoAssetClassificationOutcome]) -> Void) -> Void,
    cancel: () -> Void
  ) async throws -> [PhotoAssetClassificationOutcome] {
    try Task.checkCancellation()
    let (stream, result) = AsyncStream<[PhotoAssetClassificationOutcome]>.makeStream()
    start {
      result.yield($0)
      result.finish()
    }
    var iterator = stream.makeAsyncIterator()
    guard let outcomes = await iterator.next() else {
      cancel()
      throw CancellationError()
    }
    try Task.checkCancellation()
    return outcomes
  }

  private static func samplePlan(_ database: PalateDatabase) async throws -> [Candidate] {
    try await database.read { db in
      // A small rescan needs counts for only the affected visits. Limit the index probe so a
      // first scan of a large library keeps the sequential GROUP BY plan.
      let pending = """
        FROM photos INDEXED BY idx_photos_pending_vision
        WHERE \(PalateSchema.pendingVision)
        """
      let sparseLimit = 1_024
      let pendingSample =
        try db.first(
          "SELECT COUNT(*) n FROM (SELECT 1 " + pending + " LIMIT ?)",
          [.integer(Int64(sparseLimit + 1))]
        )?.int("n") ?? 0
      guard pendingSample > 0 else { return [] }
      let visitFilter =
        pendingSample <= sparseLimit
        ? "visitId IN (SELECT visitId " + pending + ")" : "visitId IS NOT NULL"
      var plan: [Candidate] = []
      try db.forEach(
        """
        WITH counts AS MATERIALIZED (
          SELECT visitId,COUNT(*) total FROM photos WHERE \(visitFilter) GROUP BY visitId
        ), ranked AS (
          SELECT p.id,p.visitId,counts.total,v.startTime,
                 ROW_NUMBER() OVER(PARTITION BY p.visitId ORDER BY p.creationTime,p.id) rank
          FROM photos p JOIN visits v ON v.id=p.visitId JOIN counts ON counts.visitId=p.visitId
          WHERE \(PalateSchema.pendingVision))
        SELECT id,visitId,MIN(rank,4) wave FROM ranked WHERE rank<=MAX(1,CAST(total*0.2 AS INTEGER))
        ORDER BY wave,startTime DESC,visitId,rank
        """
      ) { row in
        if let id = row.string("id") {
          plan.append(Candidate(id: id, visit: row.string("visitId"), wave: row.int("wave") ?? 0))
        }
      }
      return plan
    }
  }

  private static let queued = "\(PalateSchema.pendingVision) AND (v.status IS NULL OR v.status!='rejected')"
  private static let hasFood =
    "EXISTS(SELECT 1 FROM photos p WHERE p.visitId=visits.id AND p.foodDetected=1)"
  static let updateVisits =
    "UPDATE visits SET foodProbable=\(hasFood) WHERE foodProbable IS NOT \(hasFood)"

  static func repairQueue(_ database: PalateDatabase) async throws -> Bool {
    try await database.write { db in
      try Task.checkCancellation()
      try db.execute("""
        DELETE FROM automatic_photo_deep_scan_queue WHERE NOT EXISTS (
          SELECT 1 FROM photos p LEFT JOIN visits v ON v.id=p.visitId WHERE p.id=assetId AND \(queued))
        """)
      // Older versions could finish a Vision page before synchronizing the visit summaries.
      try db.execute("DELETE FROM app_metadata WHERE key='automatic_photo_food_sync_required' AND value='1'")
      guard db.changes > 0 else { return false }
      try db.execute(updateVisits)
      return true
    }
  }

  private static func selection(_ scope: Scope) -> (String, [SQLValue]) {
    let pending = PalateSchema.pendingVision
    switch scope {
    case .visit(let id): return ("FROM photos p WHERE \(pending) AND p.visitId=?", [.text(id)])
    case .automatic:
      return ("""
        FROM automatic_photo_deep_scan_queue q CROSS JOIN photos p ON p.id=q.assetId
        LEFT JOIN visits v ON v.id=p.visitId WHERE \(queued)
        """, [])
    case .quick, .all:
      // The partial index is already ordered and sheds each successful row.
      return ("FROM photos p INDEXED BY idx_photos_pending_vision WHERE \(pending)", [])
    }
  }

  static func pendingCount(_ database: PalateDatabase, scope: Scope = .all) async throws -> Int {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.first("SELECT COUNT(*) n " + from, args)?.int("n") ?? 0
    }
  }

  // Order compact row identifiers once (8 bytes per entry) instead of sorting every four photos.
  // Advancing the slice also prevents same-run retries of unavailable assets.
  private static func automaticQueue(_ database: PalateDatabase) async throws -> ArraySlice<Int64> {
    let (from, _) = selection(.automatic)
    return try await database.read { db in
      try Task.checkCancellation()
      var ids: [Int64] = []
      try db.forEach(
        "SELECT q.rowid queueID \(from) ORDER BY q.attemptCount,p.creationTime,q.assetId"
      ) { row in
        try Task.checkCancellation()
        if case .integer(let id) = row["queueID"] { ids.append(id) }
      }
      return ids[...]
    }
  }

  private static func automaticPage(
    _ database: PalateDatabase, queue: inout ArraySlice<Int64>
  ) async throws -> [Candidate] {
    let (from, _) = selection(.automatic)
    while !queue.isEmpty {
      try Task.checkCancellation()
      let next = queue.prefix(4)
      queue.removeFirst(next.count)
      // Visits can be rejected and photos can be unlinked during the scan.
      // Resolve just this page by primary key, using the current eligibility rules.
      let placeholders = Array(repeating: "?", count: next.count).joined(separator: ",")
      let ids = try await database.read { db in
        try db.rows(
          """
          SELECT q.assetId \(from) AND q.rowid IN (\(placeholders))
          ORDER BY q.attemptCount,p.creationTime,q.assetId
          """, next.map(SQLValue.integer)
        ).compactMap { $0.string("assetId") }
      }
      if !ids.isEmpty { return ids.map { Candidate(id: $0, visit: nil) } }
    }
    return []
  }

  private static func pendingPage(
    _ database: PalateDatabase, scope: Scope
  ) async throws -> [Candidate] {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.rows("SELECT p.id,p.visitId " + from + " ORDER BY p.creationTime,p.id LIMIT 64", args)
        .compactMap { row in
          row.string("id").map { Candidate(id: $0, visit: row.string("visitId")) }
        }
    }
  }
}
