import Foundation

final class ExportWriter {
  enum Format: String, Sendable { case json, csv }
  enum Filter: String, Sendable { case confirmed, pending, rejected, all }

  private let encoder = JSONEncoder()
  private let file: FileHandle
  private let predicate: String
  private let arguments: [SQLValue]
  private var buffer = Data()
  private let dateFormatter = DateFormatter()
  private let timeFormatter = DateFormatter()
  private let iso = ISO8601DateFormatter()

  init(file: FileHandle, status: Filter) {
    self.file = file
    predicate = status == .all ? "1" : "v.status=?"
    arguments = status == .all ? [] : [.text(status.rawValue)]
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
    "json(CASE WHEN \(column) BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308 THEN printf('%!.17g',\(column)) END)"
  }

  private static func jsonLabels(_ column: String) -> String {
    // The Expo record parser retained only arrays of objects with a string label and finite confidence.
    """
    json(CASE WHEN json_valid(\(column)) THEN CASE WHEN json_type(\(column))='array' AND NOT EXISTS (
      SELECT 1 FROM json_each(\(column)) entry WHERE CASE WHEN entry.type='object' THEN
        json_type(entry.value,'$.label') IS NOT 'text' OR
        COALESCE(json_type(entry.value,'$.confidence') IN ('real','integer') AND
          json_extract(entry.value,'$.confidence') BETWEEN -1.7976931348623157e308 AND 1.7976931348623157e308,0)=0
        ELSE 1 END) THEN \(column) END END)
    """
  }

  private static let restaurantFields = """
    'id',r.id,'name',r.name,'latitude',\(jsonNumber("r.latitude")),'longitude',\(jsonNumber("r.longitude")),
    'address',r.address,'phone',r.phone,'website',r.website,'googlePlaceId',r.googlePlaceId,
    'cuisine',r.cuisine,'priceLevel',r.priceLevel,'rating',\(jsonNumber("r.rating")),'notes',r.notes
    """

  private static let visitFields = """
    json_object('visitId',v.id,'status',v.status,'startTimestamp',v.startTime,'endTimestamp',v.endTime,
      'foodProbable',json(CASE WHEN v.foodProbable=1 THEN 'true' ELSE 'false' END),
      'notes',v.notes,'suggestedRestaurantId',v.suggestedRestaurantId,'awardAtVisit',v.awardAtVisit,
      'exportedToCalendarId',v.exportedToCalendarId,
      'updatedAt',strftime('%Y-%m-%dT%H:%M:%fZ',CAST(NULLIF(v.updatedAt,0) AS INTEGER)/1000.0,'unixepoch'),
      'calendarEvent',json_object('id',v.calendarEventId,'title',v.calendarEventTitle,
        'location',v.calendarEventLocation,'isAllDay',json(CASE WHEN v.calendarEventIsAllDay IS NULL THEN 'null'
          WHEN v.calendarEventIsAllDay=0 THEN 'false' ELSE 'true' END)),
      'restaurant',json(CASE WHEN r.id IS NULL THEN 'null' ELSE json_object(\(restaurantFields)) END)) data
    """

  // Keep the localized display strings and full-precision coordinates in Swift.
  private struct DisplayFields: Encodable {
    let visitDate, startTime, endTime, duration: String
    let location: [String: Double]
    let photoCount: Int
  }

  func write(_ db: SQLiteConnection, format: Format, includePhotos: Bool) throws {
    let isJSON = format == .json
    if isJSON {
      let stats =
        try db.first(
          """
          SELECT json_object('totalVisits',COUNT(*),'confirmedVisits',COALESCE(SUM(status='confirmed'),0),
            'totalPhotos',COALESCE(SUM((SELECT COUNT(*) FROM photos p WHERE p.visitId=v.id)),0),
            'uniqueRestaurants',COUNT(DISTINCT r.id)) stats FROM visits v LEFT JOIN restaurants r ON r.id=v.restaurantId WHERE \(predicate)
          """, arguments
        )?.string("stats") ?? "{}"
      try append("{\"exportedAt\":\"\(iso.string(from: Date()))\",\"stats\":\(stats),\"visits\":[")
    } else {
      try append(
        "Visit Date,Start Time,End Time,Duration,Restaurant Name,Restaurant ID,Status,Photo Count,Latitude,Longitude,Visit ID"
      )
    }
    var first = true
    let fields = isJSON ? Self.visitFields : "v.status,r.id resolvedRestaurantId,r.name restaurantName"
    try db.forEach(
      """
      SELECT v.id,v.startTime,v.endTime,v.centerLat,v.centerLon,\(fields),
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
      try writeObjects(db,
        """
        SELECT json_object(\(Self.restaurantFields),'visitCount',COUNT(v.id)) AS data
        FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE \(predicate)
        GROUP BY r.id ORDER BY COUNT(v.id) DESC,r.rowid
        """, arguments)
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
    guard let minutes = Int(exactly: ((endStamp - startStamp) / 60_000).rounded()) else {
      throw StorageError("Invalid visit duration.")
    }
    let duration =
      minutes < 60
      ? "\(minutes) minutes"
      : (minutes.isMultiple(of: 60)
        ? "\(minutes / 60) hours" : "\(minutes / 60)h \(minutes % 60)m")
    let id = row.string("id") ?? ""
    let count = row.int("exactCount") ?? 0
    let latitude = row.double("centerLat") ?? 0
    let longitude = row.double("centerLon") ?? 0
    if isJSON {
      let fields = DisplayFields(
        visitDate: date, startTime: from, endTime: to, duration: duration,
        location: ["latitude": latitude, "longitude": longitude], photoCount: count)
      guard let data = row.string("data") else { throw StorageError("Invalid visit data.") }
      buffer.append(contentsOf: data.utf8.dropLast())
      buffer.append(UInt8(ascii: ","))
      buffer.append(try encoder.encode(fields).dropFirst().dropLast())
      try append(",\"photos\":[")
      if includePhotos { try writeObjects(db, Self.photosSQL, [.text(id)]) }
      try append("]}")
    } else {
      let values = [
        date, from, to, duration,
        row.string("restaurantName").flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown",
        row.string("resolvedRestaurantId") ?? "",
        row.string("status") ?? "", String(count), String(format: "%.6f", latitude),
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

  private func writeObjects(_ db: SQLiteConnection, _ sql: String, _ arguments: [SQLValue]) throws {
    var first = true
    try db.forEach(sql, arguments) { row in
      try Task.checkCancellation()
      if !first { try append(",") }
      try append(row.string("data") ?? "null")
      first = false
    }
  }
}
