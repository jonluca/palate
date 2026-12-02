import Foundation

extension PalateDatabase {
  static func migrate(_ db: SQLiteConnection) throws {
    try db.execute(
      "CREATE TABLE IF NOT EXISTS app_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)")
    let current = try db.rows("SELECT value FROM app_metadata WHERE key = 'palate_native_schema'")
      .first?.string("value")
    guard current != "3" else { return }
    if let current, current != "1" && current != "2" {
      throw StorageError(
        "This journal was saved by a different version of Palate. Update Palate to open it.")
    }
    let pendingVisionIndex = """
      CREATE INDEX IF NOT EXISTS idx_photos_pending_vision ON photos(creationTime,id,visitId)
      WHERE foodDetected IS NULL AND foodDetectionFailureCount<3
      """
    let importedReview = """
      CREATE TABLE IF NOT EXISTS legacy_review_selections (
        visitId TEXT PRIMARY KEY NOT NULL REFERENCES visits(id) ON DELETE CASCADE
      );
      CREATE TRIGGER IF NOT EXISTS release_legacy_review_selection AFTER UPDATE OF status ON visits
      WHEN OLD.status='pending' AND NEW.status<>'pending'
      BEGIN DELETE FROM legacy_review_selections WHERE visitId=NEW.id; END;
      """
    let retainPendingSelections =
      "INSERT OR IGNORE INTO legacy_review_selections SELECT id FROM visits WHERE status='pending'"
    if current == "1" || current == "2" {
      try db.transaction {
        if current == "1" { try db.execute(pendingVisionIndex) }
        try db.script(importedReview)
        try db.execute(retainPendingSelections)
        try setMetadata(db, key: "palate_native_schema", value: "3")
      }
      return
    }
    try db.transaction {
      try db.script(PalateSchema.tables)
      // Older versions did not distinguish inferred from manually retained suggestions.
      // Keep existing pending decisions and their EventKit checkpoint while the guide updates.
      try db.script(importedReview)
      try db.execute(retainPendingSelections)
      let additions = [
        ("visits", ["exportedToCalendarId TEXT", "awardAtVisit TEXT"]),
        (
          "photos",
          [
            "allLabels TEXT", "mediaType TEXT DEFAULT 'photo'", "duration REAL",
            "foodDetectionFailureCount INTEGER NOT NULL DEFAULT 0",
          ]
        ),
        ("automatic_photo_deep_scan_queue", ["attemptCount INTEGER NOT NULL DEFAULT 0"]),
        ("michelin_restaurants", ["latestAwardYear INTEGER", "datasetVersion TEXT"]),
      ]
      for (table, definitions) in additions {
        let columns = Set(
          try db.rows("PRAGMA table_info(\(table))").compactMap { $0.string("name") })
        for definition in definitions
        where !columns.contains(String(definition.prefix { $0 != " " })) {
          try db.execute("ALTER TABLE \(table) ADD COLUMN \(definition)")
        }
      }
      try db.script(PalateSchema.spatial)
      if try !db.rows(PalateSchema.spatialMismatch).isEmpty {
        try db.script(PalateSchema.repairSpatial)
      }
      try db.execute(
        "CREATE INDEX IF NOT EXISTS idx_michelin_dataset_name ON michelin_restaurants(datasetVersion, name COLLATE NOCASE)"
      )
      if try db.rows(
        "SELECT 1 FROM app_metadata WHERE key='atomic_visit_photo_counts_v1' AND value='1'"
      ).isEmpty {
        try db.execute(
          "UPDATE visits SET photoCount = (SELECT COUNT(*) FROM photos WHERE photos.visitId = visits.id)"
        )
        try setMetadata(db, key: "atomic_visit_photo_counts_v1", value: "1")
      }
      try seedKeywords(db)
      try db.execute(pendingVisionIndex)
      try setMetadata(db, key: "palate_native_schema", value: "3")
    }
  }

  static func seedKeywords(_ db: SQLiteConnection) throws {
    try db.execute(
      """
      INSERT INTO food_keywords(keyword, enabled, isBuiltIn, createdAt)
      SELECT value, 1, 1, ?2 FROM json_each(?1) WHERE TRUE
      ON CONFLICT(keyword) DO UPDATE SET isBuiltIn=1 WHERE isBuiltIn IS NOT 1
      """,
      [.text(PalateSchema.defaultKeywords), .integer(Int64(Date().timeIntervalSince1970 * 1000))])
  }

  static func setMetadata(_ db: SQLiteConnection, key: String, value: String) throws {
    try db.execute(
      """
      INSERT INTO app_metadata(key,value) VALUES (?,?)
      ON CONFLICT(key) DO UPDATE SET value=excluded.value
      """, [.text(key), .text(value)])
  }
}
