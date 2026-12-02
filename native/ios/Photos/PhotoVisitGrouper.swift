import Foundation

enum PhotoVisitGrouper {
  private struct Sample: Sendable {
    let id: String
    let time: Int
    let lat: Double
    let lon: Double
  }

  private static let pageSize = 1000
  private static let earthRadius = 6_371_000.0

  /// A group can straddle a page. Keep its trailing samples until the next group is known.
  static func run(database: PalateDatabase) async throws -> Int {
    var afterTime = Int.min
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
          SELECT id,creationTime,latitude,longitude FROM photos
          WHERE visitId IS NULL AND latitude BETWEEN -90 AND 90 AND longitude BETWEEN -180 AND 180
              AND (creationTime,id)>(?,?) ORDER BY creationTime,id LIMIT ?
          """, [.integer(Int64(cursorTime)), .text(cursorID), .integer(Int64(pageSize))]
        ).compactMap { row in
          guard let id = row.string("id"), let time = row.int("creationTime"),
            let lat = row.double("latitude"), let lon = row.double("longitude")
          else { return nil }
          return Sample(id: id, time: time, lat: lat, lon: lon)
        }
      }
      var ready: [[Sample]] = []
      for sample in page {
        if let last = group.last,
          sample.time - last.time > 10_800_000
            || meters(last.lat, last.lon, sample.lat, sample.lon) > 100
        {
          ready.append(group)
          group.removeAll(keepingCapacity: false)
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
          let ids = String(
            decoding: try JSONEncoder().encode(groups.flatMap { $0.map(\.id) }), as: UTF8.self)
          guard
            try db.rows(
              """
              SELECT 1 FROM json_each(?) candidate
              LEFT JOIN photos p ON p.id=candidate.value
              WHERE p.id IS NULL OR p.visitId IS NOT NULL LIMIT 1
              """, [.text(ids)]
            ).isEmpty
          else { return false }
          let ignored = try db.rows("SELECT latitude,longitude,radius FROM ignored_locations")
          for group in groups { try save(group, ignoring: ignored, db: db) }
          return true
        }
        guard saved else {
          group = []
          afterTime = Int.min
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

  private static func meters(_ lat: Double, _ lon: Double, _ otherLat: Double, _ otherLon: Double)
    -> Double
  {
    let r = Double.pi / 180
    let dLat = sin((lat - otherLat) * r / 2)
    let dLon = sin((lon - otherLon) * r / 2)
    let h = dLat * dLat + cos(lat * r) * cos(otherLat * r) * dLon * dLon
    return 2 * earthRadius * atan2(sqrt(max(0, h)), sqrt(max(0, 1 - h)))
  }

  private static func save(_ group: [Sample], ignoring ignored: [SQLRow], db: SQLiteConnection)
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
    let id =
      "\(Int(floor(Double(first.time)/3_600_000)))-\(hashCoordinate(lat))-\(hashCoordinate(lon))"
    let nearby = try suggestions(latitude: lat, longitude: lon, db: db)
    let rejected = ignored.contains { row in
      guard let x = row.double("latitude"), let y = row.double("longitude"),
        let r = row.double("radius")
      else {
        return false
      }
      return meters(lat, lon, x, y) <= r
    }
    let primary = nearby.first.flatMap { $0.distance <= 100 ? $0.id : nil }
    try db.execute(
      """
      INSERT INTO visits(id,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,updatedAt)
      VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
        startTime=MIN(visits.startTime,excluded.startTime),endTime=MAX(visits.endTime,excluded.endTime)
      """,
      [
        .text(id), primary.map(SQLValue.text) ?? .null, .text(rejected ? "rejected" : "pending"),
        .integer(Int64(first.time)), .integer(Int64(last.time)), .real(lat), .real(lon),
        .integer(Int64(Date().timeIntervalSince1970 * 1000)),
      ])
    for item in nearby {
      try db.execute(
        "INSERT OR IGNORE INTO visit_suggested_restaurants(visitId,restaurantId,distance) VALUES(?,?,?)",
        [.text(id), .text(item.id), .real(item.distance)])
    }
    for photo in group {
      try db.execute(
        "UPDATE photos SET visitId=? WHERE id=? AND visitId IS NULL", [.text(id), .text(photo.id)])
    }
    try db.execute(
      """
      UPDATE visits SET photoCount=(SELECT COUNT(*) FROM photos WHERE visitId=?),
      foodProbable=MAX(foodProbable,EXISTS(SELECT 1 FROM photos WHERE visitId=? AND foodDetected=1)) WHERE id=?
      """, [.text(id), .text(id), .text(id)])
  }

  // Match JS Math.round, including its -0 and integer string representation.
  private static func hashCoordinate(_ value: Double) -> String {
    let thousandths = Int(floor(value * 1000 + 0.5))
    return thousandths % 1000 == 0 ? String(thousandths / 1000) : String(Double(thousandths) / 1000)
  }

  private static func suggestions(latitude: Double, longitude: Double, db: SQLiteConnection) throws
    -> [(
      id: String, distance: Double
    )]
  {
    let degrees = 200 / earthRadius * 180 / .pi
    let minLatitude = max(-90, latitude - degrees)
    let maxLatitude = min(90, latitude + degrees)
    var width = 180.0
    if minLatitude > -90, maxLatitude < 90 {
      width = asin(min(1, sin(degrees * .pi / 180) / cos(latitude * .pi / 180))) * 180 / .pi
    }
    let low = longitude - width
    let high = longitude + width
    let windows: [(Double, Double)] =
      width == 180
      ? [(-180, 180)]
      : low < -180
        ? [(-180, high), (low + 360, 180)]
        : high > 180 ? [(low, 180), (-180, high - 360)] : [(low, high)]
    var result: [(id: String, distance: Double)] = []
    for (west, east) in windows {
      // Search the 200 m R-tree window first. Without planner statistics a reorderable
      // join can visit the entire active guide once for every photo group.
      let rows = try db.rows(
        """
        SELECT m.id,m.latitude,m.longitude FROM michelin_restaurant_spatial_index s
        CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
        WHERE s.minimumLatitude<=? AND s.maximumLatitude>=? AND s.minimumLongitude<=? AND s.maximumLongitude>=?
        AND m.datasetVersion=(SELECT value FROM app_metadata WHERE key='michelin_dataset_version')
        """, [.real(maxLatitude), .real(minLatitude), .real(east), .real(west)])
      for row in rows {
        guard let id = row.string("id"), let lat = row.double("latitude"),
          let lon = row.double("longitude")
        else { continue }
        let distance = meters(latitude, longitude, lat, lon)
        if distance <= 200 { result.append((id, distance)) }
      }
    }
    return Array(result.sorted { ($0.distance, $0.id) < ($1.distance, $1.id) }.prefix(5))
  }
}
