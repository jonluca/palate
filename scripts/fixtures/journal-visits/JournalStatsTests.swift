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
    let starred = try JournalStats.awardRestaurants(db, bucket: "1 Star", year: 2022)
    precondition(stats.count == 13 && stats.uniqueRestaurants == 11)
    precondition(stats.returningVisits == 2)
    precondition(stats.topCities.count == 10 && stats.topCountries.first?.count == 13)
    precondition(stats.green == 1 && stats.stars == 3 && stats.guideVisits == 13)
    precondition(starred.count == 1 && starred.first?.visitCount == 3)
    precondition(stats.awards["1 Star"] == ["s1": 3])
    precondition(stats.guideRestaurants == 11)
    try db.execute("UPDATE michelin_restaurants SET award='Selected' WHERE id='s1'")
    try db.execute("UPDATE visits SET awardAtVisit=NULL WHERE id='s1'")
    let unstarred = try JournalStats.load(db, year: 2022)
    precondition(unstarred.fourthHighlight(year: 2022).value == 11.formatted())
    print("Passed revisit, country and Michelin totals across repeat visits")
  }
}
