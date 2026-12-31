import Foundation

@main
struct JournalVisitsTests {
  static func main() async throws {
    let root = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let db = try SQLiteConnection(url: root.appendingPathComponent("fixture.db"))
    try checkStatements(db)
    try db.execute("PRAGMA foreign_keys=ON")
    try db.script(PalateSchema.tables)
    try db.execute(PalateSchema.photoExclusions)
    try db.script(
      """
      ALTER TABLE visits ADD COLUMN awardAtVisit TEXT;
      ALTER TABLE visits ADD COLUMN exportedToCalendarId TEXT;
      ALTER TABLE photos ADD COLUMN mediaType TEXT;
      ALTER TABLE photos ADD COLUMN duration REAL;
      ALTER TABLE photos ADD COLUMN allLabels TEXT;
      INSERT INTO restaurants(id,name,latitude,longitude) VALUES
        ('B','Saved B',40.7128,-74.0060),('C','Saved C',40.7140,-74.0060);
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,award)
        VALUES ('A','Guide A',40.7128,-74.0060,'3 Stars');
      WITH RECURSIVE n(i) AS (SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 383)
      INSERT INTO visits(id,status,restaurantId,suggestedRestaurantId,startTime,endTime,
        centerLat,centerLon,foodProbable,calendarEventTitle)
      SELECT printf('v%03d', i), CASE i % 3 WHEN 0 THEN 'confirmed' WHEN 1 THEN 'pending' ELSE 'rejected' END,
        CASE i % 3 WHEN 0 THEN 'B' ELSE NULL END, 'A',
        1800000000000 + i / 3, 1800003600000 + i / 3, 40.7128, -74.0060, i % 2, 'Reservation at Saved B'
      FROM n;
      INSERT INTO photos(id,uri,creationTime,visitId,foodDetected,mediaType,duration,allLabels) VALUES
        ('asset1','file',1,'v383',NULL,'photo',NULL,NULL),
        ('asset2','file',2,'v383',1,'video',12.5,'[{"label":"Food","confidence":0.9}]');
      INSERT INTO visit_suggested_restaurants(visitId,restaurantId,distance)
        SELECT id,'A',50.0 FROM visits;
      """)

    // Every filter lands exactly on a page boundary. Adjacent items share timestamps.
    let counts = try JournalRead.historyCounts(db)
    precondition(
      counts == [.all: 384, .confirmed: 128, .pending: 128, .rejected: 128, .food: 192])
    for (filter, expected) in counts {
      var visits = [JournalVisit]()
      while visits.count < expected {
        let page = try JournalRead.history(
          db, filter: filter, after: visits.last, limit: 64)
        precondition(page.count == 64)
        visits += page
      }
      let ids = visits.map(\.id)
      precondition(Set(ids).count == expected && ids == ids.sorted(by: >))
      precondition(visits.allSatisfy { $0.eventTitle == "Saved B" })
      precondition(visits.allSatisfy { $0.timeZone?.identifier == "America/New_York" })
      if filter == .all { precondition(visits.first?.preview == ["asset2", "asset1"]) }
    }
    let first = try JournalRead.visits(db, after: nil, restaurantID: "B")
    let second = try JournalRead.visits(
      db, after: first.last, restaurantID: "B")
    precondition(
      first.count == 64 && second.count == 64 && Set((first + second).map(\.id)).count == 128)

    for visit in [first[0], second[0], second[63]] {
      let matches = try JournalRead.mergeCandidates(db, for: visit)
      let reference = try db.rows(
        "SELECT id FROM visits WHERE id<>? ORDER BY abs(startTime-?),id LIMIT 50",
        [.text(visit.id), .real(visit.startMilliseconds)])
      precondition(matches.map(\.id) == reference.compactMap { $0.string("id") })
    }
    let media = try JournalVisitDetails.load(db, id: "v383")!
    precondition(media.ids == ["asset2", "asset1"] && media.videos == ["asset2": 12.5])
    precondition(media.unscanned == 1 && media.canScan && media.hasLabels)
    try db.execute("UPDATE photos SET foodDetectionFailureCount=3 WHERE id='asset1'")
    let exhausted = try JournalVisitDetails.load(db, id: "v383")!
    precondition(exhausted.unscanned == 1 && !exhausted.canScan)
    let deleted = try JournalVisitDetails.load(db, id: "deleted")
    precondition(deleted == nil)

    // Confirm B instead of the suggested Michelin restaurant A, then reset to pending.
    let b = try JournalRead.place(db, id: "B")!
    let c = try JournalRead.place(db, id: "C")!
    JournalSwipeTests.run(b, c)
    try JournalSwipeTests.checkQueue(db)
    let pending = try JournalVisitDetails.load(db, id: "v001")!
    precondition(pending.choice(selectedID: nil)?.id == "A" && pending.award == "3 Stars")
    try JournalWrite.confirm(db, visitID: "v001", date: pending.visit.start, place: b)
    let confirmed = try JournalVisitDetails.load(db, id: "v001")!
    precondition(confirmed.primary?.id == "B" && confirmed.award.isEmpty)
    try JournalWrite.reset(db, visit: confirmed.visit)
    let restored = try JournalVisitDetails.load(db, id: "v001")!
    precondition(restored.choice(selectedID: "A")?.id == "B" && restored.award.isEmpty)
    try db.execute(
      "UPDATE visits SET restaurantId=NULL,suggestedRestaurantId=NULL,awardAtVisit='1 Star' WHERE id='v000'"
    )
    let historical = try JournalVisitDetails.load(db, id: "v000")!
    precondition(historical.award == "1 Star")

    // A Maps-only visit should confirm the same option the checkmark indicates.
    try db.execute("DELETE FROM visit_suggested_restaurants WHERE visitId='v004'")
    try db.execute(
      "UPDATE visits SET suggestedRestaurantId=NULL,calendarEventTitle=NULL WHERE id='v004'")
    let unmatched = try JournalVisitDetails.load(db, id: "v004")!
    precondition(unmatched.choice(selectedID: nil) == nil)
    let nearby = await unmatched.includingNearby([c, b])
    precondition(nearby.choice(selectedID: nil)?.id == "B")
    precondition(nearby.choice(selectedID: "C")?.id == "C")
    try JournalPagingTests.run(db)
    try JournalPhotoTests.run(db)
    try JournalMutationTests.run(db)
    try JournalStatsTests.run(db)
    print("Passed visit paging, venue time, media, restaurant selection, Undo and award checks")
  }

  private static func checkStatements(_ db: SQLiteConnection) throws {
    let sql = "SELECT * FROM sample WHERE name=? ORDER BY rowid"
    let key = SQLValue.text("a\0é")
    let blob = SQLValue.blob(Data([0, 255]))
    try db.execute("CREATE TEMP TABLE sample(name TEXT, payload BLOB)")
    try db.execute("INSERT INTO sample VALUES (?,?), (?,?), ('a',NULL)", [key, blob, key, .blob(Data())])
    let hasNull = try db.hasRow("SELECT payload FROM sample WHERE name=?", [.text("a")])
    let missing = try db.hasRow(sql, [.text("missing")])
    precondition(hasNull && !missing)
    let first = try db.first(sql, [key])
    precondition(first?["name"] == key && first?["payload"] == blob)
    try db.execute("ALTER TABLE sample ADD COLUMN extra INTEGER DEFAULT 3")
    let values = try db.rows(sql, [key]) { row in
      let nested = try db.first(sql, [.text("a")])
      precondition(row.int("extra") == 3 && nested?["payload"] == .null)
      return row["payload"]
    }
    precondition(values == [blob, .blob(Data())])
  }
}
