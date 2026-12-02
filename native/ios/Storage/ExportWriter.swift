import Foundation

final class ExportWriter {
  private let file: FileHandle
  private let predicate: String
  private let arguments: [SQLValue]
  private var buffer = Data()
  private let dateFormatter = DateFormatter()
  private let timeFormatter = DateFormatter()
  private let iso = ISO8601DateFormatter()

  init(file: FileHandle, status: String) {
    self.file = file
    predicate = status == "all" ? "1" : "v.status=?"
    arguments = status == "all" ? [] : [.text(status)]
    dateFormatter.locale = Locale(identifier: "en_US_POSIX")
    dateFormatter.calendar = Calendar(identifier: .gregorian)
    dateFormatter.dateFormat = "yyyy-MM-dd"
    // Hermes Intl uses the preferred language's default hour cycle for the exported text.
    timeFormatter.locale = Locale(
      identifier: Locale.preferredLanguages.first ?? Locale.current.identifier)
    timeFormatter.setLocalizedDateFormatFromTemplate("jmm")
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  }

  private func append(_ text: String) throws {
    buffer.append(contentsOf: text.utf8)
    if buffer.count >= 65_536 { try flush() }
  }

  private func flush() throws {
    try file.write(contentsOf: buffer)
    buffer.removeAll(keepingCapacity: true)
  }

  // SQLite's JSON encoder otherwise shortens REALs to 15 significant digits.
  private static func jsonNumber(_ column: String) -> String {
    "json(CASE WHEN abs(\(column))<=1.7976931348623157e308 THEN printf('%!.17g',\(column)) END)"
  }

  private static func jsonLabels(_ column: String) -> String {
    // The Expo record parser retained only arrays of objects with a string label and finite confidence.
    """
    json(CASE WHEN json_valid(\(column)) THEN CASE WHEN json_type(\(column))='array' AND NOT EXISTS (
      SELECT 1 FROM json_each(\(column)) entry WHERE CASE WHEN entry.type='object' THEN
        json_type(entry.value,'$.label') IS NOT 'text' OR
        COALESCE(json_type(entry.value,'$.confidence') IN ('real','integer') AND
          abs(json_extract(entry.value,'$.confidence'))<=1.7976931348623157e308,0)=0
        ELSE 1 END) THEN \(column) END END)
    """
  }

  private static let restaurantFields = """
    'id',r.id,'name',r.name,'latitude',\(jsonNumber("r.latitude")),'longitude',\(jsonNumber("r.longitude")),
    'address',r.address,'phone',r.phone,'website',r.website,'googlePlaceId',r.googlePlaceId,
    'cuisine',r.cuisine,'priceLevel',r.priceLevel,'rating',\(jsonNumber("r.rating")),'notes',r.notes
    """

  func write(_ db: SQLiteConnection, format: String, includePhotos: Bool) throws {
    let isJSON = format == "json"
    if isJSON {
      let stats =
        try db.rows(
          """
          SELECT json_object('totalVisits',COUNT(*),'confirmedVisits',COALESCE(SUM(status='confirmed'),0),
            'totalPhotos',COALESCE(SUM((SELECT COUNT(*) FROM photos p WHERE p.visitId=v.id)),0),
            'uniqueRestaurants',COUNT(DISTINCT r.id)) stats FROM visits v LEFT JOIN restaurants r ON r.id=v.restaurantId WHERE \(predicate)
          """, arguments
        ).first?.string("stats") ?? "{}"
      try append("{\"exportedAt\":\"\(iso.string(from: Date()))\",\"stats\":\(stats),\"visits\":[")
    } else {
      try append(
        "Visit Date,Start Time,End Time,Duration,Restaurant Name,Restaurant ID,Status,Photo Count,Latitude,Longitude,Visit ID"
      )
    }
    var first = true
    let visitFields =
      isJSON
      ? """
      v.*, CASE WHEN r.id IS NULL THEN 'null' ELSE json_object(\(Self.restaurantFields)) END restaurant
      """
      : "v.id,v.status,v.startTime,v.endTime,v.centerLat,v.centerLon,r.id resolvedRestaurantId,r.name restaurantName"
    try db.forEach(
      """
      SELECT \(visitFields),
        (SELECT COUNT(*) FROM photos p WHERE p.visitId=v.id) exactCount
      FROM visits v LEFT JOIN restaurants r ON r.id=v.restaurantId
      WHERE \(predicate) ORDER BY v.startTime DESC,v.id
      """, arguments
    ) { row in
      try Task.checkCancellation()
      if isJSON && !first { try append(",") }
      try autoreleasepool {
        try writeVisit(row, db: db, isJSON: isJSON, includePhotos: includePhotos)
      }
      first = false
    }
    if isJSON {
      try append("],\"restaurants\":[")
      first = true
      try db.forEach(
        """
        SELECT json_object(\(Self.restaurantFields),'visitCount',COUNT(v.id)) AS data
        FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE \(predicate)
        GROUP BY r.id ORDER BY COUNT(v.id) DESC,r.rowid
        """, arguments
      ) { row in
        if !first { try append(",") }
        try append(row.string("data") ?? "null")
        first = false
      }
      try append("]}")
    }
    try flush()
  }

