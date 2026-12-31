import Foundation

enum JournalPagingTests {
  @MainActor static func run(_ db: SQLiteConnection) throws {
    let pages = JournalPageWindow<String>()
    let first = pages.request(filter: "all", revision: 0)
    let initial = pages.begin(first)!
    pages.succeed(first)
    precondition(first.count == 64 && pages.begin(first) == nil)
    // Checking the healthy list must not observe the next request and force a redraw.
    var requestReads = 0
    func currentRequest() -> JournalPageWindow<String>.Request {
      requestReads += 1
      return pages.request(filter: "all", revision: 0)
    }
    precondition(!pages.hasFailed(currentRequest()) && requestReads == 0)
    pages.advance(near: 55, loadedCount: 64, request: first)
    precondition(pages.request(filter: "all", revision: 0) == first)
    pages.advance(near: 56, loadedCount: 64, request: first)
    let second = pages.request(filter: "all", revision: 0)
    precondition(second.count == 128 && pages.isAppend(second))
    let stale = pages.begin(second)!
    precondition(!pages.accepts(initial))
    pages.fail(second)
    precondition(pages.displayed == first && pages.failed == second)
    precondition(pages.hasFailed(currentRequest()) && !pages.hasFailed(first))
    let retry = pages.begin(second)!
    precondition(!pages.accepts(stale) && pages.accepts(retry) && pages.failed == nil)
    pages.succeed(second)
    let edited = pages.request(filter: "all", revision: 1)
    precondition(edited.count == 128 && !pages.isAppend(edited))
    let edit = pages.begin(edited)!
    let filtered = pages.request(filter: "food", revision: 1)
    precondition(filtered.count == 64 && !pages.isAppend(filtered))
    let newRead = pages.begin(filtered)!
    precondition(!pages.accepts(edit) && pages.accepts(newRead))
    pages.succeed(filtered)
    precondition(pages.begin(filtered, refresh: true) != nil)

    // Pin a calendar match even when that visit would fail the food filter.
    try db.execute("UPDATE visits SET calendarEventTitle='Guide A',foodProbable=0 WHERE id='v007'")
    let all = try JournalReviewManifest.load(db)
    let queue = JournalReviewQueue(manifest: all, filter: .init(food: false, restaurant: false))
    precondition(queue.exactCount == 1 && queue.keys.first?.id == "v007")
    precondition(queue.eligibleMaps.count == 8 && !queue.eligibleMaps.contains("v007"))
    let firstRows = try queue.page(db, range: 0..<64, previous: [])
    let remaining = try queue.page(db, range: 64..<queue.keys.count, previous: [])
    precondition((firstRows + remaining).map(\.id) == queue.keys.map(\.id))
    precondition(firstRows[0].exact?.id == "A" && firstRows[0].options.places.isEmpty)
    let food = JournalReviewQueue(manifest: all, filter: .init(food: true, restaurant: true))
    let reused = try food.page(db, range: food.keys.indices, previous: firstRows)
    precondition(reused.map(\.id) == food.keys.map(\.id) && reused.first?.exact?.id == "A")
    precondition(
      reused.dropFirst().allSatisfy { $0.options.recommended?.id == ($0.visit.restaurantID ?? "A") })
    // Undo kept B on this visit. Review must offer it even though the only suggestion was A.
    let restored = reused.first { $0.id == "v001" }!
    precondition(restored.options.places.contains { $0.id == "B" }, "Saved B missing after Undo")
    try db.execute("UPDATE visits SET calendarEventTitle='Guide A' WHERE id='v001'")
    try db.execute("DELETE FROM visit_suggested_restaurants WHERE visitId='v010'")
    let current = try JournalReviewManifest.load(db)
    precondition(current.exact.map(\.id) == ["v007"], "Bulk approval would replace saved B with A")
    let refreshed = JournalReviewQueue(
      manifest: current, filter: .init(food: false, restaurant: false))
    let cards = try refreshed.page(db, range: refreshed.keys.indices, previous: [])
    let conflicting = cards.first { $0.id == "v001" }!
    precondition(conflicting.options.recommended?.id == "A")
    precondition(conflicting.choice(in: conflicting.options, selectedID: nil)?.id == "B")
    precondition(conflicting.choice(in: conflicting.options, selectedID: "A")?.id == "A")
    let matched = current.matching(food: false, restaurant: true)
    precondition(matched.contains { $0.id == "v010" }, "Primary-only suggestion was filtered out")
    precondition(!matched.contains { $0.id == "v004" }, "A visit without a match passed the filter")
    let primaryOnly = cards.first { $0.id == "v010" }!
    precondition(primaryOnly.choice(in: primaryOnly.options, selectedID: nil)?.id == "A")

    // The user can return a visit to Review while an older approval prompt is open.
    try db.execute("UPDATE visits SET restaurantId='B' WHERE id='v007'")
    do {
      try db.transaction { try JournalReviewManifest.approve(db, records: current.exact) }
      preconditionFailure("Stale approval replaced a newer restaurant selection")
    } catch is StorageError {}
    let pending = try JournalVisitDetails.load(db, id: "v007")!
    precondition(pending.visit.status == .pending && pending.visit.restaurantID == "B")
    let afterUndo = try JournalReviewManifest.load(db)
    let restoredQueue = JournalReviewQueue(
      manifest: afterUndo, filter: .init(food: true, restaurant: true), restoredID: "v007")
    precondition(restoredQueue.exactCount == 0 && restoredQueue.keys.first?.id == "v007")
    precondition(restoredQueue.keys.dropFirst().allSatisfy(\.food))
    precondition(JournalNearby.nameKey("東京") != JournalNearby.nameKey("寿司"))
    try db.script(
      """
      INSERT INTO michelin_restaurants(id,name,latitude,longitude) VALUES
        ('literal','Kiku %_ Café',0,0),('plain','Kiku Bar',0,0);
      """)
    for term in ["%_", "CAFÉ", "cafe\u{301}", "KIKU %"] {
      let rows = try JournalRead.search(db, term, revision: 0).results
      precondition(rows.map(\.id) == ["literal"], "Incorrect literal search for \(term)")
    }
    let page = try JournalRead.search(db, "Kiku", revision: 0)
    let narrowed = try JournalRead.search(db, "Kiku B", revision: 0, previous: page)
    precondition(narrowed.results.map(\.id) == ["plain"])
    try db.execute("DELETE FROM michelin_restaurants WHERE id='plain'")
    let fresh = try JournalRead.search(db, "Kiku", revision: 1, previous: page)
    precondition(fresh.results.map(\.id) == ["literal"], "Reused guide results across revisions")
    try checkBroadSearch(db)
    try checkHome(db)
    print("Passed page retries, stale reads, refresh depth and Review filtering")
  }

