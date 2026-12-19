import CoreLocation
import Foundation

enum JournalWrite {
  static var now: SQLValue { .integer(Int64(Date().timeIntervalSince1970 * 1_000)) }
  static func optional(_ value: String) -> SQLValue { value.isEmpty ? .null : .text(value) }

  static func register(_ db: SQLiteConnection, _ place: JournalPlace) throws {
    try db.execute(
      """
      INSERT INTO restaurants(id,name,latitude,longitude,address,cuisine,phone,website,priceLevel,notes)
      VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO NOTHING
      """,
      [
        .text(place.id), .text(place.name), .real(place.latitude), .real(place.longitude),
        optional(place.address), optional(place.cuisine), optional(place.phone), optional(place.website),
        place.price.map { .integer(Int64($0)) } ?? .null, optional(place.notes),
      ])
  }

  static func award(
    _ db: SQLiteConnection, restaurantID: String, date: Date, latitude: Double, longitude: Double
  ) throws -> SQLValue {
    let calendar = JournalTimeZone.calendar(latitude: latitude, longitude: longitude)
    return try award(db, restaurantID: restaurantID, year: calendar.component(.year, from: date))
  }

  static func award(_ db: SQLiteConnection, restaurantID: String, year visitYear: Int) throws -> SQLValue {
    guard restaurantID.hasPrefix("michelin-"), let id = Int64(restaurantID.dropFirst(9)) else {
      return .null
    }
    let year = SQLValue.integer(Int64(visitYear))
    let row = try db.rows(
      """
      SELECT distinction,green_star FROM catalog.restaurant_awards WHERE restaurant_id=?
      ORDER BY (year<=?) DESC, CASE WHEN year<=? THEN -year ELSE year END LIMIT 1
      """, [.integer(id), year, year]
    ).first
    let labels = [row?.string("distinction"), row?.int("green_star") == 1 ? "Green Star" : nil]
      .compactMap { $0 }.filter { !$0.isEmpty }
    return optional(labels.joined(separator: ", "))
  }

  static func award(_ db: SQLiteConnection, place: JournalPlace, date: Date) -> SQLValue {
    // A missing historical catalog must not prevent saving a visit.
    (try? award(
      db, restaurantID: place.id, date: date, latitude: place.latitude, longitude: place.longitude
    )) ?? .null
  }

  static func confirm(_ db: SQLiteConnection, visitID: String, date: Date, place: JournalPlace)
    throws
  {
    try register(db, place)
    try db.execute(
      """
      UPDATE visits SET restaurantId=?1,status='confirmed',
        awardAtVisit=CASE WHEN restaurantId=?1 THEN coalesce(awardAtVisit,?2) ELSE ?2 END,
        updatedAt=?3 WHERE id=?4 AND status='pending'
      """, [.text(place.id), award(db, place: place, date: date), now, .text(visitID)])
  }

  static func manual(_ db: SQLiteConnection, place: JournalPlace, date: Date, notes: String) throws
  {
    try register(db, place)
    let ms = Int64(date.timeIntervalSince1970 * 1_000)
    try db.execute(
      """
      INSERT INTO visits(id,restaurantId,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,notes,awardAtVisit,updatedAt)
      VALUES(?,?,(SELECT id FROM michelin_restaurants WHERE id=?),'confirmed',?,?,?,?,?,?,?)
      """,
      [
        .text("manual-\(UUID().uuidString)"), .text(place.id), .text(place.id), .integer(ms),
        .integer(ms + 3_600_000), .real(place.latitude), .real(place.longitude), optional(notes),
        award(db, place: place, date: date), now,
      ])
  }

  static func status(_ db: SQLiteConnection, _ id: String, _ value: String) throws {
    try db.execute(
      "UPDATE visits SET status=?,updatedAt=? WHERE id=?", [.text(value), now, .text(id)])
  }

