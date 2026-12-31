import BatchAssetInfoCore
import Foundation

/// PhotoKit's retained fetch result is traversed off the main actor. The serialized token
/// advances only after all pages have committed, so interruption can replay safely.
actor PhotoMetadataScanner {
  // Keep the stored key so interrupted imports from earlier releases resume grouping.
  static let groupingCheckpoint = "automatic_photo_quick_pipeline_incomplete"
  private static let pageSize = 256

  struct ImportSummary: Sendable {
    let inserted: Int
    let needsGrouping: Bool
  }

  func ingest(
    database: PalateDatabase,
    reader: any PhotoLibraryReading = PhotoLibraryReader(),
    progress: @Sendable (Int, Int) async -> Void
  ) async throws -> ImportSummary {
    let (path, token, generation) = try await database.write { db in
      try Task.checkCancellation()
      // An unreadable legacy checkpoint needs reconciliation, never a journal reset.
      try db.execute(
        """
        INSERT INTO app_metadata(key,value) VALUES(
          'photo_library_change_checkpoint',json_object('token',NULL,'revision',lower(hex(randomblob(16)))))
        ON CONFLICT(key) DO UPDATE SET value=excluded.value
        WHERE CASE WHEN json_valid(value) THEN json_type(value,'$.revision') IS NOT 'text'
          OR length(trim(json_extract(value,'$.revision')))=0 ELSE 1 END
        """)
      guard
        let path = db.filePath,
        let state = try db.first(
          """
          SELECT json_extract(value,'$.token') token,json_extract(value,'$.revision') generation
          FROM app_metadata WHERE key='photo_library_change_checkpoint'
          """
        ), let revision = state.string("generation")
      else {
        throw PhotoScanError.invalidCheckpoint
      }
      return (path, state.string("token"), revision)
    }
    let snapshot = try await PhotoLibraryReader.read {
      try await reader.open(path: path, token: token)
    }
    var inserted = 0
    if snapshot.count > 0 { await progress(0, snapshot.count) }
    var page = try await Self.page(reader, offset: 0, count: snapshot.count)
    for start in stride(from: 0, to: snapshot.count, by: Self.pageSize) {
      let end = min(start + Self.pageSize, snapshot.count)
      try Task.checkCancellation()
      // PhotoKit and the journal have separate executors and connections. Keep at most
      // one read ahead while the current page commits. Never write a speculative page.
      async let next = Self.page(reader, offset: end, count: snapshot.count)
      let assets = page
      if !assets.isEmpty {
        inserted += try await database.write { db in
          try Task.checkCancellation()
          try Self.checkGeneration(generation, db: db)
          var count = 0
          // Keep each bound statement below 999 variables, including on older system SQLite builds.
          for start in stride(from: 0, to: assets.count, by: 128) {
            let batch = assets[start..<min(start + 128, assets.count)]
            var values: [SQLValue] = []
            values.reserveCapacity(batch.count * 7)
            for asset in batch {
              guard let time = asset.creationTime, let stamp = Int64(exactly: time.rounded(.towardZero)) else { continue }
              values.append(contentsOf: [
                .text(asset.id), .text(asset.uri), .integer(stamp),
                asset.location.map { .real($0.latitude) } ?? .null,
                asset.location.map { .real($0.longitude) } ?? .null, .text(asset.mediaType.rawValue),
                asset.duration.map(SQLValue.real) ?? .null,
              ])
            }
            guard !values.isEmpty else { continue }
            let tuples = Array(repeating: "(?,?,?,?,?,?,?)", count: values.count / 7).joined(
              separator: ",")
            let insert = """
              INSERT OR IGNORE INTO photos (id,uri,creationTime,latitude,longitude,mediaType,duration)
              VALUES \(tuples)
              """
            try db.execute(insert, values)
            count += db.changes
          }
          if count > 0 {
            try db.execute(
              "INSERT OR REPLACE INTO app_metadata VALUES(?,'1')", [.text(Self.groupingCheckpoint)]
            )
          }
          return count
        }
      }
      await progress(end, snapshot.count)
      try Task.checkCancellation()
      page = try await next
    }
    try Task.checkCancellation()
    let pending = try await database.write { db in
      try Task.checkCancellation()
      try Self.checkGeneration(generation, db: db)
      try db.execute(
        """
        UPDATE app_metadata SET value=json_object('token',?,'revision',lower(hex(randomblob(16))))
        WHERE key='photo_library_change_checkpoint'
        """, [snapshot.token.map(SQLValue.text) ?? .null])
      return try db.hasRow(
        """
        SELECT 1 FROM app_metadata WHERE key=? AND value='1'
        UNION ALL SELECT 1 FROM photos p INDEXED BY idx_photos_unvisited_with_location
        WHERE \(PalateSchema.availableForGrouping)
        """, [.text(Self.groupingCheckpoint)]
      )
    }
    return ImportSummary(inserted: inserted, needsGrouping: pending)
  }

  private static func page(
    _ reader: any PhotoLibraryReading, offset: Int, count: Int
  ) async throws -> [PhotoAssetScanRecord] {
    guard offset < count else { return [] }
    return try await PhotoLibraryReader.read {
      try await reader.page(offset: offset, limit: min(pageSize, count - offset))
    }
  }

  private static func checkGeneration(_ generation: String, db: SQLiteConnection) throws {
    guard
      try db.hasRow(
        """
        SELECT 1 FROM app_metadata WHERE key='photo_library_change_checkpoint'
          AND json_extract(value,'$.revision')=?
        """, [.text(generation)]
      )
    else { throw PhotoScanError.databaseReplaced }
  }
}
