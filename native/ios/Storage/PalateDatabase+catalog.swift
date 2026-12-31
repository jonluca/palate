import Foundation

extension PalateDatabase {
  func immutableURL(_ url: URL) throws -> String {
    guard FileManager.default.fileExists(atPath: url.path) else {
      throw StorageError("Missing local database: " + url.lastPathComponent)
    }
    return url.appending(queryItems: [
      .init(name: "mode", value: "ro"), .init(name: "immutable", value: "1"),
    ]).absoluteString
  }

  func catalog() throws -> GuideRelease.Installation { try open().guide }
  func catalogVersion() throws -> String { try catalog().receipt.version }

  static func installedVersion(_ db: SQLiteConnection) throws -> String? {
    try metadata(db, "michelin_dataset_version")
  }

  // EXISTS resolves every required column without scanning the guide at launch.
  private func attachCatalog(_ file: URL, to db: SQLiteConnection) -> Bool {
    do {
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
      guard try db.first("PRAGMA catalog.user_version")?.int("user_version") == 1,
        try db.hasRow("""
          SELECT 1 FROM catalog.catalog_metadata WHERE key='schema_version' AND value='1'
            AND EXISTS(SELECT id,active,name,latitude,longitude,address,location,cuisine,
                              description,facilities_and_services,url FROM catalog.restaurants)
            AND EXISTS(SELECT id,restaurant_id,year,distinction,green_star,price FROM catalog.restaurant_awards)
            AND EXISTS(SELECT restaurant_id,distinction,green_star,price FROM catalog.current_listings)
          """) else { throw GuideDelta.Failure.invalidRelease }
      return true
    } catch {
      try? db.execute("DETACH DATABASE catalog")
      return false
    }
  }

  func prepareCatalog(_ db: SQLiteConnection) throws -> GuideRelease.Installation {
    let manifest = try GuideRelease.decode(
      Data(contentsOf: resourcesURL.appendingPathComponent("michelin-catalog.json")))
    var directory = catalogDirectory
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var attributes = URLResourceValues()
    attributes.isExcludedFromBackup = true
    try? directory.setResourceValues(attributes)

    let committed = try Self.installedVersion(db)
    let guide: GuideRelease.Installation
    if let committed, GuideRelease.isDataset(committed),
      let cached = try cachedGuide(db, version: committed, bundled: manifest.receipt())
    {
      guide = cached
    } else {
      let file = try manifest.unpack(from: resourcesURL, into: directory)
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
      guide = .init(url: file, receipt: manifest.receipt())
    }
    let version = guide.receipt.version
    if try committed != version || !Self.isProjected(db, version: version) {
      try Self.project(db, receipt: guide.receipt)
    } else if try Self.metadata(db, "michelin_suggestion_version") != Self.suggestionGeneration(version) {
      try db.transaction { try Self.refreshSuggestions(db, version: version) }
    }
    return guide
  }

  private func cachedGuide(_ db: SQLiteConnection, version: String, bundled: GuideRelease.Receipt)
    throws -> GuideRelease.Installation?
  {
    let url = catalogDirectory.appendingPathComponent(version + ".sqlite")
    guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > 0 else { return nil }
    if version == bundled.version {
      guard size == bundled.byteLength, attachCatalog(url, to: db) else { return nil }
      return .init(url: url, receipt: bundled)
    }
    let saved = try Self.metadata(db, "michelin_catalog_receipt").flatMap {
      try? JSONDecoder().decode(GuideRelease.Receipt.self, from: Data($0.utf8))
    }
    // Older installations can have a valid guide without a matching receipt.
    let receipt = saved?.version == version ? saved : nil
    guard (receipt?.byteLength ?? size) == size,
      (receipt?.publication ?? .distantFuture) >= (bundled.publication ?? .distantPast),
      attachCatalog(url, to: db)
    else { return nil }
    return .init(url: url, receipt: .init(
      version: version, publishedAt: receipt?.publishedAt, byteLength: size, etag: receipt?.etag))
  }

