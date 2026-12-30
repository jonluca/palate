import Foundation

enum PhotoVisitGrouper {
  private struct Sample: Sendable {
    let id: String
    let time: Double
    let lat: Double
    let lon: Double
  }

  private static let pageSize = 1000

  /// A group can straddle a page. Keep its trailing samples until the next group is known.
  static func run(database: PalateDatabase) async throws -> Int {
    var afterTime = -Double.infinity
    var afterID = ""
    var group: [Sample] = []
    var created = 0
    while true {
      try Task.checkCancellation()
      let cursorTime = afterTime
      let cursorID = afterID
      let page: [Sample] = try await database.read { db in
        try db.rows(
          """
          SELECT id,creationTime,latitude,longitude FROM photos p
          WHERE \(PalateSchema.availableForGrouping)
              AND (creationTime,id)>(?,?) ORDER BY creationTime,id LIMIT ?
          """, [.real(cursorTime), .text(cursorID), .integer(Int64(pageSize))]
        ).compactMap { row in
          guard let id = row.string("id"), let time = row.double("creationTime"),
            let lat = row.double("latitude"), let lon = row.double("longitude")
          else { return nil }
          return Sample(id: id, time: time, lat: lat, lon: lon)
        }
      }
      var ready: [[Sample]] = []
      for sample in page {
        if let last = group.last,
          sample.time - last.time > 10_800_000
            || SQLiteConnection.meters(last.lat, last.lon, sample.lat, sample.lon) > 100
        {
          ready.append(group)
          group = []
        }
        group.append(sample)
      }
      if page.count < pageSize, !group.isEmpty {
        ready.append(group)
        group = []
      }
      if !ready.isEmpty {
        let groups = ready
        let saved = try await database.write { db in
          // A user can move or remove a photo while a multi-page group is being assembled.
          // Re-read the still-unassigned stream if that happened before the write.
          guard
            try !db.hasRow(
              """
              SELECT 1 FROM json_each(?) candidate
              LEFT JOIN photos p ON p.id=candidate.value
              WHERE p.id IS NULL OR (\(PalateSchema.availableForGrouping)) IS NOT TRUE
              """, [.json(groups.flatMap { $0.map(\.id) })]
            )
          else { return false }
          guard let version = try PalateDatabase.installedVersion(db) else {
            throw StorageError("Michelin guide unavailable.")
          }
          let ignored = try db.rows("SELECT latitude,longitude,radius FROM ignored_locations")
          for group in groups {
            try Task.checkCancellation()
            try save(group, ignoring: ignored, version: version, db: db)
          }
          return true
        }
        guard saved else {
          group = []
          afterTime = -Double.infinity
          afterID = ""
          continue
        }
        created += ready.count
      }
      guard page.count == pageSize, let last = page.last else { break }
      afterTime = last.time
      afterID = last.id
    }
    return created
  }

  private static func save(_ group: [Sample], ignoring ignored: [SQLRow], version: String, db: SQLiteConnection)
    throws
  {
    guard let first = group.first, let last = group.last else { return }
    let lat = group.reduce(0) { $0 + $1.lat } / Double(group.count)
    var lon = group.reduce(0) { $0 + $1.lon } / Double(group.count)
    if let low = group.lazy.map(\.lon).min(), let high = group.lazy.map(\.lon).max(),
      high - low > 180
    {
      let x = group.reduce(0.0) { $0 + cos($1.lon * .pi / 180) }
      let y = group.reduce(0.0) { $0 + sin($1.lon * .pi / 180) }
      lon =
        hypot(x, y) > Double(group.count) * 8 * Double.ulpOfOne
        ? atan2(y, x) * 180 / .pi : first.lon
      if lon == 180 { lon = -180 }
    }
    guard let hour = Int(exactly: floor(first.time / 3_600_000)) else {
      throw StorageError("Invalid photo creation date.")
    }
    let id = "\(hour)-\(hashCoordinate(lat))-\(hashCoordinate(lon))"
    let nearby = try db.rows(
      """
      WITH candidates(id,centerLat,centerLon) AS (VALUES(NULL,?2,?3)),
      \(PalateDatabase.nearbyRestaurants)
      SELECT restaurantId,distance FROM nearby WHERE distance<=200 ORDER BY distance,restaurantId LIMIT 5
      """, [.text(version), .real(lat), .real(lon)])
    let rejected = ignored.contains { row in
      guard let x = row.double("latitude"), let y = row.double("longitude"),
        let r = row.double("radius")
      else {
        return false
      }
      return SQLiteConnection.meters(lat, lon, x, y) <= r
    }
    let primary = nearby.first.flatMap { ($0.double("distance") ?? .infinity) <= 100 ? $0.string("restaurantId") : nil }
    try db.execute(
      """
      INSERT INTO visits(id,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,updatedAt)
      VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
        startTime=MIN(visits.startTime,excluded.startTime),endTime=MAX(visits.endTime,excluded.endTime)
      """,
      [
        .text(id), primary.map(SQLValue.text) ?? .null, .text(rejected ? "rejected" : "pending"),
        .real(first.time), .real(last.time), .real(lat), .real(lon),
        JournalWrite.now,
      ])
    for item in nearby {
      try db.execute(
        "INSERT OR IGNORE INTO visit_suggested_restaurants(visitId,restaurantId,distance) VALUES(?,?,?)",
        [.text(id), item["restaurantId"], item["distance"]])
    }
    if group.count == 1 {
      try db.execute("UPDATE photos SET visitId=? WHERE id=?", [.text(id), .text(first.id)])
    } else {
      try db.execute(
        "UPDATE photos SET visitId=? WHERE id IN (SELECT value FROM json_each(?))",
        [.text(id), .json(group.map(\.id))])
    }
    try db.execute(
      """
      UPDATE visits SET photoCount=(SELECT COUNT(*) FROM photos WHERE visitId=?1),
      foodProbable=MAX(foodProbable,EXISTS(SELECT 1 FROM photos WHERE visitId=?1 AND foodDetected=1)) WHERE id=?1
      """, [.text(id)])
  }

  // Match JS Math.round, including its -0 and integer string representation.
  private static func hashCoordinate(_ value: Double) -> String {
    let thousandths = Int(floor(value * 1000 + 0.5))
    return thousandths % 1000 == 0 ? String(thousandths / 1000) : String(Double(thousandths) / 1000)
  }
}
