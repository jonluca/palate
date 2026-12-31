import Foundation

@main
struct ImportTests {
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let database = PalateDatabase(documentsURL: dir, resourcesURL: dir)
    try checkPreferences()
    checkNavigation()
    try checkPages()
    try await providerReview(database)
    try await checkReservationMatching(database)
    try await checkGrouping(database)
    try await checkSpatialBounds(database)
    try await checkGuideReader(database)
    try await calendarTitleProgress()
    try await calendarImport(database)
    try await checkExports(database)
    try await checkExportReceipts(database)
    try await GuideTests.run(database, directory: dir)
  }

  private static func checkPreferences() throws {
    let source = """
      {"state":{"reviewRestaurantMatchesFilter":"on","reviewMatchesFilter":true,
       "hasCompletedOnboarding":true,"selectedCalendarIds":[],"hideUndoBar":"obsolete","fastAnimations":true}}
      """
    let snapshot = try JSONDecoder().decode(PalateDatabase.ExpoSnapshot.self, from: Data(source.utf8))
    let suite = UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    defaults.set(false, forKey: "fastAnimations")
    snapshot.save(to: defaults, preserving: ["fastAnimations"])
    precondition(defaults.string(forKey: "reviewRestaurantMatchesFilter") == "on")
    precondition(defaults.bool(forKey: "hasCompletedOnboarding") && !defaults.bool(forKey: "fastAnimations"))
    precondition(defaults.stringArray(forKey: "selectedCalendarIds") == [] && defaults.object(forKey: "hideUndoBar") == nil)
    print("Passed mixed-version preference recovery and native overrides")
  }

  @MainActor private static func checkNavigation() {
    let navigation = PalateNavigation()
    func open(_ route: String) { navigation.open(URL(string: route)!) }
    open("palate://visit/a/b?photo=3")
    precondition(navigation.path == [.visit("a/b", photo: 3)])
    open("palate://stats")
    for invalid in ["palate://visit", "palate://unknown", "https://restaurants-map"] { open(invalid) }
    precondition(navigation.tab == .stats && navigation.path == [.visit("a/b", photo: 3)])
    open("com.jonluca.photo-restaurant-matcher:///restaurant/abc")
    precondition(navigation.tab == .restaurants && navigation.path == [.restaurant("abc")])
    for provider in ReservationProvider.allCases {
      open("palate://" + provider.source + "-import")
      precondition(navigation.path == [.provider(provider)])
    }
    open("palate://")
    precondition(navigation.path.isEmpty)
    print("Passed deep links, photo selection, import destinations and invalid URLs")
  }

  private static func checkExportReceipts(_ database: PalateDatabase) async throws {
    try await database.write { db in
      try db.script(
        """
        INSERT INTO visits(id,startTime,endTime,centerLat,centerLon,calendarEventId,exportedToCalendarId)
          VALUES ('early',1000,2000,0,0,NULL,NULL),('later',2501,3000,0,0,'export','calendar');
        INSERT INTO app_metadata VALUES
          ('calendar_export_intent:duplicate',json_object('eventID','export')),
          ('calendar_export_intent:removed',json_object('eventID','other'));
        """)
      try JournalWrite.merge(db, target: "early", source: "later")
      let requests = try PalateCalendar.exportedEvents(db)
      precondition(requests.sorted() == ["export", "other"])
    }
    print("Passed exported event lookup after a merge, excluding imported events")
  }

  private static func checkGrouping(_ database: PalateDatabase) async throws {
    try await database.write { db in
      try db.script(
        """
        INSERT INTO michelin_restaurants(id,name,latitude,longitude,datasetVersion)
        SELECT 'date-line','Dinner',0,-179.9999,value FROM app_metadata WHERE key='michelin_dataset_version';
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<1001)
        INSERT INTO photos(id,uri,creationTime,latitude,longitude)
        SELECT 'batch-'||i,'file',1000.5+i,0,CASE WHEN i%2=0 THEN 179.9999 ELSE -179.9999 END FROM n;
        INSERT INTO photos(id,uri,creationTime,latitude,longitude) VALUES ('excluded','file',1,0,179.9999);
        INSERT INTO manually_unlinked_photos VALUES('excluded');
        """)
    }
    let count = try await PhotoVisitGrouper.run(database: database)
    let again = try await PhotoVisitGrouper.run(database: database)
    precondition(count == 1 && again == 0)
    for refresh in [false, true] {
      if refresh { _ = try await database.recomputeSuggestions() }
      let group = try await database.read { db in
        try db.first("SELECT * FROM visits WHERE suggestedRestaurantId='date-line'")
      }
      precondition(group?.int("photoCount") == 1002 && group?.double("startTime") == 1000.5)
      precondition(abs(group!.double("centerLon")!) > 179.999)
    }
    print("Passed multi-page photo grouping, manual exclusions and date-line suggestions")
  }

  private static func checkSpatialBounds(_ database: PalateDatabase) async throws {
    try await database.write { db in
      // Exercise an upgraded journal with its original index and a tied page boundary.
      try db.script("""
        DROP INDEX idx_photos_unvisited_with_location;
        CREATE INDEX idx_photos_unvisited_with_location ON photos(creationTime)
          WHERE visitId IS NULL AND latitude IS NOT NULL AND longitude IS NOT NULL;
        WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<1000)
        INSERT INTO photos(id,uri,creationTime,latitude,longitude)
          SELECT 'north-'||i,'file',20000000,84,10 FROM n;
        INSERT INTO photos(id,uri,creationTime,latitude,longitude)
          VALUES ('south','file',40000000,-84,-10);
        INSERT INTO ignored_locations(id,latitude,longitude,radius,createdAt)
          VALUES ('wide',84.003,10,340,0),('narrow',-84.003,-10,100,0);
        WITH points(id,lon) AS (VALUES ('near',-9.99145),('far',-9.9829),('outside',-9.9827))
        INSERT INTO michelin_restaurants(id,name,latitude,longitude,datasetVersion)
          SELECT id,id,-84,lon,value FROM points,app_metadata WHERE key='michelin_dataset_version';
        """)
    }
    let grouped = try await PhotoVisitGrouper.run(database: database)
    precondition(grouped == 2)
    for refresh in [false, true] {
      if refresh { _ = try await database.recomputeSuggestions() }
      try await database.read { db in
        let north = try db.first("SELECT status,photoCount FROM visits WHERE centerLat=84")
        precondition(north?.string("status") == "rejected" && north?.int("photoCount") == 1001)
        let south = try db.first("SELECT status,suggestedRestaurantId FROM visits WHERE centerLat=-84")
        precondition(south?.string("status") == "pending" && south?.string("suggestedRestaurantId") == "near")
        let suggestions = try db.rows("""
          SELECT s.restaurantId FROM visit_suggested_restaurants s JOIN visits v ON v.id=s.visitId
          WHERE v.centerLat=-84 ORDER BY s.distance
          """).compactMap { $0.string("restaurantId") }
        precondition(suggestions == ["near", "far"])
      }
    }
    print("Passed tied photo pages, variable ignore radii and high-latitude restaurant cutoffs")
  }

  private static func checkGuideReader(_ database: PalateDatabase) async throws {
    let reader = ReservationGuideReader()
    let url = await database.databaseURL!
    let name = "寿司試験店"
    func lookup() async throws -> String? {
      try await reader.read(["=" + name], from: database, url: url) { _, matches in
        matches["=" + name]?.id
      }
    }
    try await database.write { db in
      try db.execute("UPDATE michelin_restaurants SET name=? WHERE id='date-line'", [.text(name)])
    }
    for _ in 0..<2 {
      let found = try await lookup()
      precondition(found == "date-line")
    }
    try await database.write { db in
      try db.execute(
        """
        INSERT INTO michelin_restaurants(id,name,latitude,longitude,datasetVersion)
        SELECT 'namesake',name,10,20,datasetVersion FROM michelin_restaurants WHERE id='date-line'
        """)
    }
    let ambiguous = try await lookup()
    precondition(ambiguous == nil)
    try await database.write { try $0.execute("DELETE FROM michelin_restaurants WHERE id='namesake'") }
    let restored = try await lookup()
    precondition(restored == "date-line")
    print("Passed cold and warm reservation lookup, ambiguous names and guide changes")
  }

  private static func checkExports(_ database: PalateDatabase) async throws {
    try await database.write { db in
      try db.script(
        """
        UPDATE restaurants SET name='A, "Café"' WHERE id='east';
        UPDATE visits SET updatedAt=1700000000123,photoCount=99 WHERE calendarEventId='default';
        INSERT INTO visits(id,status,startTime,endTime,centerLat,centerLon) VALUES ('skip','pending',0,1,0,0);
        INSERT INTO photos(id,uri,creationTime,visitId,foodDetected,foodLabels)
        SELECT 'photo','file',1,id,1,'[{"label":"meal","confidence":0.95}]' FROM visits WHERE calendarEventId='default';
        """)
    }
    let csv = try await database.export(format: .csv)
    let text = try String(contentsOf: csv, encoding: .utf8)
    precondition(text.contains(#""A, ""Café""""#) && !text.contains("skip"))
    struct Export: Decodable {
      struct Visit: Decodable {
        struct Photo: Decodable { let foodDetected: Bool? }
        let status: JournalVisit.Status
        let photoCount: Int
        let updatedAt: String?
        let photos: [Photo]
      }
      let stats: [String: Int]
      let visits: [Visit]
    }
    for photos in [true, false] {
      let url = try await database.export(format: .json, includePhotos: photos)
      let export = try JSONDecoder().decode(Export.self, from: Data(contentsOf: url))
      precondition(export.stats["totalVisits"] == export.visits.count && export.stats["totalPhotos"] == 1)
      precondition(export.visits.allSatisfy { $0.status == .confirmed })
      let visit = export.visits.first { $0.photoCount == 1 }
      precondition(visit?.updatedAt == "2023-11-14T22:13:20.123Z")
      precondition(visit?.photos.count == (photos ? 1 : 0))
      if photos { precondition(visit?.photos.first?.foodDetected == true) }
    }
    print("Passed CSV quoting, confirmed exports, exact photo counts and optional JSON records")
  }

  private static func checkPages() throws {
    let card = """
      <div class="AccountReservationCard">
        <h2 class="ReservationSummary__title">Café &amp; Bistro</h2>
        <span class="ReservationSummary__time-slot">Sun, Nov 3, 2024 1:30 AM</span>
        <div>2 guests</div>
      </div>
      """
    let html = Data("<div class='AccountReservations__past'>\(card)\(card)</div>".utf8)
    let page = try ResyReservations.page(html: html, skipping: 1)
    precondition(page.count == 2 && page.bookings.count == 1 && !page.loading)
    let row = page.bookings[0]
    precondition(row.partySize == 2 && row.restaurantName == "Café & Bistro")
    let zone = TimeZone(identifier: "America/New_York")!
    let repeated = ReservationFields.instant(row.localStart!, in: zone)
    precondition(repeated == Date(timeIntervalSince1970: 1_730_611_800))
    precondition(ReservationFields.instant("2024-03-10T02:30:00", in: zone) == nil)
    print("Passed provider page parsing, pagination and local daylight-saving transitions")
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
      batch, provider: .resy, action: .approved, database: database)
    precondition(approved == [located.id])
    let remaining = try await ReservationImport.savedReview(provider: .resy, database: database)
    precondition(remaining.map(\.id) == [missing.id], "An unresolved booking must stay in review")
    let dismissed = try await ReservationImport.apply(
      remaining, provider: .resy, action: .dismissed, database: database)
    precondition(dismissed == [missing.id])
    let saved = try await ReservationImport.savedReview(provider: .resy, database: database)
    precondition(saved.isEmpty)
    let pending = try await database.read { db in
      try db.rows("SELECT key FROM app_metadata WHERE key GLOB 'reservation_review:resy:*'")
    }
    precondition(pending.isEmpty, "Completed bookings must leave saved review")
    let stale = try await ReservationImport.apply(
      [located], provider: .resy, action: .dismissed, database: database)
    let action = try await database.read { db in
      try db.first(
        "SELECT action FROM reservation_import_review_exclusions WHERE fingerprint=?",
        [.text(located.fingerprint)])?.string("action")
    }
    precondition(stale == [located.id] && action == "approved")
    print("Passed partial reservation approval, saved review and dismissal")
  }

  private static func checkReservationMatching(_ database: PalateDatabase) async throws {
    try await database.write { db in
      try db.script(
        """
        WITH venues(id,name,lat,lon) AS (VALUES
          ('fixture-near','Rosa Metropolis Arcadia',0,179.9998),
          ('fixture-exact','Rosa Metropolis',0,-179.994),
          ('fixture-polar','寿司試験店',89.998,180))
        INSERT INTO michelin_restaurants(id,name,latitude,longitude,datasetVersion)
        SELECT id,name,lat,lon,value FROM venues,app_metadata WHERE key='michelin_dataset_version';
        """)
    }
    let date = Date(timeIntervalSince1970: 1_500_000_000)
    func booking(_ day: Int, _ name: String, polar: Bool = false) -> ProviderBooking {
      ReservationFields.booking(
        provider: .tock, name: name, sourceID: "test-\(day)", venueID: name,
        date: date.addingTimeInterval(Double(day) * 86_400),
        latitude: polar ? 89.998 : 0, longitude: polar ? 0 : 179.9999)
    }
    var first = booking(0, "Rosa Metropolis")
    first.endTime = first.startTime + 4 * 86_400_000
    let second = booking(3, "Rosa Metropolis")
    let guide = ReservationGuideReader()
    let review = try await ReservationHistory.review(
      [first, second, booking(5, "寿司試験店", polar: true), booking(6, "Rosa")],
      in: database, guide: guide)
    let matches = review.rows.map { $0.match?.id ?? "-" }
    precondition(
      matches == ["fixture-near", "fixture-polar", "fixture-exact", "fixture-exact"],
      "Unexpected matches: \(matches)")
    // The first approval extends the searchable interval for the second booking.
    let processed = try await ReservationImport.apply(
      [first, second], provider: .tock, action: .approved, database: database)
    precondition(processed == [first.id, second.id])
    let after = try await ReservationHistory.review(
      [second, booking(7, "Rosa Metropolis")], in: database, guide: guide)
    precondition(after.confirmed == 1 && after.rows.count == 1)
    try await database.write { db in
      let links = try db.rows("SELECT sourceEventId FROM reservation_import_sources WHERE source='tock'")
      precondition(links.map { $0.string("sourceEventId") } == ["tock:test-0"])
      try db.script(
        """
        DELETE FROM visits WHERE calendarEventId='tock:test-0';
        DELETE FROM reservation_import_review_exclusions WHERE source='tock';
        DELETE FROM michelin_restaurants WHERE id LIKE 'fixture-%';
        """)
    }
    print("Passed long reservation overlaps, repeated names, fuzzy fallback and geographic boundaries")
  }

  @MainActor
  private static func calendarTitleProgress() async throws {
    let events = (0..<2_050).map { index in
      let start = Double(index) * 86_400_000
      return CalendarMatchingEvent(
        id: String(index), title: "Dinner at Place \(index % 1_025)", notes: nil, location: nil,
        startDateMs: start, endDateMs: start + 3_600_000, isAllDay: false, calendarTitle: nil)
    }
    var counts: [Int] = []
    let titles = Set(events.map { Data($0.title.utf8) })
    let names = try await PalateCalendar.titleNames(titles) { step in
      guard case .checkingTitles(let done, let total) = step else { preconditionFailure() }
      precondition(total == 1_025 && done > (counts.last ?? -1) && done <= total)
      counts.append(done)
    }
    precondition(counts.first == 0 && counts.last == 1_025 && (3...9).contains(counts.count))
    let candidates = try PalateCalendar.deduplicate(events.reversed(), names: names)
    precondition(candidates.map(\.event) == events)
    for (index, candidate) in candidates.enumerated() {
      precondition(candidate.name == "place \(index % 1_025)")
    }
    let relevant = PalateCalendar.relevantTitles(names, guide: ["place 1": ["id"]])
    precondition(relevant == [Data(events[1].title.utf8)])
    let cancelled = Task { try await PalateCalendar.titleNames(titles) { _ in } }
    cancelled.cancel()
    do {
      _ = try await cancelled.value
      preconditionFailure("A cancelled calendar refresh must not publish matches")
    } catch is CancellationError {}
    print("Passed ordered calendar titles, bounded progress and cancellation")
  }

  @MainActor
  private static func calendarImport(_ database: PalateDatabase) async throws {
    let calendar = PalateCalendar()
    let store = PalateStore(database: database)
    let empty = try await calendar.candidates(store: store) { _ in
      preconditionFailure("An empty calendar selection should skip reading the guide and events")
    }
    precondition(empty.isEmpty)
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
    func candidate(_ id: String, days: Int, location: String? = nil, title: String = "Cafe") -> CalendarCandidate {
      let start = manual.timeIntervalSince1970 * 1000 + Double(days) * 86_400_000
      return CalendarCandidate(
        event: .init(
          id: id, title: title, notes: nil, location: location, startDateMs: start,
          endDateMs: start + 3_600_000, isAllDay: false, calendarTitle: nil),
        restaurants: ["east", "west"].map {
          .init(id: $0, name: "Cafe", location: $0, address: "", award: "", cuisine: "")
        })
    }
    func matches(_ item: CalendarCandidate) async throws -> [CalendarCandidate.Restaurant] {
      try await database.read { db in
        try PalateCalendar.matchingRestaurants(
          db, event: item.event, restaurants: item.restaurants,
          span: ReservationImport.longestVisit(db, pending: true))
      }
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
    let names = [Data(event.event.title.utf8): CalendarMatchName(eventTitle: event.event.title)]
    let duplicates = try PalateCalendar.deduplicate([
      event.event, candidate("better", days: 0, location: "east").event, batch[0].event,
    ], names: names)
    let tied = [candidate("b", days: 0).event, candidate("a", days: 0).event]
    for order in [tied, Array(tied.reversed())] {
      let result = try PalateCalendar.deduplicate(order, names: names)
      precondition(result.map(\.event.id) == ["a"])
    }
    precondition(duplicates.map { $0.0.id } == ["better", "selected"])
    let revision = store.revision
    let duplicate = try await calendar.accept([event], selections: [:], store: store)
    precondition(duplicate == 0 && store.revision == revision, "A confirmed manual visit must not be imported twice")
    try await database.write { db in
      try db.execute(
        """
        INSERT INTO visit_suggested_restaurants(visitId,restaurantId,distance)
        SELECT id,'west',100 FROM visits WHERE id LIKE 'manual-%'
        """)
    }
    let west = candidate("other", days: 0, location: "west")
    let east = candidate("existing", days: 0, location: "east")
    let choices = try await [matches(west), matches(east), matches(event)]
    precondition(choices.map { $0.map(\.id) } == [["west"], [], []])
    let other = try await calendar.accept(
      [.init(event: west.event, restaurants: choices[0])], selections: [:], store: store)
    precondition(other == 1, "A rejected suggestion must not count as a confirmed restaurant")
    print("Passed calendar deduplication for confirmed visits and discarded suggestions")

    let booked = candidate("booked", days: 15, location: "east", title: "Dinner at Cafe")
    let ambiguous = candidate("ambiguous", days: 15)
    let before = try await matches(ambiguous)
    precondition(before.count == 2)
    let booking = ReservationFields.booking(
      provider: .resy, name: "Café", sourceID: "dinner", venueID: "cafe",
      date: Date(timeIntervalSince1970: booked.event.startDateMs / 1000), latitude: 51, longitude: 1.0001)
    let approved = try await ReservationImport.apply(
      [booking], provider: .resy, action: .approved, database: database)
    precondition(approved == [booking.id])
    let bookedMatches = try await matches(booked)
    let distant = try await matches(candidate("distant", days: 15, location: "west"))
    precondition(bookedMatches.isEmpty && distant.map(\.id) == ["west"])
    let stale = CalendarCandidate(event: ambiguous.event, restaurants: before)
    let skipped = try await calendar.accept([booked, stale], selections: [stale.id: "west"], store: store)
    precondition(skipped == 0, "A saved reservation must not be reimported under another ID or namesake")

    let suggested = candidate("suggested", days: 18, location: "east")
    try await database.write { db in
      try db.execute(
        """
        INSERT INTO visits(id,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon)
        VALUES ('unassigned','east','confirmed',?,?,51,1)
        """, [.real(suggested.event.startDateMs), .real(suggested.event.endDateMs)])
    }
    let suggestedMatches = try await matches(suggested)
    let blocked = try await calendar.accept([suggested], selections: [:], store: store)
    precondition(suggestedMatches.isEmpty && blocked == 0, "A direct suggestion can identify an unassigned visit")
    let later = candidate("return", days: 21, location: "east")
    let copy = candidate("copy", days: 21, location: "east")
    let added = try await calendar.accept([later, copy, later], selections: [:], store: store)
    precondition(added == 1, "A later visit should import exactly once across duplicate calendar events")
    let moved = candidate(later.id, days: 30, location: "west")
    let replayed = try await calendar.accept([moved], selections: [moved.id: "west"], store: store)
    precondition(replayed == 0, "A moved event must stay linked even if its venue and time change")
    print("Passed calendar deduplication across providers, direct suggestions, stale choices and bulk imports")

    let linked = candidate("calendar-copy", days: 24, location: "east")
    try await database.write { db in
      try db.execute(
        """
        INSERT INTO visits(id,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon)
        VALUES ('photos','east','pending',?,?,51,1)
        """, [.real(linked.event.startDateMs), .real(linked.event.endDateMs)])
    }
    let unlinked = try await matches(linked)
    precondition(unlinked.first?.id == "east", "A pending photo suggestion alone is not a reservation")
    try await database.write { db in
      try db.execute(
        """
        UPDATE visits SET calendarEventId='original',calendarEventTitle='Dinner at Café',
          startTime=startTime-172800000 WHERE id='photos'
        """)
    }
    let linkedMatches = try await matches(linked)
    let linkedCount = try await calendar.accept([linked], selections: [:], store: store)
    precondition(linkedMatches.isEmpty && linkedCount == 0, "A linked reservation still counts after a long merge")
    print("Passed calendar deduplication for overlapping linked events and unrelated pending photos")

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
      try db.first("SELECT awardAtVisit FROM visits WHERE calendarEventId='historical'")
    }
    precondition(count == 1 && recorded?.string("awardAtVisit") == "1 Star, Green Star")
    print("Passed calendar visit with a historical Michelin award")
  }
}