  private static func checkBroadSearch(_ db: SQLiteConnection) throws {
    try db.script(
      """
      SAVEPOINT search;
      WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i+1 FROM n WHERE i<8192)
      INSERT INTO michelin_restaurants(id,name,latitude,longitude)
        SELECT 'row-'||i,CASE WHEN i<100 THEN 'Broad prefix ' ELSE 'Broad ' END||i,0,0 FROM n;
      """)
    let broad = try JournalRead.search(db, "Broad", revision: 1)
    let prefix = try JournalRead.search(db, "Broad prefix", revision: 1, previous: broad)
    precondition(broad.results.count == 50 && prefix.results.count == 50)
    let last = try JournalRead.search(db, "Broad prefix 99", revision: 1, previous: prefix)
    precondition(last.results.map(\.id) == ["row-99"], "Lost matching row after a truncated guide page")
    let shorter = try JournalRead.search(db, "Broad", revision: 1, previous: last)
    precondition(shorter.results.map(\.id) == broad.results.map(\.id))
    try db.script(
      """
      INSERT INTO restaurants(id,name,latitude,longitude)
        SELECT id,name,0,0 FROM michelin_restaurants WHERE name LIKE 'Broad prefix %';
      WITH sample(t,status) AS (VALUES(1000,'confirmed'),(2000,'confirmed'),(3000,'pending'),(4000,'rejected'))
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon)
        SELECT r.id||'-'||t,r.id,status,t,t,0,0 FROM restaurants r CROSS JOIN sample
        WHERE r.name LIKE 'Broad prefix %' AND (r.id!='row-1' OR status!='confirmed');
      """)
    let first = try JournalRead.searchedVisits(db, name: "broad", offset: 0)
    let second = try JournalRead.searchedVisits(db, name: "broad", offset: first.count)
    let expected = (0..<100).filter { $0 != 1 }.map { "row-\($0)" }.sorted()
    precondition(first.count == 64 && (first + second).map(\.id) == expected)
    precondition((first + second).allSatisfy {
      $0.visitCount == 2 && $0.lastVisit == Date(timeIntervalSince1970: 2)
    })
    let remaining = try JournalRead.search(db, "Broad prefix", revision: 2, previous: prefix)
    precondition(remaining.results.map(\.id) == ["row-1"])
    try db.script("ROLLBACK TO search; RELEASE search;")
  }