  static func merge(_ db: SQLiteConnection, target: String, source: String) throws {
    guard target != source,
      try db.rows("SELECT id FROM visits WHERE id IN (?,?)", [.text(target), .text(source)]).count
        == 2
    else {
      throw CocoaError(.fileNoSuchFile)
    }
    let ids: [SQLValue] = [.text(target), .text(source)]
    try db.execute("UPDATE photos SET visitId=? WHERE visitId=?", ids)
    try db.execute(
      """
      UPDATE visits AS t SET startTime=min(t.startTime,s.startTime),endTime=max(t.endTime,s.endTime),
      centerLat=coalesce(p.lat,t.centerLat),centerLon=coalesce(p.lon,t.centerLon),photoCount=p.n,
      notes=CASE WHEN coalesce(s.notes,'')='' OR t.notes=s.notes THEN t.notes
                 WHEN coalesce(t.notes,'')='' THEN s.notes ELSE t.notes||char(10,10)||s.notes END,
      foodProbable=max(s.foodProbable,t.foodProbable,coalesce(p.food,0)),updatedAt=?
      FROM visits s,(SELECT count(*) n,avg(CASE WHEN longitude IS NOT NULL THEN latitude END) lat,
        avg(CASE WHEN latitude IS NOT NULL THEN longitude END) lon,max(foodDetected) food FROM photos WHERE visitId=?) p
      WHERE t.id=? AND s.id=?
      """, [now, .text(target)] + ids)
    // Keep the event and its export receipt together. Never mark an unrelated event as ours.
    try db.execute(
      """
      UPDATE visits AS t SET calendarEventId=s.calendarEventId,
        calendarEventTitle=coalesce(s.calendarEventTitle,t.calendarEventTitle),
        calendarEventLocation=coalesce(s.calendarEventLocation,t.calendarEventLocation),
        calendarEventIsAllDay=coalesce(s.calendarEventIsAllDay,t.calendarEventIsAllDay),
        exportedToCalendarId=s.exportedToCalendarId
      FROM visits s WHERE t.id=? AND s.id=? AND s.calendarEventId IS NOT NULL
        AND (t.calendarEventId IS NULL OR (t.calendarEventId=s.calendarEventId
          AND t.exportedToCalendarId IS NULL AND s.exportedToCalendarId IS NOT NULL))
      """, ids)
    // If both visits have different events, retain the second export for Remove Exported Events.
    // Use the same receipt as PalateCalendar.ExportIntent for a visit that disappeared during export.
    try db.execute(
      """
      INSERT OR IGNORE INTO app_metadata(key,value)
      SELECT 'calendar_export_intent:'||s.id, json_object(
        'visitID',s.id,'calendarID',s.exportedToCalendarId,'title',coalesce(s.calendarEventTitle,''),
        'startMs',s.startTime,'eventID',s.calendarEventId)
      FROM visits t JOIN visits s ON s.id=?2 WHERE t.id=?1
        AND s.exportedToCalendarId IS NOT NULL AND s.calendarEventId<>t.calendarEventId
      """, ids)
    try db.execute(
      "INSERT OR IGNORE INTO visit_suggested_restaurants SELECT ?,restaurantId,distance FROM visit_suggested_restaurants WHERE visitId=?",
      ids)
    try db.execute("UPDATE reservation_import_sources SET visitId=? WHERE visitId=?", ids)
    try db.execute("DELETE FROM visit_suggested_restaurants WHERE visitId=?", [.text(source)])
    try db.execute("DELETE FROM visits WHERE id=?", [.text(source)])
  }

  static func ignore(_ db: SQLiteConnection, visit: JournalVisit) throws {
    let center = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    try db.execute(
      "INSERT INTO ignored_locations VALUES(?,?,?,?,?,?)",
      [
        .text(UUID().uuidString), .real(visit.latitude), .real(visit.longitude), .integer(100),
        optional(visit.title), now,
      ])
    let candidates = try db.rows(
      "SELECT id,centerLat,centerLon FROM visits WHERE status='pending' AND centerLat BETWEEN ? AND ?",
      [.real(visit.latitude - 0.001), .real(visit.latitude + 0.001)])
    for row in candidates {
      guard let id = row.string("id"), let lat = row.double("centerLat"),
        let lon = row.double("centerLon"),
        center.distance(from: CLLocation(latitude: lat, longitude: lon)) <= 100
      else { continue }
      try status(db, id, "rejected")
    }
  }
}
