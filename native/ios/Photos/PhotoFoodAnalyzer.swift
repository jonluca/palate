import BatchAssetInfoCore
import Foundation
import Photos

actor PhotoFoodAnalyzer {
  enum Scope: Equatable, Sendable {
    case quick, all
    case visit(String)
    case automatic
  }

  struct Label: Codable, Sendable {
    let label: String
    let confidence: Float
  }

  struct Result: Sendable {
    let analyzed: Int
    let failed: Int
    let food: Int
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
      return try await classifyPage { complete in
        guard !assets.isEmpty else {
          complete([])
          return
        }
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
    let plan: [Candidate] =
      if case .quick = scope { try await Self.samplePlan(database) } else { [] }
    var retries: [Candidate] = []
    var index = 0
    var failedAutomatic = Set<String>()
    let total: Int
    switch scope {
    case .quick: total = plan.count
    default: total = try await Self.pendingCount(database, scope: scope)
    }
    scan: while true {
      try Task.checkCancellation()
      if automatic, started.duration(to: .now) >= .seconds(30) { break }
      let page: [Candidate]
      if !retries.isEmpty {
        try await Task.sleep(for: .milliseconds(250))
        page = retries
        retries = []
      } else {
        switch scope {
        case .quick:
          guard index < plan.count else { break scan }
          var end = index
          let wave = plan[index].wave
          while end < min(index + 64, plan.count), plan[end].wave == wave { end += 1 }
          page = plan[index..<end].filter { !adaptive || !positiveVisits.contains($0.visit ?? "") }
          index = end
          if page.isEmpty { continue }
        default:
          page = try await Self.pendingPage(database, scope: scope, excluding: failedAutomatic)
          if page.isEmpty { break scan }
        }
      }
      let ids = page.map(\.id)
      let outcomes = try await classify(ids)
      let detections = try outcomes.compactMap { result -> Detection? in
        guard case .success(let classification) = result else { return nil }
        let labels = classification.labels.map {
          Label(label: $0.identifier, confidence: $0.confidence)
        }
        let matches = labels.filter {
          keywords.contains($0.label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
            && $0.confidence >= 0.3
        }
        return Detection(
          id: classification.assetId, labels: try .json(labels),
          foodLabels: try .json(matches),
          confidence: Double(matches.lazy.map(\.confidence).max() ?? 0))
      }
      let success = Set(detections.map(\.id))
      let misses = ids.filter { !success.contains($0) }
      let retryIDs: Set<String> = try await database.write { db in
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
        let missing: SQLValue = try misses.isEmpty ? .null : .json(misses)
        if !misses.isEmpty {
          try db.execute(
            """
            UPDATE photos SET foodDetectionFailureCount=MIN(\(PalateSchema.foodRetryLimit),foodDetectionFailureCount+1)
            WHERE id IN (SELECT value FROM json_each(?)) AND foodDetected IS NULL
            """, [missing])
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
          UPDATE visits SET foodProbable=EXISTS(SELECT 1 FROM photos p WHERE p.visitId=visits.id AND p.foodDetected=1)
          WHERE id IN (SELECT visitId FROM photos WHERE id IN (SELECT value FROM json_each(?)))
          """, [payload])
        guard !automatic, !misses.isEmpty else { return [] }
        return Set(
          try db.rows(
            "SELECT id FROM photos WHERE id IN (SELECT value FROM json_each(?)) AND \(PalateSchema.pendingVision)",
            [missing]
          ).compactMap { $0.string("id") })
      }
      if !retryIDs.isEmpty { retries = page.filter { retryIDs.contains($0.id) } }
      // Successful rows have left the queue. Only failures could recur on the next page.
      if automatic { failedAutomatic.formUnion(misses) }
      let positives = detections.lazy.filter(\.isFood)
      if adaptive {
        let foodIDs = Set(positives.map(\.id))
        for entry in page where entry.wave < 4 && foodIDs.contains(entry.id) {
          if let visit = entry.visit { positiveVisits.insert(visit) }
        }
      }
      food += positives.count
      failed += misses.count - retryIDs.count
      processed += detections.count
      await progress(min(total, processed + failed), total)
    }
    return Result(analyzed: processed, failed: failed, food: food)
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

  private static func selection(_ scope: Scope) -> (String, [SQLValue]) {
    // Apple SQLite can prefer the foodDetected index and sort each remaining page.
    // The partial pending index is already ordered and sheds each successful row.
    let index = scope == .all ? " INDEXED BY idx_photos_pending_vision" : ""
    var clause = """
      FROM photos p\(index)
      WHERE \(PalateSchema.pendingVision)
      """
    var args: [SQLValue] = []
    switch scope {
    case .visit(let id):
      clause += " AND p.visitId=?"
      args = [.text(id)]
    case .automatic:
      clause = """
        FROM automatic_photo_deep_scan_queue q JOIN photos p ON p.id=q.assetId
        LEFT JOIN visits v ON v.id=p.visitId
        WHERE \(PalateSchema.pendingVision) AND (v.status IS NULL OR v.status!='rejected')
        """
    default: break
    }
    return (clause, args)
  }

  static func pendingCount(_ database: PalateDatabase, scope: Scope = .all) async throws -> Int {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.first("SELECT COUNT(*) n " + from, args)?.int("n") ?? 0
    }
  }

  private static func pendingPage(
    _ database: PalateDatabase, scope: Scope, excluding attempted: Set<String>
  )
    async throws -> [Candidate]
  {
    let (from, args) = selection(scope)
    let filter = attempted.isEmpty ? "" : " AND p.id NOT IN (SELECT value FROM json_each(?))"
    let tail = scope == .automatic
      ? filter + " ORDER BY q.attemptCount,p.creationTime,p.id LIMIT 4"
      : " ORDER BY p.creationTime,p.id LIMIT 64"
    let bindings = attempted.isEmpty ? args : args + [try .json(attempted)]
    return try await database.read { db in
      try db.rows("SELECT p.id,p.visitId " + from + tail, bindings)
        .compactMap { row in
          row.string("id").map { Candidate(id: $0, visit: row.string("visitId")) }
        }
    }
  }
}
