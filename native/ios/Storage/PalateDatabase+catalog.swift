import Foundation

extension PalateDatabase {
  private struct Manifest: Decodable {
    let version: String
    let publishedAt: String
    let artifact: Artifact
    struct Artifact: Decodable { let byteLength: Int }
  }

  private struct Receipt: Codable {
    let version: String
    let publishedAt: String?
    let byteLength: Int?
    let etag: String?
  }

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

  private static func installedVersion(_ db: SQLiteConnection) throws -> String? {
    try db.rows("SELECT value FROM app_metadata WHERE key='michelin_dataset_version'").first?
      .string("value")
  }

  private func isVersion(_ version: String) -> Bool {
    let prefix = "catalog-v1-"
    let hash = version.utf8.dropFirst(prefix.utf8.count)
    return version.hasPrefix(prefix) && hash.count == 64
      && hash.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  // Validate the saved catalog header and schema without sweeping its pages during launch.
  private func attachDownloadedCatalog(_ file: URL, to db: SQLiteConnection) -> Bool {
    do {
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
    } catch {
      return false
    }
    do {
      let schema = try db.rows(
        "SELECT value FROM catalog.catalog_metadata WHERE key='schema_version'")
      guard schema.first?.string("value") == "1" else { throw StorageError("Unsupported catalog.") }
      return true
    } catch {
      try? db.execute("DETACH DATABASE catalog")
      return false
    }
  }

  func prepareCatalog(_ db: SQLiteConnection) throws {
    let manifest = try JSONDecoder().decode(
      Manifest.self,
      from: Data(contentsOf: resourcesURL.appendingPathComponent("michelin-catalog.json")))
    let bundledVersion = "catalog-v1-" + manifest.version
    let committed = try Self.installedVersion(db)
    var version = bundledVersion
    var file = resourcesURL.appendingPathComponent("michelin-catalog.sqlite")
    var receiptText = String(
      decoding: try JSONEncoder().encode(
        Receipt(
          version: version, publishedAt: manifest.publishedAt,
          byteLength: manifest.artifact.byteLength, etag: nil)), as: UTF8.self)
    if let committed, committed != bundledVersion, isVersion(committed) {
      let downloaded = catalogDirectory.appendingPathComponent(committed + ".sqlite")
      let text = try db.rows("SELECT value FROM app_metadata WHERE key='michelin_catalog_receipt'")
        .first?.string("value")
      let receipt = text.flatMap { try? JSONDecoder().decode(Receipt.self, from: Data($0.utf8)) }
      let size = try? downloaded.resourceValues(forKeys: [.fileSizeKey]).fileSize
      if let size, size > 0, receipt?.byteLength.map({ $0 == size }) ?? true,
        receipt?.publishedAt.map({ $0 >= manifest.publishedAt }) ?? true,
        attachDownloadedCatalog(downloaded, to: db)
      {
        file = downloaded
        version = committed
        if let text { receiptText = text }
      }
    }
    if version == bundledVersion {
      try db.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(file))])
    }
    let projected =
      try db.rows(
        "SELECT 1 FROM michelin_restaurants WHERE datasetVersion=? LIMIT 1", [.text(version)]
      ).first != nil
    if committed != version || !projected {
      try db.transaction {
        try Self.project(db, version: version, receipt: receiptText)
        try Self.refreshSuggestions(db, version: version)
      }
    } else if try !Self.suggestionsCurrent(db, version: version) {
      try db.transaction { try Self.refreshSuggestions(db, version: version) }
    }
    activeCatalogURL = file
  }

  // The caller verifies the digest before moving a downloaded release to its stable versioned URL.
  func installCatalog(url: URL, version: String, receipt: String? = nil) throws {
    guard isVersion(version),
      url.standardizedFileURL
        == catalogDirectory.appendingPathComponent(version + ".sqlite").standardizedFileURL
    else {
      throw StorageError("Invalid catalog version or installation path.")
    }
    _ = try open()
    guard let databaseURL else { throw StorageError("Journal unavailable.") }
    let candidate = try SQLiteConnection(url: databaseURL)
    try candidate.script(
      "PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL; PRAGMA cache_size=-8192; PRAGMA temp_store=MEMORY; PRAGMA mmap_size=67108864;"
    )
    try candidate.execute("ATTACH DATABASE ? AS catalog", [.text(try immutableURL(url))])
    try candidate.execute(
      "ATTACH DATABASE ? AS descriptions",
      [.text(try immutableURL(resourcesURL.appendingPathComponent("michelin-descriptions.sqlite")))]
    )
    let bytes = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize
    let fallback = Receipt(version: version, publishedAt: nil, byteLength: bytes, etag: nil)
    let text = try receipt ?? String(decoding: JSONEncoder().encode(fallback), as: UTF8.self)
    try candidate.transaction {
      try Self.project(candidate, version: version, receipt: text)
      try Self.refreshSuggestions(candidate, version: version)
    }
    connection = candidate
    activeCatalogURL = url
  }

  private static func project(_ db: SQLiteConnection, version: String, receipt: String) throws {
    try db.execute(CatalogProjection.sql, [.text(version)])
    guard
      try !db.rows(
        "SELECT 1 FROM michelin_restaurants WHERE datasetVersion=? LIMIT 1", [.text(version)]
      ).isEmpty
    else {
      throw StorageError("Michelin guide contained no mapped restaurants.")
    }
    try setMetadata(db, key: "michelin_dataset_version", value: version)
    try setMetadata(db, key: "michelin_catalog_receipt", value: receipt)
  }

  func recomputeSuggestions() throws -> Int {
    let db = try open()
    let version = try catalogVersion()
    return try db.transaction {
      try Self.refreshSuggestions(db, version: version, force: true)
      return try db.rows("SELECT COUNT(*) AS count FROM visits WHERE status='pending'").first?.int(
        "count") ?? 0
    }
  }

  private static func suggestionGeneration(_ version: String) -> String {
    version + ":geodesic-v1-r100-r200-l5"
  }

  private static func suggestionsCurrent(_ db: SQLiteConnection, version: String) throws -> Bool {
    try db.rows("SELECT value FROM app_metadata WHERE key='michelin_suggestion_version'").first?
      .string("value") == suggestionGeneration(version)
  }

  private static func refreshSuggestions(
    _ db: SQLiteConnection, version: String, force: Bool = false
  ) throws {
    if !force, try suggestionsCurrent(db, version: version) { return }
    if force { try db.execute("DELETE FROM legacy_review_selections") }
    let eligible =
      "v.status='pending' AND NOT EXISTS(SELECT 1 FROM legacy_review_selections saved WHERE saved.visitId=v.id)"
    try db.execute(
      "DELETE FROM visit_suggested_restaurants WHERE visitId IN (SELECT v.id FROM visits v WHERE \(eligible))"
    )
    // Keep the R-tree ahead of the edition lookup: searching the guide first touches every
    // listing for every visit. Through 84° latitude a 200 m radius spans less than 0.02°
    // longitude on either side. Near a pole or the date line, retain the full longitude range.
    try db.execute(
      """
      WITH centers AS (
        SELECT v.id,v.centerLat,v.centerLon,
          abs(v.centerLat)<=84 AND abs(v.centerLon)<179.98 AS localBox
        FROM visits v WHERE \(eligible)
      ), nearby AS (
        SELECT v.id visitId, m.id restaurantId,
          palate_distance(v.centerLat,v.centerLon,m.latitude,m.longitude) distance
        FROM centers v CROSS JOIN michelin_restaurant_spatial_index s
        CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
        WHERE m.datasetVersion=?
          AND s.minimumLatitude <= v.centerLat+0.00181 AND s.maximumLatitude >= v.centerLat-0.00181
          AND s.maximumLongitude >= CASE WHEN v.localBox THEN v.centerLon-0.02 ELSE -180 END
          AND s.minimumLongitude <= CASE WHEN v.localBox THEN v.centerLon+0.02 ELSE 180 END
      ), ranked AS (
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