  private static func checkHome(_ db: SQLiteConnection) throws {
    try db.script(
      """
      SAVEPOINT home;
      INSERT INTO restaurants(id,name,latitude,longitude) VALUES
        ('h1','Test Zulu',40,-74),('h2','Test Alpha',40,-74),('h3','Test Bravo',40,-74);
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,award) VALUES
        ('h1','Test Zulu',40,-74,'1 Star'),('h2','Test Alpha',40,-74,'2 Stars'),('h3','Test Bravo',40,-74,'3 Stars');
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon,awardAtVisit,updatedAt) VALUES
        ('home1','h1','confirmed',1000,1000,40,-74,'2 Stars',4000),
        ('home2','h2','confirmed',2000,2000,40,-74,'1 Star',3000),
        ('home3','h3','confirmed',3000,3000,40,-74,'3 Stars',2000),
        ('home4','h2','confirmed',1000,1000,40,-74,'1 Star',1000);
      """)
    func expect(_ ids: [String], sort: JournalRead.Sort = .recent, stars: JournalRead.Stars = .all) throws {
      for (index, id) in ids.enumerated() {
        let page = try JournalRead.home(db, query: "TEST ", sort: sort, stars: stars, offset: index, limit: 1)
        precondition(page.map(\.id) == [id] && page.first?.matchCount == ids.count, "\(sort) \(stars)")
        let expected = page[0].lastVisit!
          .formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "America/New_York")!))
        precondition(page.first?.lastVisitLabel == expected)
      }
    }
    try expect(["h3","h2","h1"])
    let saved = try JournalRead.searchedVisits(db, name: "TEST ", offset: 0)
    precondition(saved.map(\.id) == ["h3", "h2", "h1"] && saved.map(\.visitCount) == [1, 2, 1])
    let remainingSaved = try JournalRead.searchedVisits(db, name: "TEST ", offset: 1)
    precondition(remainingSaved.map(\.id) == ["h2", "h1"])
    try expect(["h2","h3","h1"], sort: .name)
    try expect(["h2","h3","h1"], sort: .visits)
    try expect(["h1","h2","h3"], sort: .confirmed)
    for (index, stars) in [JournalRead.Stars.one, .two, .three].enumerated() {
      try expect(["h\(index+1)"], stars: stars)
    }
    try expect(["h1"], stars: .lost)
    try expect(["h2"], stars: .gained)
    let search = JournalPlaceSearch("Café Kiku")
    precondition(search.score("Cafe Kiku") > search.score("Café Kiku A"))
    precondition(JournalPlaceSearch("寿司").score("寿司") == 1)
    let guide = JournalPlace(try db.first("SELECT 'michelin-1' id,'Kiku' name,0 latitude,179.9999 longitude")!)
    let near = JournalPlace(try db.first("SELECT 'near' id,'Kiku' name,0 latitude,-179.9999 longitude")!)
    let far = JournalPlace(try db.first("SELECT 'far' id,'Kiku' name,0 latitude,0 longitude")!)
    let preferred = JournalNearby.preferGuide([guide], for: [near, far, near])
    precondition(preferred.map(\.id) == ["michelin-1", "far"])
    try db.script("ROLLBACK TO home; RELEASE home;")
    print("Passed Home sorts, star filters, venue dates, search scores and same-name branches")
  }
}
