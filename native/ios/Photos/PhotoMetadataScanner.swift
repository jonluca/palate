import BatchAssetInfoCore
import Foundation

/// PhotoKit's retained fetch result is traversed off the main actor. The serialized token
/// advances only after all pages have committed, so interruption can replay safely.
actor PhotoMetadataScanner {
  struct ImportSummary: Sendable {
    let inserted: Int
    let needsGrouping: Bool
  }

  func ingest(
    database: PalateDatabase, automatic: Bool,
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
        let path = try db.rows("PRAGMA database_list").first(where: { $0.string("name") == "main" }
        )?.string(
          "file"),
        let state = try db.rows(
          """
          SELECT json_extract(value,'$.token') token,json_extract(value,'$.revision') generation
          FROM app_metadata WHERE key='photo_library_change_checkpoint'
          """
        ).first, let revision = state.string("generation")
      else {
        throw PhotoScanError.invalidCheckpoint
      }
      return (path, state.string("token"), revision)
    }
    let snapshot = try await PhotoLibraryReader.read {
      try await reader.open(path: path, token: token)
    }
    var offset = 0
    var inserted = 0
    if snapshot.count > 0 { await progress(0, snapshot.count) }
    while offset < snapshot.count {
      let start = offset
      let limit = min(256, snapshot.count - start)
      let assets = try await PhotoLibraryReader.read {
        try await reader.page(offset: start, limit: limit)
      }
      try Task.checkCancellation()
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
              guard let time = asset.creationTime, time.isFinite else { continue }
              values.append(contentsOf: [
                .text(asset.id), .text(asset.uri), .integer(Int64(time)),
                asset.latitude.map(SQLValue.real) ?? .null,
                asset.longitude.map(SQLValue.real) ?? .null, .text(asset.mediaType.rawValue),
                asset.duration.map(SQLValue.real) ?? .null,
              ])
            }
            guard !values.isEmpty else { continue }
            let tuples = Array(repeating: "(?,?,?,?,?,?,?)", count: values.count / 7).joined(
              separator: ",")
            let added = try db.rows(
              """
              INSERT OR IGNORE INTO photos (id,uri,creationTime,latitude,longitude,mediaType,duration)
              VALUES \(tuples) RETURNING id
              """, values
            ).compactMap { $0.string("id") }
            if automatic && !added.isEmpty {
              let ids = String(decoding: try JSONEncoder().encode(added), as: UTF8.self)
              try db.execute(
                """
                INSERT OR IGNORE INTO automatic_photo_deep_scan_queue(assetId)
                SELECT value FROM json_each(?)
                """, [.text(ids)])
            }
            count += added.count
          }
          if count > 0 {
            try db.execute(
              "INSERT OR REPLACE INTO app_metadata VALUES('automatic_photo_quick_pipeline_incomplete','1')"
            )
          }
          return count
        }
      }
      offset += limit
      await progress(offset, snapshot.count)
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
      return try db.rows(
        """
        SELECT 1 FROM app_metadata WHERE key='automatic_photo_quick_pipeline_incomplete' AND value='1'
        UNION ALL SELECT 1 FROM photos p WHERE \(PalateSchema.availableForGrouping) LIMIT 1
        """
      ).first != nil
    }
    return ImportSummary(
      inserted: inserted, needsGrouping: pending)
  }

  private static func checkGeneration(_ generation: String, db: SQLiteConnection) throws {
    guard
      try db.rows(
        """
        SELECT 1 FROM app_metadata WHERE key='photo_library_change_checkpoint'
          AND json_extract(value,'$.revision')=?
        """, [.text(generation)]
      ).first != nil
    else { throw PhotoScanError.databaseReplaced }
  }
}
