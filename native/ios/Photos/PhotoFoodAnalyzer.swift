import BatchAssetInfoCore
import Foundation
import Photos

actor PhotoFoodAnalyzer {
  enum Scope: Equatable, Sendable {
    case all, automatic, background, visit(String)

    var isAutomatic: Bool { self == .automatic || self == .background }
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
    let repairedVisits: Bool

    var changed: Bool { repairedVisits || analyzed > 0 || failed > 0 }

    var summary: String {
      func photos(_ count: Int, _ adjective: String = "") -> String {
        "\(count.formatted()) \(adjective)photo\(count == 1 ? "" : "s")"
      }
      guard analyzed > 0 else {
        return failed > 0 ? "Could not analyze \(photos(failed))." : "No photos left to analyze."
      }
      let found = "Found \(photos(food, "food ")) in \(photos(analyzed, "analyzed "))."
      return failed > 0 ? found + " \(photos(failed)) could not be analyzed." : found
    }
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
      confidenceThreshold: 0.3, maximumLabelCount: 50,
      mode: scope == .background ? .background : .foreground)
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
    var queue: ArraySlice<Int64> = []
    let repaired: Bool
    let total: Int
    if scope.isAutomatic {
      repaired = try await Self.prepareQueue(database)
      queue = try await Self.automaticQueue(database, scope: scope)
      total = queue.count
    } else {
      repaired = false
      total = try await Self.pendingCount(database, scope: scope)
    }
    guard total > 0 else { return Result(analyzed: 0, failed: 0, food: 0, repairedVisits: repaired) }
    let keywords = try await database.read { db in
      Set(
        try db.rows("SELECT keyword FROM food_keywords WHERE enabled=1")
          .compactMap {
            $0.string("keyword")?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
          })
    }
    var processed = 0
    var failed = 0
    var food = 0
    var retries: [String] = []
    while true {
      try Task.checkCancellation()
      let ids: [String]
      if !retries.isEmpty {
        try await Task.sleep(for: .milliseconds(250))
        ids = retries
      } else {
        ids = scope.isAutomatic
          ? try await Self.automaticPage(database, scope: scope, queue: &queue)
          : try await Self.pendingPage(database, scope: scope)
        if ids.isEmpty { break }
      }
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
      let retryIDs = try await Self.save(detections, ids: ids, misses: misses, scope: scope, in: database)
      retries = misses.filter(retryIDs.contains)
      food += detections.count(where: \.isFood)
      failed += misses.count - retryIDs.count
      processed += detections.count
      await progress(min(total, processed + failed), total)
    }
    return Result(analyzed: processed, failed: failed, food: food, repairedVisits: repaired)
  }

  private static func save(
    _ detections: [Detection], ids: [String], misses: [String], scope: Scope, in database: PalateDatabase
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
        // A local-only request may miss iCloud photos. Rotate them behind untried
        // assets without spending any of their foreground retry budget.
        if scope != .background {
          try db.forEach(
            """
            UPDATE photos SET foodDetectionFailureCount=MIN(\(PalateSchema.foodRetryLimit),foodDetectionFailureCount+1)
            WHERE id IN (SELECT value FROM json_each(?)) AND foodDetected IS NULL
            RETURNING id, foodDetectionFailureCount
            """, [missing]
          ) { row in
            if !scope.isAutomatic, let id = row.string("id"), let n = row.int("foodDetectionFailureCount"),
              n < PalateSchema.foodRetryLimit { retry.insert(id) }
          }
        }
        if scope.isAutomatic {
          try db.execute(
            """
            UPDATE automatic_photo_deep_scan_queue SET attemptCount=attemptCount+1
            WHERE assetId IN (SELECT value FROM json_each(?))
            """, [missing])
        }
      }
      // Deferred photos have no new evidence for their visit summaries.
      let changedIDs = scope == .background ? detections.map(\.id) : ids
      guard !changedIDs.isEmpty else { return retry }
      let payload = try SQLValue.json(changedIDs)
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

  private static let queued = "\(PalateSchema.pendingVision) AND (v.status IS NULL OR v.status!='rejected')"
  private static let hasFood =
    "EXISTS(SELECT 1 FROM photos p WHERE p.visitId=visits.id AND p.foodDetected=1)"
  static let updateVisits =
    "UPDATE visits SET foodProbable=\(hasFood) WHERE foodProbable IS NOT \(hasFood)"

  private static func prepareQueue(_ database: PalateDatabase) async throws -> Bool {
    try await database.write { db in
      try Task.checkCancellation()
      try db.execute("""
        DELETE FROM automatic_photo_deep_scan_queue WHERE NOT EXISTS (
          SELECT 1 FROM photos p LEFT JOIN visits v ON v.id=p.visitId WHERE p.id=assetId AND \(queued))
        """)
      // Older scans and paused imports can leave unclassified photos outside the retry queue.
      try db.execute("""
        INSERT OR IGNORE INTO automatic_photo_deep_scan_queue(assetId)
        SELECT p.id FROM photos p INDEXED BY idx_photos_pending_vision
        LEFT JOIN visits v ON v.id=p.visitId WHERE \(queued)
        """)
      // Older versions could finish a Vision page before synchronizing the visit summaries.
      try db.execute("DELETE FROM app_metadata WHERE key='automatic_photo_food_sync_required' AND value='1'")
      guard db.changes > 0 else { return false }
      try db.execute(updateVisits)
      return true
    }
  }

  private static func selection(_ scope: Scope) -> (String, [SQLValue]) {
    let pending = "\(PalateSchema.pendingVision) AND p.id IS NOT NULL"
    switch scope {
    case .visit(let id): return ("FROM photos p WHERE \(pending) AND p.visitId=?", [.text(id)])
    case .automatic, .background:
      return ("""
        FROM automatic_photo_deep_scan_queue q CROSS JOIN photos p ON p.id=q.assetId
        LEFT JOIN visits v ON v.id=p.visitId WHERE \(queued)
        """, [])
    case .all:
      // The partial index is already ordered and sheds each successful row.
      return ("FROM photos p INDEXED BY idx_photos_pending_vision WHERE \(pending)", [])
    }
  }

  static func pendingCount(_ database: PalateDatabase, scope: Scope) async throws -> Int {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.first("SELECT COUNT(*) n " + from, args)?.int("n") ?? 0
    }
  }

  // An idle window may end after just one page. Give recent meals priority
  // over older unfinished work, keeping untried photos ahead of retries.
  private static func queueOrder(_ scope: Scope) -> String {
    let direction = scope == .background ? "DESC" : "ASC"
    return "ORDER BY q.attemptCount,p.creationTime \(direction),q.assetId"
  }

  // Order compact row identifiers once (8 bytes per entry) instead of sorting every four photos.
  // Advancing the slice also prevents same-run retries of unavailable assets.
  private static func automaticQueue(_ database: PalateDatabase, scope: Scope) async throws -> ArraySlice<Int64> {
    let (from, _) = selection(scope)
    return try await database.read { db in
      try Task.checkCancellation()
      var ids: [Int64] = []
      try db.forEach(
        "SELECT q.rowid queueID \(from) \(queueOrder(scope))"
      ) { row in
        try Task.checkCancellation()
        if case .integer(let id) = row["queueID"] { ids.append(id) }
      }
      return ids[...]
    }
  }

  private static func automaticPage(
    _ database: PalateDatabase, scope: Scope, queue: inout ArraySlice<Int64>
  ) async throws -> [String] {
    let (from, _) = selection(scope)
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
          \(queueOrder(scope))
          """, next.map(SQLValue.integer)
        ).compactMap { $0.string("assetId") }
      }
      if !ids.isEmpty { return ids }
    }
    return []
  }

  private static func pendingPage(
    _ database: PalateDatabase, scope: Scope
  ) async throws -> [String] {
    let (from, args) = selection(scope)
    return try await database.read { db in
      try db.rows("SELECT p.id " + from + " ORDER BY p.creationTime,p.id LIMIT 64", args)
        .compactMap { $0.string("id") }
    }
  }
}
