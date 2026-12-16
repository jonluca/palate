import Foundation

@main
struct ImportTests {
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let database = PalateDatabase(documentsURL: dir, resourcesURL: dir)
    try await providerReview(database)
    try await calendarImport(database)
  }

  private static func providerReview(_ database: PalateDatabase) async throws {
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    let located = ReservationFields.booking(
      provider: .resy, name: "North", sourceID: "one", venueID: "north", date: date,
      latitude: 51, longitude: -1)
    let missing = ReservationFields.booking(
      provider: .resy, name: "South", sourceID: "two", venueID: "south",
      date: date.addingTimeInterval(86_400))
    let batch = [located, missing]
    try await ReservationImport.saveReview(batch, provider: .resy, database: database)
    let approved = try await ReservationImport.apply(
      batch, provider: .resy, dismiss: false, database: database)
    precondition(approved == [located.id])
    let remaining = try await ReservationImport.savedReview(provider: .resy, database: database)
    precondition(remaining.map(\.id) == [missing.id], "An unresolved booking must stay in review")
    let dismissed = try await ReservationImport.apply(
      remaining, provider: .resy, dismiss: true, database: database)
    precondition(dismissed == [missing.id])
    let saved = try await ReservationImport.savedReview(provider: .resy, database: database)
    precondition(saved.isEmpty)
    let pending = try await database.read { db in
      try db.rows("SELECT key FROM app_metadata WHERE key GLOB 'reservation_review:resy:*'")
    }
    precondition(pending.isEmpty, "Completed bookings must leave saved review")
    print("Passed partial reservation approval, saved review and dismissal")
  }

  @MainActor
  private static func calendarImport(_ database: PalateDatabase) async throws {
    let calendar = PalateCalendar()
    let store = PalateStore(database: database)
    let manual = Date(timeIntervalSince1970: 1_690_000_000)
    try await database.write { db in
      try db.script(
        """
        INSERT INTO michelin_restaurants(id,name,latitude,longitude) VALUES
          ('east','Cafe',51,1),('west','Cafe',51,-1);
        """)
      let place = JournalPlace(try db.rows("SELECT * FROM michelin_restaurants WHERE id='east'")[0])
      try JournalWrite.manual(db, place: place, date: manual, notes: "")
    }
    func candidate(_ id: String, days: Int, location: String? = nil) -> CalendarCandidate {
      let start = manual.timeIntervalSince1970 * 1000 + Double(days) * 86_400_000
      return CalendarCandidate(
        event: .init(
          id: id, title: "Cafe", notes: nil, location: location, startDateMs: start,
          endDateMs: start + 3_600_000, isAllDay: false, calendarTitle: nil),
        restaurants: ["east", "west"].map {
          .init(id: $0, name: "Cafe", location: $0, address: "", award: "", cuisine: "")
        })
    }
    let batch = [
      candidate("selected", days: 3), candidate("default", days: 6), candidate("stale", days: 9),
    ]
    let imported = try await calendar.accept(
      batch, selections: ["selected": "west", "stale": "removed"], store: store)
    precondition(imported == 3)
    let places = try await database.read { db in
      try db.rows(
        """
        SELECT restaurantId FROM visits WHERE calendarEventId IN ('selected','default','stale')
        ORDER BY startTime
        """
      ).compactMap { $0.string("restaurantId") }
    }
    precondition(
      places == ["west", "east", "east"], "Bulk import must preserve individual selections")
    print("Passed bulk calendar import with same-name restaurant choices")

    let event = candidate("manual", days: 0)
    let duplicate = try await calendar.accept([event], selections: [:], store: store)
    precondition(duplicate == 0, "A confirmed manual visit must not be imported twice")
    try await database.write { db in
      try db.execute(
        """
        INSERT INTO visit_suggested_restaurants(visitId,restaurantId,distance)
        SELECT id,'west',100 FROM visits WHERE id LIKE 'manual-%'
        """)
    }
    let west = candidate("other", days: 0, location: "west")
    let east = candidate("existing", days: 0, location: "east")
    let choices = try await database.read { db in
      try [west, east, event].map { candidate in
        try PalateCalendar.matchingRestaurants(
          db, event: candidate.event, restaurants: candidate.restaurants)
      }
    }
    precondition(choices.map { $0.map(\.id) } == [["west"], [], []])
    let other = try await calendar.accept(
      [.init(event: west.event, restaurants: choices[0])], selections: [:], store: store)
    precondition(other == 1, "A rejected suggestion must not count as a confirmed restaurant")
    print("Passed calendar deduplication for confirmed visits and discarded suggestions")

    // Replace only this fixture connection's read-only guide with known award history.
    try await database.read { db in
      try db.script(
        """
        DETACH DATABASE catalog;
        ATTACH DATABASE ':memory:' AS catalog;
        CREATE TABLE catalog.restaurant_awards(restaurant_id INTEGER,year INTEGER,distinction TEXT,green_star INTEGER);
        INSERT INTO catalog.restaurant_awards VALUES (901234567,2023,'1 Star',1),(901234567,2024,'2 Stars',0);
        INSERT INTO michelin_restaurants(id,name,latitude,longitude,award)
        VALUES ('michelin-901234567','Past',51,1,'2 Stars');
        """)
    }
    let past = CalendarCandidate(
      event: candidate("historical", days: 12).event,
      restaurants: [.init(id: "michelin-901234567", name: "Past", location: "", address: "", award: "", cuisine: "")])
    let count = try await calendar.accept([past], selections: [:], store: store)
    let recorded = try await database.read { db in
      try db.rows("SELECT awardAtVisit FROM visits WHERE calendarEventId='historical'").first
    }
    precondition(count == 1 && recorded?.string("awardAtVisit") == "1 Star, Green Star")
    print("Passed calendar visit with a historical Michelin award")
  }
}
