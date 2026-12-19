import Foundation

enum JournalStatsTests {
  static func run(_ db: SQLiteConnection) throws {
    // More cities than fit on the screen. A restaurant keeps its star and gains a Green Star.
    try db.script(
      """
      WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM n WHERE i<11)
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,cuisine,location,award)
      SELECT 's'||i,'Restaurant '||i,40,-74,'Cuisine '||i,'City '||i||', UK',
             CASE WHEN i=1 THEN '1 Star, Green Star' ELSE 'Selected' END FROM n;
      INSERT INTO restaurants(id,name,latitude,longitude)
      SELECT id,name,latitude,longitude FROM michelin_restaurants WHERE id GLOB 's[0-9]*';
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon,awardAtVisit)
      SELECT id,id,'confirmed',1650000000000,1650003600000,40,-74,
        CASE WHEN id='s1' THEN '1 Star' ELSE award END FROM michelin_restaurants WHERE id GLOB 's[0-9]*';
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon) VALUES
        ('again','s1','confirmed',1650100000000,1650103600000,40,-74),
        ('third','s1','confirmed',1650200000000,1650203600000,40,-74);
      """)
    let stats = try JournalStats.load(db, year: 2022)
    precondition(JournalStats.visitCount(1) == 1.formatted() + " visit")
    precondition(JournalStats.visitCount(2) == 2.formatted() + " visits")
    let starred = stats.awards["1 Star"] ?? []
    precondition(stats.count == 13 && stats.uniqueRestaurants == 11)
    precondition(stats.returningVisits == 2)
    precondition(stats.topCities.count == 10 && stats.topCountries.first?.count == 13)
    precondition(stats.green == 1 && stats.stars == 3 && stats.guideVisits == 13)
    precondition(starred.count == 1 && starred.first?.visitCount == 3)
    precondition(starred.first?.id == "s1" && starred.first?.visitsAtAward == 3)
    precondition(stats.guideRestaurants == 11)
    try db.execute("UPDATE michelin_restaurants SET award='Selected' WHERE id='s1'")
    try db.execute("UPDATE visits SET awardAtVisit=NULL WHERE id='s1'")
    let unstarred = try JournalStats.load(db, year: 2022)
    precondition(unstarred.fourthHighlight(year: 2022).value == 11.formatted())
    try checkAwardChanges(db)
    try JournalStatsDetailsTests.run(db)
    print("Passed revisit, country and Michelin totals across repeat visits")
  }

  private static func checkAwardChanges(_ db: SQLiteConnection) throws {
    try db.execute("SAVEPOINT award_changes")
    defer { try! db.script("ROLLBACK TO award_changes; RELEASE award_changes;") }
    try db.script(
      """
      UPDATE photos SET visitId=NULL;
      DELETE FROM visits;
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,location,cuisine,award)
        VALUES ('michelin-651','Californios',37.77124,-122.41314,'San Francisco, United States',
          'Mexican, Contemporary','3 Stars');
      INSERT INTO restaurants(id,name,latitude,longitude)
        SELECT id,name,latitude,longitude FROM michelin_restaurants WHERE id='michelin-651';
      WITH meals(id,day,status,award) AS (VALUES
        ('first','2024-02-01','confirmed','2 Stars'),
        ('second','2025-03-02','confirmed','2 Stars'),
        ('third','2025-12-31','confirmed','2 Stars'),
        ('fourth','2026-04-04','confirmed','3 Stars'),
        ('unconfirmed','2026-04-05','pending','3 Stars'),
        ('dismissed','2026-04-06','rejected','3 Stars'))
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon,awardAtVisit)
        SELECT id,'michelin-651',status,unixepoch(day||' 20:00')*1000,
          unixepoch(day||' 22:00')*1000,37.77124,-122.41314,award FROM meals;
      """)
    let all = try JournalStats.load(db, year: nil)
    let history = try JournalRead.visits(
      db, filter: "Confirmed", after: nil, restaurantID: "michelin-651")
    precondition(history.count == 4 && all.count == 4 && all.guideVisits == 4)
    precondition(all.stars == 9 && all.starredVisits == 4 && all.guideRestaurants == 1)
    precondition(all.returningVisits == 3 && all.favorite?.count == 4)
    for (bucket, count) in ["2 Stars": 3, "3 Stars": 1] {
      let places = all.awards[bucket] ?? []
      precondition(places.count == 1 && places.first?.name == "Californios")
      precondition(
        places.first?.visitCount == history.count && places.first?.visitsAtAward == count)
    }
    let previous = try JournalStats.load(db, year: 2025)
    precondition(previous.stars == 4 && previous.awards["3 Stars"] == nil)
    precondition(previous.awards["2 Stars"]?.first?.visitCount == 2)
    let current = try JournalStats.load(db, year: 2026)
    precondition(current.stars == 3 && current.awards["3 Stars"]?.first?.visitCount == 1)

    // Blank and missing legacy awards prefer the guide at the time of the visit.
    // Recorded awards take precedence over later edits to that guide.
    try db.script(
      """
      INSERT INTO catalog.restaurant_awards VALUES (651,2024,'2 Stars',0),(651,2025,'1 Star',0),
        (651,2026,'3 Stars',0);
      UPDATE visits SET awardAtVisit=NULL WHERE id='first';
      """)
    try db.execute("UPDATE visits SET awardAtVisit=' ' WHERE id='fourth'")
    let blank = try JournalStats.load(db, year: nil)
    precondition(blank.stars == 9 && blank.guideVisits == 4)
    let unchanged = try db.rows("SELECT awardAtVisit FROM visits WHERE id='first'")
    precondition(unchanged.first?.string("awardAtVisit") == nil)
    // Without guide history the listing supplies the fallback. If it also
    // disappears, the three explicitly saved ratings still count.
    try db.execute("UPDATE visits SET awardAtVisit='2 Stars' WHERE id='first'")
    try db.execute("DELETE FROM catalog.restaurant_awards WHERE restaurant_id=651")
    let listing = try JournalStats.load(db, year: nil)
    precondition(listing.stars == 9 && listing.guideVisits == 4)
    try db.execute("DELETE FROM michelin_restaurants WHERE id='michelin-651'")
    let historical = try JournalStats.load(db, year: nil)
    precondition(historical.stars == 6 && historical.guideVisits == 3)
    precondition(historical.awards["2 Stars"]?.first?.visitCount == 4)
    precondition(historical.awards["2 Stars"]?.first?.visitsAtAward == 3)
  }
}
