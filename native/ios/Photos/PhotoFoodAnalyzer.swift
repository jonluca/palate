import BatchAssetInfoCore
import Foundation
import Photos

actor PhotoFoodAnalyzer {
  enum Scope: Sendable {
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
    let labels: String
    let foodLabels: String
    let confidence: Double
    var isFood: Bool { confidence > 0 }
  }

  func analyze(
    database: PalateDatabase, scope: Scope,
    progress: @Sendable (Int, Int) async -> Void
  ) async throws -> Result {
    let keywords = try await database.read { db in
      Set(
        try db.rows("SELECT keyword FROM food_keywords WHERE enabled=1")
          .compactMap {
            $0.string("keyword")?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
          })
    }
    let options = try PhotoAssetClassificationOptions(
      confidenceThreshold: 0.3, maximumLabelCount: 50)
    // Shutting down one paused scan must leave the next scan usable.
    lazy var pipeline = PhotoAssetClassificationPipeline()
    let automatic = if case .automatic = scope { true } else { false }
    let started = ContinuousClock.now
    var processed = 0
    var failed = 0
    var food = 0
    var positiveVisits = Set<String>()
    let adaptive = PhotoAssetVisitFoodDetectionStrategy.resolve() == .rank3BulkTailV1
    // A sampled plan is read once so a successful negative result cannot shift the next
    // candidate's rank on a subsequent page. Deep scans page the live pending index.
    let plan: [Candidate] =
      if case .quick = scope { try await Self.samplePlan(database) } else { [] }
    var retries: [Candidate] = []
    var index = 0
    var attemptedAutomatic = Set<String>()
    let total: Int
    switch scope {
    case .quick: total = plan.count
    default: total = try await Self.pendingCount(database, scope: scope)
    }
    while true {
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
          guard index < plan.count else {
            return Result(analyzed: processed, failed: failed, food: food)
          }
          var end = index
          let wave = plan[index].wave
          while end < min(index + 64, plan.count), plan[end].wave == wave { end += 1 }
          page = plan[index..<end].filter { !adaptive || !positiveVisits.contains($0.visit ?? "") }
          index = end
          if page.isEmpty { continue }
        default:
          page = try await Self.pendingPage(database, scope: scope, excluding: attemptedAutomatic)
          if page.isEmpty { return Result(analyzed: processed, failed: failed, food: food) }
        }
      }
      let ids = page.map(\.id)
      let assets = try await PhotoLibraryReader.read {
        let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
        return fetch.objects(at: IndexSet(integersIn: 0..<fetch.count))
      }
      let outcomes = try await classifyPage { complete in
        guard !assets.isEmpty else {
          complete([])
          return
        }
        pipeline.classify(assets: assets, options: options, completion: complete)
      } cancel: {
        pipeline.shutdown()
      }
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
          id: classification.assetId, labels: try Self.json(labels),
          foodLabels: try Self.json(matches),
          confidence: Double(matches.map(\.confidence).max() ?? 0))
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
              .integer(result.isFood ? 1 : 0), .text(result.foodLabels), .real(result.confidence),
              .text(result.labels), .text(result.id),
            ])
        }
        for id in misses {
          try db.execute(
            """
            UPDATE photos SET foodDetectionFailureCount=MIN(3,foodDetectionFailureCount+1)
            WHERE id=? AND foodDetected IS NULL
            """, [.text(id)])
          if automatic {
            try db.execute(
              "UPDATE automatic_photo_deep_scan_queue SET attemptCount=attemptCount+1 WHERE assetId=?",
              [.text(id)])
          }
        }
        let payload = SQLValue.text(try Self.json(ids))
        try db.execute(
          """
          DELETE FROM automatic_photo_deep_scan_queue WHERE assetId IN (SELECT value FROM json_each(?))
          AND NOT EXISTS (SELECT 1 FROM photos p WHERE p.id=assetId AND p.foodDetected IS NULL AND p.foodDetectionFailureCount<3)
          """, [payload])
        try db.execute(
          """
          UPDATE visits SET foodProbable=EXISTS(SELECT 1 FROM photos p WHERE p.visitId=visits.id AND p.foodDetected=1)
          WHERE id IN (SELECT DISTINCT visitId FROM photos WHERE id IN (SELECT value FROM json_each(?)))
          """, [payload])
        guard !automatic, !misses.isEmpty else { return [] }
        return Set(
          try db.rows(
            "SELECT id FROM photos WHERE id IN (SELECT value FROM json_each(?)) AND foodDetected IS NULL AND foodDetectionFailureCount<3",
            [.text(try Self.json(misses))]
          ).compactMap { $0.string("id") })
      }
      retries = page.filter { retryIDs.contains($0.id) }
      if automatic { attemptedAutomatic.formUnion(ids) }
      let foodIDs = Set(detections.filter(\.isFood).map(\.id))
      for entry in page where entry.wave < 4 && foodIDs.contains(entry.id) {
        if let visit = entry.visit { positiveVisits.insert(visit) }
      }
      food += foodIDs.count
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
        WHERE foodDetected IS NULL AND foodDetectionFailureCount<3
        """
      let sparseLimit = 1_024
      let pendingSample =
        try db.rows(
          "SELECT COUNT(*) n FROM (SELECT 1 " + pending + " LIMIT ?)",
          [.integer(Int64(sparseLimit + 1))]
        ).first?.int("n") ?? 0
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
          WHERE p.foodDetected IS NULL AND p.foodDetectionFailureCount<3)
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
    let index = if case .all = scope { " INDEXED BY idx_photos_pending_vision" } else { "" }
    var clause = """
      FROM photos p\(index)
      WHERE p.foodDetected IS NULL AND p.foodDetectionFailureCount<3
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
        WHERE p.foodDetected IS NULL AND p.foodDetectionFailureCount<3 AND (v.status IS NULL OR v.status!='rejected')
        """
    default: break
    }
    return (clause, args)
  }

  static func pendingCount(_ database: PalateDatabase, scope: Scope = .all) async throws -> Int {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.rows("SELECT COUNT(*) n " + from, args).first?.int("n") ?? 0
    }
  }

  private static func pendingPage(
    _ database: PalateDatabase, scope: Scope, excluding attempted: Set<String>
  )
    async throws -> [Candidate]
  {
    let (from, args) = selection(scope)
    let automatic = if case .automatic = scope { true } else { false }
    let tail =
      automatic
      ? " AND p.id NOT IN (SELECT value FROM json_each(?)) ORDER BY q.attemptCount,p.creationTime,p.id LIMIT 4"
      : " ORDER BY p.creationTime,p.id LIMIT 64"
    let bindings = automatic ? args + [.text(try json(Array(attempted)))] : args
    return try await database.read { db in
      try db.rows("SELECT p.id,p.visitId " + from + tail, bindings)
        .compactMap { row in
          row.string("id").map { Candidate(id: $0, visit: row.string("visitId")) }
        }
    }
  }

  private static func json<T: Encodable>(_ value: T) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }
}
