import Foundation

extension PalateDatabase {
  func immutableURL(_ url: URL) throws -> String {
    guard FileManager.default.fileExists(atPath: url.path),
      var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else {
      throw StorageError("Missing local database: " + url.lastPathComponent)
    }
    components.queryItems = [
      URLQueryItem(name: "mode", value: "ro"), URLQueryItem(name: "immutable", value: "1"),
    ]
    guard let uri = components.string else { throw StorageError("Invalid local database URL.") }
    return uri
  }

  func catalogURL() throws -> URL {
    _ = try open()
    guard let activeCatalogURL else { throw StorageError("Michelin guide unavailable.") }
    return activeCatalogURL
  }

  func catalogVersion() throws -> String {
    let db = try open()
    guard let version = try Self.installedVersion(db) else {
      throw StorageError("Michelin guide unavailable.")
    }
    return version
  }

  static func installedVersion(_ db: SQLiteConnection) throws -> String? {
    try db.first("SELECT value FROM app_metadata WHERE key='michelin_dataset_version'")?
      .string("value")
  }

  // EXISTS resolves every required column without scanning the guide at launch.
  private func attachDownloadedCatalog(_ file: URL, to db: SQLiteConnection) -> Bool {
    do {
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
    } catch {
      return false
    }
    do {
      guard try db.first("PRAGMA catalog.user_version")?.int("user_version") == 1,
        try db.hasRow(
        """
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

  func prepareCatalog(_ db: SQLiteConnection) throws {
    let manifest = try GuideRelease.decode(
      Data(contentsOf: resourcesURL.appendingPathComponent("michelin-catalog.json")))
    let committed = try Self.installedVersion(db)
    var receipt = manifest.receipt()
    var file = resourcesURL.appendingPathComponent("michelin-catalog.sqlite")
    if let committed, committed != receipt.version, GuideRelease.isDataset(committed) {
      let downloaded = catalogDirectory.appendingPathComponent(committed + ".sqlite")
      let saved = try Self.receipt(db, version: committed)
      let size = try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize
      if let size, size > 0, saved?.byteLength.map({ $0 == size }) ?? true,
        (saved?.publication ?? .distantFuture) >= (receipt.publication ?? .distantPast),
        attachDownloadedCatalog(downloaded, to: db)
      {
        file = downloaded
        receipt = .init(version: committed, publishedAt: saved?.publishedAt, byteLength: size, etag: saved?.etag)
      }
    }
    let version = receipt.version
    if version == manifest.datasetVersion {
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
    }
    if try committed != version || !Self.isProjected(db, version: version) {
      try Self.project(db, receipt: receipt)
    } else if try !Self.suggestionsCurrent(db, version: version) {
      try db.transaction { try Self.refreshSuggestions(db, version: version) }
    }
    activeCatalogURL = file
  }

  static func receipt(_ db: SQLiteConnection, version: String) throws -> GuideRelease.Receipt? {
    guard let text = try db.first(
      "SELECT value FROM app_metadata WHERE key='michelin_catalog_receipt'"
    )?.string("value"),
      let saved = try? JSONDecoder().decode(GuideRelease.Receipt.self, from: Data(text.utf8)),
      saved.version == version
    else { return nil }
    return saved
  }

  // Switch connections only after the new guide and suggestions commit together.
  func installCatalog(url: URL, receipt: GuideRelease.Receipt) throws {
    guard GuideRelease.isDataset(receipt.version),
      url.standardizedFileURL == catalogDirectory.appendingPathComponent(receipt.version + ".sqlite").standardizedFileURL
    else { throw StorageError("Invalid catalog version or installation path.") }
    guard let databaseURL else { throw StorageError("Journal unavailable.") }
    let candidate = try journalConnection(at: databaseURL)
    guard attachDownloadedCatalog(url, to: candidate) else { throw GuideDelta.Failure.invalidRelease }
    try Self.project(candidate, receipt: receipt)
    connection = candidate
    activeCatalogURL = url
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
    let db = try open()
    let version = try catalogVersion()
    return try db.transaction {
      try Self.refreshSuggestions(db, version: version, force: true)
      return try db.first("SELECT COUNT(*) AS count FROM visits WHERE status='pending'")?.int(
        "count") ?? 0
    }
  }

  private static func suggestionGeneration(_ version: String) -> String {
    version + ":geodesic-v1-r100-r200-l5"
  }

  private static func suggestionsCurrent(_ db: SQLiteConnection, version: String) throws -> Bool {
    try db.first("SELECT value FROM app_metadata WHERE key='michelin_suggestion_version'")?
      .string("value") == suggestionGeneration(version)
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

  private static func refreshSuggestions(
    _ db: SQLiteConnection, version: String, force: Bool = false
  ) throws {
    if force { try db.execute("DELETE FROM legacy_review_selections") }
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
