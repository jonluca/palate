import Foundation

actor PalateDatabase {
  struct Journal {
    let db: SQLiteConnection
    let url: URL
    let guide: GuideRelease.Installation
  }
  var journal: Journal?
  private let documentsURL: URL
  let resourcesURL: URL
  var databaseURL: URL? { journal?.url }

  init(documentsURL: URL? = nil, resourcesURL: URL? = nil) {
    self.documentsURL =
      documentsURL ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    self.resourcesURL = resourcesURL ?? Bundle.main.bundleURL
  }

  var catalogDirectory: URL {
    documentsURL.appendingPathComponent("michelin-catalog", isDirectory: true)
  }

  func open() throws -> Journal {
    if let journal { return journal }
    let directory = documentsURL.appendingPathComponent("SQLite", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let production = directory.appendingPathComponent("photo_foodie.db")
    #if DEBUG
      let development = directory.appendingPathComponent("photo_foodie_dev.db")
      let url =
        FileManager.default.fileExists(atPath: development.path)
          || !FileManager.default.fileExists(atPath: production.path) ? development : production
    #else
      let url = production
    #endif
    let db = try journalConnection(at: url)
    try Self.migrate(db)
    try db.execute(PalateSchema.photoExclusions)
    try db.execute(PalateSchema.groupingIndex)
    let opened = Journal(db: db, url: url, guide: try prepareCatalog(db))
    journal = opened
    return opened
  }

  func journalConnection(at url: URL) throws -> SQLiteConnection {
    let db = try SQLiteConnection(url: url)
    try db.script(
      """
      PRAGMA journal_mode = WAL;
      PRAGMA foreign_keys = ON;
      PRAGMA synchronous = NORMAL;
      PRAGMA temp_store = MEMORY;
      PRAGMA cache_size = -8192;
      PRAGMA mmap_size = 67108864;
      """)
    try db.execute(
      "ATTACH DATABASE ? AS descriptions",
      [.text(try immutableURL(resourcesURL.appendingPathComponent("michelin-descriptions.sqlite")))]
    )
    return db
  }

  func read<T: Sendable>(_ body: @Sendable (SQLiteConnection) throws -> T) throws -> T {
    try body(open().db)
  }

  func write<T: Sendable>(_ body: @Sendable (SQLiteConnection) throws -> T) throws -> T {
    let db = try open().db
    return try db.transaction { try body(db) }
  }

  func prepare() throws {
    try migratePreferences(open())
  }

  func reset() throws {
    let db = try open().db
    try db.transaction {
      // Foreign keys remain enabled throughout. Keep the installed, read-only guide ready.
      for table in [
        "photos", "visit_suggested_restaurants", "calendar_enrichment_attempts",
        "reservation_import_sources", "dismissed_reservation_import_sources",
        "reservation_import_review_exclusions", "dismissed_calendar_events",
        "automatic_photo_deep_scan_queue", "visits", "restaurants", "ignored_locations",
        "food_keywords",
      ] {
        try db.execute("DELETE FROM " + table)
      }
      try db.execute(
        """
        DELETE FROM app_metadata WHERE key NOT IN (
          'michelin_catalog_receipt','michelin_dataset_version','atomic_visit_photo_counts_v1',
          'palate_native_schema','michelin_suggestion_version')
        """)
      try Self.seedKeywords(db)
    }
    for key in ExpoSnapshot.Key.allCases { UserDefaults.standard.removeObject(forKey: key.rawValue) }
    UserDefaults.standard.set(false, forKey: "hasCompletedOnboarding")
    UserDefaults.standard.set(false, forKey: "hasCompletedInitialScan")
    UserDefaults.standard.set(true, forKey: Self.preferencesMigratedKey)
    try db.execute("PRAGMA wal_checkpoint(PASSIVE)")
  }
}
