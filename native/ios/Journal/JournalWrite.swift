import Foundation

enum JournalWrite {
  static var now: SQLValue { .integer(Int64(Date().timeIntervalSince1970 * 1_000)) }
  static func optional(_ value: String) -> SQLValue { value.isEmpty ? .null : .text(value) }

  static func saveNotes(_ db: SQLiteConnection, visitID: String, original: String, value: String) throws {
    try db.execute(
      "UPDATE visits SET notes=?,updatedAt=? WHERE id=? AND coalesce(notes,'')=?",
      [optional(value), now, .text(visitID), .text(original)])
    guard db.changes == 1 else {
      throw StorageError("This visit changed or was removed. Copy your draft before reloading the visit.")
    }
  }

  // Ordinary confirmations keep any details the user has edited.
  static func register(_ db: SQLiteConnection, _ place: JournalPlace, editing: Bool = false) throws {
    let action = editing ? """
      UPDATE SET name=excluded.name,latitude=excluded.latitude,longitude=excluded.longitude,
        address=excluded.address,cuisine=excluded.cuisine,phone=excluded.phone,website=excluded.website,
        priceLevel=excluded.priceLevel,notes=excluded.notes
      """ : "NOTHING"
    func trimmed(_ value: String) -> String {
      editing ? value.trimmingCharacters(in: .whitespacesAndNewlines) : value
    }
    try db.execute(
      """
      INSERT INTO restaurants(id,name,latitude,longitude,address,cuisine,phone,website,priceLevel,notes)
      VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO \(action)
      """,
      [
        .text(place.id), .text(trimmed(place.name)), .real(place.latitude), .real(place.longitude),
        optional(trimmed(place.address)), optional(trimmed(place.cuisine)), optional(trimmed(place.phone)),
        optional(trimmed(place.website)), place.price.map { .integer(Int64($0)) } ?? .null,
        optional(trimmed(place.notes)),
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
    let row = try db.first(
      """
      SELECT distinction,green_star FROM catalog.restaurant_awards WHERE restaurant_id=?1
      ORDER BY (year<=?2) DESC, CASE WHEN year<=?2 THEN -year ELSE year END LIMIT 1
      """, [.integer(id), year]
    )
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
    try requireChange(db)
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

  static func reject(_ db: SQLiteConnection, id: String) throws {
    try db.execute(
      "UPDATE visits SET status='rejected',updatedAt=? WHERE id=? AND status='pending'",
      [now, .text(id)])
    try requireChange(db)
  }

  static func reset(_ db: SQLiteConnection, visit: JournalVisit) throws {
    try db.execute(
      "UPDATE visits SET status='pending',updatedAt=? WHERE id=? AND status=?",
      [now, .text(visit.id), .text(visit.status.rawValue)])
    try requireChange(db)
  }

  private static func requireChange(_ db: SQLiteConnection) throws {
    guard db.changes == 1 else { throw StorageError("This visit has already been reviewed or removed.") }
  }

  static func merge(_ db: SQLiteConnection, target: String, source: String) throws {
    let ids: [SQLValue] = [.text(target), .text(source)]
    guard try db.first("SELECT count(*) n FROM visits WHERE id IN (?,?)", ids)?.int("n") == 2 else {
      throw StorageError("One of the selected visits is no longer available.")
    }
    try db.execute("UPDATE photos SET visitId=? WHERE visitId=?", ids)
    try db.execute(
      """
      UPDATE visits AS t SET startTime=min(t.startTime,s.startTime),endTime=max(t.endTime,s.endTime),
      centerLat=coalesce(p.lat,t.centerLat),centerLon=coalesce(p.lon,t.centerLon),photoCount=p.n,
      awardAtVisit=CASE WHEN t.restaurantId=s.restaurantId AND coalesce(trim(t.awardAtVisit),'')=''
                        THEN s.awardAtVisit ELSE t.awardAtVisit END,
      notes=CASE WHEN coalesce(s.notes,'')='' OR t.notes=s.notes THEN t.notes
                 WHEN coalesce(t.notes,'')='' THEN s.notes ELSE t.notes||char(10,10)||s.notes END,
      foodProbable=max(s.foodProbable,t.foodProbable,coalesce(p.food,0)),updatedAt=?
      FROM visits s,(SELECT count(*) n,avg(CASE WHEN longitude IS NOT NULL THEN latitude END) lat,
        CASE WHEN max(longitude)-min(longitude)>180 THEN
          atan2(avg(sin(radians(longitude))) FILTER (WHERE latitude IS NOT NULL),
                avg(cos(radians(longitude))) FILTER (WHERE latitude IS NOT NULL))*180/pi()
          ELSE avg(CASE WHEN latitude IS NOT NULL THEN longitude END) END lon,
        max(foodDetected) food FROM photos WHERE visitId=?) p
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
    try db.execute(
      """
      INSERT INTO ignored_locations(id,latitude,longitude,radius,name,createdAt)
      SELECT ?,centerLat,centerLon,100,?,? FROM visits
      WHERE id=? AND status='pending' AND centerLat=? AND centerLon=?
      """,
      [
        .text(UUID().uuidString), optional(visit.title), now,
        .text(visit.id), .real(visit.latitude), .real(visit.longitude),
      ])
    try requireChange(db)
    try db.execute(
      """
      UPDATE visits SET status='rejected',updatedAt=?1
      WHERE status='pending' AND centerLat BETWEEN ?2-0.001 AND ?2+0.001
        AND palate_distance(?2,?3,centerLat,centerLon)<=100
      """, [now, .real(visit.latitude), .real(visit.longitude)])
  }
}
