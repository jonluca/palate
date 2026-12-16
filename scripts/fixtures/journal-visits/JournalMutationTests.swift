import Foundation

enum JournalMutationTests {
  static func run(_ db: SQLiteConnection) throws {
    try db.script(
      """
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,address,cuisine)
      VALUES ('guide','Unique Bistro',40,-74,'1 Main St','French');
      INSERT INTO visits(id,status,startTime,endTime,centerLat,centerLon,calendarEventTitle,notes)
      VALUES ('review','pending',1700000000000,1700003600000,40,-74,'Unique Bistro','Dinner');
      INSERT INTO visit_suggested_restaurants VALUES ('review','guide',10);
      """)
    let matches = try JournalReviewManifest.load(db).exact.filter { $0.id == "review" }
    precondition(matches.count == 1)
    try JournalReviewManifest.approve(db, records: matches)
    let saved = try JournalRead.place(db, id: "guide")!
    precondition(saved.address == "1 Main St" && saved.cuisine == "French")

    try db.execute("UPDATE restaurants SET address=NULL, cuisine='Edited' WHERE id='guide'")
    let date = Date(timeIntervalSince1970: 1_700_001_000)
    try JournalWrite.manual(db, place: saved, date: date, notes: "Dessert")
    let edited = try JournalRead.place(db, id: "guide")!
    precondition(edited.address.isEmpty && edited.cuisine == "Edited")
    let source = try db.rows("SELECT id FROM visits WHERE id LIKE 'manual-%'").first!.string("id")!
    try db.execute(
      "UPDATE visits SET calendarEventId='event',exportedToCalendarId='calendar' WHERE id=?",
      [.text(source)])
    try db.transaction { try JournalWrite.merge(db, target: "review", source: source) }
    let merged = try db.rows("SELECT * FROM visits WHERE id='review'").first!
    precondition(merged.string("notes") == "Dinner\n\nDessert")
    precondition(merged.string("calendarEventId") == "event")
    precondition(merged.string("calendarEventTitle") == "Unique Bistro")
    precondition(merged.string("exportedToCalendarId") == "calendar")
    try db.execute(
      """
      INSERT INTO visits(id,startTime,endTime,centerLat,centerLon,notes,calendarEventId,exportedToCalendarId)
      SELECT 'second',startTime,endTime,centerLat,centerLon,notes,'other','calendar' FROM visits WHERE id='review'
      """)
    try db.transaction { try JournalWrite.merge(db, target: "review", source: "second") }
    let final = try db.rows("SELECT * FROM visits WHERE id='review'").first!
    precondition(final.string("calendarEventId") == "event" && final.string("notes") == merged.string("notes"))
    let receipt = try db.rows(
      "SELECT json_extract(value,'$.eventID') event FROM app_metadata WHERE key='calendar_export_intent:second'")
    precondition(receipt.first?.string("event") == "other")

    var place = JournalPlace(try db.rows("SELECT 'maps' id,'Cafe' name,40 latitude,-74 longitude").first!)
    place.phone = "+1 555 0100"
    place.website = "https://example.org"
    place.price = 2
    try JournalWrite.manual(db, place: place, date: date, notes: "")
    let manual = try JournalRead.place(db, id: place.id)!
    precondition(manual.phone == place.phone && manual.website == place.website && manual.price == 2)
    try checkDates(db)
    print("Passed restaurant details, saved edits and merged visit records")
  }

  private static func checkDates(_ db: SQLiteConnection) throws {
    let calendar = JournalTimeZone.calendar(latitude: 40.7128, longitude: -74.0060)
    let now = Date(timeIntervalSince1970: 1_704_067_200) // Jan 1 UTC, Dec 31 in New York.
    func custom(_ input: String) -> Date? {
      JournalTimeZone.visitDate(daysAgo: nil, input: input, calendar: calendar, now: now, deviceZone: .gmt)
    }
    precondition(custom("2023-12-31") == calendar.startOfDay(for: now))
    precondition(custom(" 12/31/2023 ") == custom("2023-12-31"))
    precondition(custom("") == nil && custom("2023-12-") == nil)
    precondition(custom("2023-02-29") == nil && custom("2024-01-01") == nil)
    let yesterday = JournalTimeZone.visitDate(daysAgo: 1, input: "", calendar: calendar, now: now)!
    precondition(calendar.isDate(yesterday, inSameDayAs: custom("2023-12-30")!))
    let japan = JournalTimeZone.calendar(latitude: 35.6762, longitude: 139.6503)
    let newYear = JournalTimeZone.visitDate(
      daysAgo: nil, input: "2024-01-01", calendar: japan, now: now, deviceZone: .gmt)
    precondition(newYear == now)

    try db.script(
      """
      ATTACH DATABASE ':memory:' AS catalog;
      CREATE TABLE catalog.restaurant_awards(restaurant_id INTEGER, year INTEGER, distinction TEXT, green_star INTEGER);
      INSERT INTO catalog.restaurant_awards VALUES (1,2023,'1 Star',0),(1,2024,'2 Stars',1);
      """)
    let ny = try JournalWrite.award(
      db, restaurantID: "michelin-1", date: now, latitude: 40.7128, longitude: -74.0060)
    let tokyo = try JournalWrite.award(
      db, restaurantID: "michelin-1", date: now, latitude: 35.6762, longitude: 139.6503)
    precondition(ny == .text("1 Star") && tokyo == .text("2 Stars, Green Star"))
    try db.execute("UPDATE visits SET status='pending',awardAtVisit='3 Stars' WHERE id='review'")
    let saved = try JournalRead.place(db, id: "guide")!
    try JournalWrite.confirm(db, visitID: "review", date: now, place: saved)
    let restored = try JournalVisitDetails.load(db, id: "review")
    precondition(restored?.award == "3 Stars")
    print("Passed invalid custom dates, venue-local dates, award year and re-confirmation")
  }
}