  private func writeVisit(_ row: SQLRow, db: SQLiteConnection, isJSON: Bool, includePhotos: Bool)
    throws
  {
    let startStamp = row.double("startTime") ?? 0
    let endStamp = row.double("endTime") ?? startStamp
    let start = Date(timeIntervalSince1970: startStamp / 1000)
    let end = Date(timeIntervalSince1970: endStamp / 1000)
    let date = dateFormatter.string(from: start)
    let from = timeFormatter.string(from: start)
    let to = timeFormatter.string(from: end)
    let minutes = Int(((endStamp - startStamp) / 60_000).rounded())
    let duration =
      minutes < 60
      ? "\(minutes) minutes"
      : (minutes.isMultiple(of: 60)
        ? "\(minutes / 60) hours" : "\(minutes / 60)h \(minutes % 60)m")
    let id = row.string("id") ?? ""
    let status = row.string("status") ?? ""
    let count = row.int("exactCount") ?? 0
    let latitude = row.double("centerLat") ?? 0
    let longitude = row.double("centerLon") ?? 0
    if isJSON {
      var fields: [String: Any] = [
        "visitId": id, "status": status, "visitDate": date, "startTime": from, "endTime": to,
        "duration": duration, "startTimestamp": startStamp, "endTimestamp": endStamp,
        "location": ["latitude": latitude, "longitude": longitude], "photoCount": count,
        "foodProbable": row.int("foodProbable") == 1,
        "calendarEvent": [
          "id": row.string("calendarEventId") as Any,
          "title": row.string("calendarEventTitle") as Any,
          "location": row.string("calendarEventLocation") as Any,
          "isAllDay": row.int("calendarEventIsAllDay").map { $0 != 0 } as Any,
        ],
        "updatedAt": row.double("updatedAt").flatMap { $0 == 0 ? nil : $0 }.map {
          iso.string(from: Date(timeIntervalSince1970: $0.rounded(.towardZero) / 1000))
        } as Any,
      ]
      for key in ["notes", "suggestedRestaurantId", "awardAtVisit", "exportedToCalendarId"] {
        fields[key] = row.string(key) as Any
      }
      let encoded = try JSONSerialization.data(withJSONObject: fields)
      buffer.append(encoded.dropLast())
      try append(",\"restaurant\":\(row.string("restaurant") ?? "null"),\"photos\":[")
      if includePhotos { try writePhotos(db, visitID: id) }
      try append("]}")
    } else {
      let values = [
        date, from, to, duration,
        row.string("restaurantName").flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown",
        row.string("resolvedRestaurantId") ?? "",
        status, String(count), String(format: "%.6f", latitude),
        String(format: "%.6f", longitude), id,
      ]
      try append(
        "\n"
          + values.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(
            separator: ","))
    }
  }

  private static let photosSQL = """
    SELECT json_object('id',id,'uri',uri,'createdAt',strftime('%Y-%m-%dT%H:%M:%fZ',CAST(creationTime AS INTEGER)/1000.0,'unixepoch'),
      'latitude',\(jsonNumber("latitude")),'longitude',\(jsonNumber("longitude")),
      'mediaType',COALESCE(mediaType,'photo'),'duration',\(jsonNumber("duration")),
      'foodDetected',json(CASE foodDetected WHEN 1 THEN 'true' WHEN 0 THEN 'false' ELSE 'null' END),
      'foodConfidence',\(jsonNumber("foodConfidence")),'foodLabels',\(jsonLabels("foodLabels")),
      'allLabels',\(jsonLabels("allLabels"))) AS data
    FROM photos WHERE visitId=? ORDER BY CASE WHEN foodDetected=1 THEN 0 WHEN foodDetected=0 THEN 1 ELSE 2 END, creationTime,id
    """

  private func writePhotos(_ db: SQLiteConnection, visitID: String) throws {
    var first = true
    try db.forEach(
      Self.photosSQL, [.text(visitID)]
    ) { row in
      try Task.checkCancellation()
      if !first { try append(",") }
      try append(row.string("data") ?? "null")
      first = false
    }
  }
}
