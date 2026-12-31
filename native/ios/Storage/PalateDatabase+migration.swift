import Foundation

extension PalateDatabase {
  static func migrate(_ db: SQLiteConnection) throws {
    try db.execute(PalateSchema.metadata)
    let version = try metadata(db, "palate_native_schema")
    guard version != "3" else { return }
    try db.transaction {
      switch version {
      case nil: try migrateExpo(db)
      case "1", "2": break
      default:
        throw StorageError(
          "This journal was saved by a different version of Palate. Update Palate to open it.")
      }
      // Preserve manual choices and their EventKit checkpoints through automatic guide updates.
      try db.script("""
        \(PalateSchema.pendingVisionIndex);
        CREATE TABLE IF NOT EXISTS legacy_review_selections (
          visitId TEXT PRIMARY KEY NOT NULL REFERENCES visits(id) ON DELETE CASCADE
        );
        CREATE TRIGGER IF NOT EXISTS release_legacy_review_selection AFTER UPDATE OF status ON visits
        WHEN OLD.status='pending' AND NEW.status<>'pending'
        BEGIN DELETE FROM legacy_review_selections WHERE visitId=NEW.id; END;
        INSERT OR IGNORE INTO legacy_review_selections SELECT id FROM visits WHERE status='pending';
        """)
      try setMetadata(db, key: "palate_native_schema", value: "3")
    }
  }

  private static func migrateExpo(_ db: SQLiteConnection) throws {
    try db.script(PalateSchema.tables)
    let additions = [
      ("visits", ["exportedToCalendarId TEXT", "awardAtVisit TEXT"]),
      ("photos", ["allLabels TEXT", "mediaType TEXT DEFAULT 'photo'", "duration REAL",
                  "foodDetectionFailureCount INTEGER NOT NULL DEFAULT 0"]),
      ("automatic_photo_deep_scan_queue", ["attemptCount INTEGER NOT NULL DEFAULT 0"]),
      ("michelin_restaurants", ["latestAwardYear INTEGER", "datasetVersion TEXT"]),
    ]
    for (table, definitions) in additions {
      let columns = Set(try db.rows("PRAGMA table_info(\(table))").compactMap { $0.string("name") })
      for definition in definitions where !columns.contains(String(definition.prefix { $0 != " " })) {
        try db.execute("ALTER TABLE \(table) ADD COLUMN \(definition)")
      }
    }
    try db.script(PalateSchema.spatial)
    if try db.hasRow(PalateSchema.spatialMismatch) { try db.script(PalateSchema.repairSpatial) }
    if try metadata(db, "atomic_visit_photo_counts_v1") != "1" {
      try db.execute("UPDATE visits SET photoCount=(SELECT COUNT(*) FROM photos WHERE visitId=visits.id)")
      try setMetadata(db, key: "atomic_visit_photo_counts_v1", value: "1")
    }
    try seedKeywords(db)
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

  static func metadata(_ db: SQLiteConnection, _ key: String) throws -> String? {
    try db.first("SELECT value FROM app_metadata WHERE key=?", [.text(key)])?.string("value")
  }

  static func setMetadata(_ db: SQLiteConnection, key: String, value: String) throws {
    try db.execute(
      "INSERT INTO app_metadata(key,value) VALUES (?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
      [.text(key), .text(value)])
  }
}
