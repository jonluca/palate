import Foundation

enum JournalStatsDetailsTests {
  static func run(_ db: SQLiteConnection) throws {
    try db.execute("SAVEPOINT stats_details")
    // Detach the earlier fixtures' photos before removing their parent visits.
    try db.script("UPDATE photos SET visitId=NULL; DELETE FROM visits;")
    try checkRestaurants(db)
    try db.execute("DELETE FROM visits")
    try checkLocalDates(db)
    try db.execute("DELETE FROM visits")
    try checkAvailableYears(db)
    print("Passed Stats photo rankings, map pins, geography, cuisines and venue-local dining times")
    try db.script("ROLLBACK TO stats_details; RELEASE stats_details;")
  }

  private static func checkAvailableYears(_ db: SQLiteConnection) throws {
    let empty = try JournalStats.availableYears(db)
    precondition(empty.isEmpty)
    // Neither UTC year containing only a New Year's visit is a local visit year.
    // The January SF visit belongs to 1969, the December Tokyo visit to 2026.
    try db.script(
      """
      WITH meals(id,utc,lat,lon,status) AS (VALUES
        ('west','1970-01-01 05:00',37.77,-122.42,'confirmed'),
        ('earlier','1950-06-01',35.68,139.65,'confirmed'),
        ('inside','2012-01-02',35.68,139.65,'confirmed'),
        ('duplicate','2012-10-12',37.77,-122.42,'confirmed'),
        ('east','2025-12-31 16:00',35.68,139.65,'confirmed'),
        ('ignored','2027-01-01',35.68,139.65,'pending'))
      INSERT INTO visits(id,status,startTime,endTime,centerLat,centerLon)
        SELECT id,status,unixepoch(utc)*1000,(unixepoch(utc)+3600)*1000,lat,lon FROM meals;
      """)
    let years = try JournalStats.availableYears(db)
    let all = try JournalStats.load(db, year: nil)
    precondition(years == [2026, 2012, 1969, 1950] && years == all.years.keys.sorted(by: >))

    // Out-of-range timestamps cannot advance the indexed year cursor.
    try db.execute("UPDATE visits SET startTime=? WHERE id='east'", [.integer(.max)])
    let legacyYears = try JournalStats.availableYears(db)
    var calendar = JournalStats.VisitCalendar()
    let reference = try db.rows("SELECT * FROM visits WHERE status='confirmed'")
      .compactMap { calendar.components($0).year }
    precondition(legacyYears == Set(reference).sorted(by: >))
  }

  private static func checkRestaurants(_ db: SQLiteConnection) throws {
    try db.script(
      """
      INSERT INTO michelin_restaurants(id,name,latitude,longitude,location,cuisine) VALUES
        ('stats-a','North',37.79,-122.41,'San Francisco, CA, USA','Mexican, Contemporary, Mexican'),
        ('stats-b','South',37.76,-122.42,'San Francisco, United States','Contemporary, Italian');
      INSERT INTO restaurants(id,name,latitude,longitude)
        SELECT id,name,latitude,longitude FROM michelin_restaurants WHERE id IN ('stats-a','stats-b');
      INSERT INTO restaurants(id,name,latitude,longitude) VALUES
        ('stats-zero','Missing coordinates',0,0),
        ('stats-lat','Invalid latitude',91,-122),
        ('stats-lon','Invalid longitude',37,-181);
      WITH meals(id,place,photos) AS (VALUES
        ('a1','stats-a',3),('a2','stats-a',3),('b1','stats-b',5),('b2','stats-b',0),
        ('zero','stats-zero',0),('lat','stats-lat',0),('lon','stats-lon',0))
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon,photoCount)
        SELECT id,place,'confirmed',1719878400000,1719882000000,37.77,-122.42,photos FROM meals;
      """)
    let stats = try JournalStats.load(db, year: 2024)
    precondition(stats.photos == 11 && stats.maxPhotos == 6 && stats.mostPhotographed == "North")
    precondition(stats.uniqueRestaurants == 5 && stats.pinCount == 2)
    precondition(
      stats.favorite?.count == 2 && stats.favorite?.id == stats.years[2024]?.topRestaurantID)
    precondition(stats.cities == ["San Francisco, United States": 4])
    precondition(stats.countries == ["United States": 4])
    precondition(stats.cuisines == ["Mexican": 2, "Contemporary": 4, "Italian": 2])
    let perCity = stats.insightCards(year: 2024).first { $0.label == "Restaurants per city" }
    precondition(perCity?.value == 2.formatted())
  }

  private static func checkLocalDates(_ db: SQLiteConnection) throws {
    // Both visits have the same instant and saved restaurant coordinates in San Francisco.
    // Only the visit centers distinguish Sunday, Dec 31 at 11:30 from Monday, Jan 1 at 04:30.
    try db.script(
      """
      WITH centers(id,place,lat,lon) AS (VALUES
        ('sf','stats-a',37.77,-122.42),('tokyo','stats-b',35.68,139.65))
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon)
        SELECT id,place,'confirmed',unixepoch('2023-12-31 19:30')*1000,
          unixepoch('2023-12-31 20:30')*1000,lat,lon FROM centers;
      """)
    let years = try JournalStats.availableYears(db)
    precondition(years == [2024, 2023])
    let sf = try JournalStats.load(db, year: 2023)
    let tokyo = try JournalStats.load(db, year: 2024)
    precondition(sf.count == 1 && sf.restaurants["stats-a"]?.count == 1 && sf.hours == [11: 1])
    precondition(
      tokyo.count == 1 && tokyo.restaurants["stats-b"]?.count == 1 && tokyo.hours == [4: 1])

    // The earliest timestamp below is a day later locally than the subsequent SF lunch.
    // Date-only entries extend the streak without supplying a meal time.
    try db.script(
      """
      WITH meals(id,place,utc,lat,lon,allDay) AS (VALUES
        ('midnight','stats-b','2023-12-31 15:30',35.68,139.65,0),
        ('dawn','stats-b','2023-12-31 20:30',35.68,139.65,0),
        ('late-lunch','stats-a','2023-12-31 23:30',37.77,-122.42,0),
        ('last-lunch','stats-a','2024-01-01 00:30',37.77,-122.42,0),
        ('manual-date','stats-b','2024-01-02 00:00',35.68,139.65,NULL),
        ('all-day','stats-b','2024-01-02 15:00',35.68,139.65,1))
      INSERT INTO visits(id,restaurantId,status,startTime,endTime,centerLat,centerLon,calendarEventIsAllDay)
        SELECT id,place,'confirmed',unixepoch(utc)*1000,(unixepoch(utc)+3600)*1000,lat,lon,allDay FROM meals;
      """)
    let stats = try JournalStats.load(db, year: nil)
    precondition(stats.count == 8 && stats.streak == 4 && stats.weekends == 3)
    precondition(stats.days == [1: 3, 2: 3, 3: 1, 4: 1])
    precondition(stats.years[2023]?.visits == 3 && stats.years[2024]?.visits == 5)
    precondition(stats.months.values.sorted() == [3, 5])
    precondition(stats.hours == [0: 1, 4: 1, 5: 1, 11: 1, 15: 1, 16: 1])
    precondition(stats.meals == ["Late night": 3, "Lunch": 3])
    let newYear = try JournalStats.load(db, year: 2024)
    precondition(newYear.count == 5 && newYear.streak == 3 && newYear.meals == ["Late night": 3])
  }
}