  // Switch connections only after the new guide and suggestions commit together.
  func installCatalog(url: URL, receipt: GuideRelease.Receipt) throws {
    guard GuideRelease.isDataset(receipt.version),
      url.standardizedFileURL == catalogDirectory.appendingPathComponent(receipt.version + ".sqlite").standardizedFileURL
    else { throw StorageError("Invalid catalog version or installation path.") }
    guard let databaseURL else { throw StorageError("Journal unavailable.") }
    let candidate = try journalConnection(at: databaseURL)
    guard attachCatalog(url, to: candidate) else { throw GuideDelta.Failure.invalidRelease }
    try Self.project(candidate, receipt: receipt)
    journal = Journal(db: candidate, url: databaseURL, guide: .init(url: url, receipt: receipt))
  }

  private static func isProjected(_ db: SQLiteConnection, version: String) throws -> Bool {
    try db.hasRow(
      "SELECT 1 FROM michelin_restaurants WHERE datasetVersion=?", [.text(version)]
    )
  }

  private static func project(_ db: SQLiteConnection, receipt: GuideRelease.Receipt) throws {
    try db.transaction {
      let version = receipt.version
      try db.execute(CatalogProjection.sql, [.text(version)])
      guard db.changes > 0, try isProjected(db, version: version) else {
        throw StorageError("Michelin guide contained no mapped restaurants.")
      }
      try setMetadata(db, key: "michelin_dataset_version", value: version)
      try db.execute("INSERT OR REPLACE INTO app_metadata VALUES('michelin_catalog_receipt',?)", [.json(receipt)])
      try refreshSuggestions(db, version: version)
    }
  }

  func recomputeSuggestions() throws -> Int {
    let journal = try open()
    let db = journal.db
    return try db.transaction {
      try db.execute("DELETE FROM legacy_review_selections")
      try Self.refreshSuggestions(db, version: journal.guide.receipt.version)
      return try db.first("SELECT COUNT(*) AS count FROM visits WHERE status='pending'")?.int("count") ?? 0
    }
  }

  private static func suggestionGeneration(_ version: String) -> String {
    version + ":geodesic-v1-r100-r200-l5"
  }

  // Keep the R-tree ahead of the edition lookup: searching the guide first touches every
  // listing for every visit. Through 84° latitude a 200 m radius spans less than 0.02°
  // longitude on either side. Near a pole or the date line, retain the full longitude range.
  static let nearbyRestaurants = """
      centers AS (
        SELECT v.id,v.centerLat,v.centerLon,
          abs(v.centerLat)<=84 AND abs(v.centerLon)<179.98 AS localBox
        FROM candidates v
      ), nearby AS (
        SELECT v.id visitId, m.id restaurantId,
          palate_distance(v.centerLat,v.centerLon,m.latitude,m.longitude) distance
        FROM centers v CROSS JOIN michelin_restaurant_spatial_index s
        CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
        WHERE m.datasetVersion=?1
          AND s.minimumLatitude <= v.centerLat+0.00181 AND s.maximumLatitude >= v.centerLat-0.00181
          AND s.maximumLongitude >= CASE WHEN v.localBox THEN v.centerLon-0.02 ELSE -180 END
          AND s.minimumLongitude <= CASE WHEN v.localBox THEN v.centerLon+0.02 ELSE 180 END
      )
      """

  private static func refreshSuggestions(_ db: SQLiteConnection, version: String) throws {
    let eligible =
      "v.status='pending' AND NOT EXISTS(SELECT 1 FROM legacy_review_selections saved WHERE saved.visitId=v.id)"
    try db.execute(
      "DELETE FROM visit_suggested_restaurants WHERE visitId IN (SELECT v.id FROM visits v WHERE \(eligible))"
    )
    try db.execute(
      """
      WITH candidates AS (SELECT id,centerLat,centerLon FROM visits v WHERE \(eligible)),
      \(nearbyRestaurants), ranked AS (
        SELECT *, ROW_NUMBER() OVER (PARTITION BY visitId ORDER BY distance,restaurantId) AS rank
        FROM nearby WHERE distance <= 200
      )
      INSERT INTO visit_suggested_restaurants(visitId,restaurantId,distance)
      SELECT visitId,restaurantId,distance FROM ranked WHERE rank <= 5
      """, [.text(version)])
    try db.execute(
      """
      UPDATE visits AS v SET suggestedRestaurantId=(
        SELECT restaurantId FROM visit_suggested_restaurants
        WHERE visitId=v.id AND distance<=100 ORDER BY distance,restaurantId LIMIT 1
      ) WHERE \(eligible)
      """)
    try setMetadata(db, key: "michelin_suggestion_version", value: suggestionGeneration(version))
  }
}
