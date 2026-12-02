import Foundation

struct JournalStats: Sendable {
  struct Ranked: Identifiable, Sendable {
    let label: String
    let count: Int
    var id: String { label }
  }
  struct Destination: Identifiable, Sendable, Equatable {
    let id, name: String
    let latitude, longitude: Double
    var count: Int
    var isMapPoint: Bool { !id.isEmpty && !name.isEmpty && latitude.isFinite && longitude.isFinite }
  }
  var count = 0
  var restaurants = [String: Destination]()
  var pinCount = 0
  private(set) var uniqueRestaurants = 0
  private(set) var newRestaurants = 0
  private(set) var returningVisits = 0
  private(set) var favorite: Destination?

  struct Year: Sendable {
    let visits, restaurantCount: Int
    let topRestaurantID: String?
    let topVisitCount: Int
  }
  private(set) var years = [Int: Year]()
  var cities = [String: Int](), countries = Set<String>(), cuisines = [String: Int]()
  var topCities = [Ranked]()
  var months = [Date: Int](), hours = [Int: Int](), days = [Int: Int](), meals = [String: Int]()
  var weekends = 0, photos = 0, maxPhotos = 0, streak = 0, stars = 0, green = 0
  var mostPhotographed = "", start: Date?, streakStart: Date?, streakEnd: Date?
  var guideVisits = 0
  var awards = [String: [String: Int]](), distinctAwards = [String: Int]()
  var accumulatedDistinctStars = 0, starredRestaurants = 0

  private struct Locality {
    let display, key: String
    let country: String?

    init?(_ location: String) {
      let parts = location.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      guard let city = parts.first else { return nil }
      country = parts.count > 1 ? parts.last : nil
      display = country.map { city + ", " + $0 } ?? city
      key = display.lowercased()
    }
  }

  private struct Award {
    let stars: Int
    let bucket: String?
    let isStarred, isGreen: Bool

    init(_ award: String) {
      stars = JournalPlace.stars(award)
      if stars > 0 {
        bucket = stars == 1 ? "1 Star" : "\(stars) Stars"
      } else if award.localizedCaseInsensitiveContains("bib") {
        bucket = "Bib Gourmand"
      } else if award.localizedCaseInsensitiveContains("selected") {
        bucket = "Selected"
      } else {
        bucket = nil
      }
      isStarred = award.localizedCaseInsensitiveContains("star")
      isGreen = award.localizedCaseInsensitiveContains("Green Star")
    }
  }

  static func ranking(_ dictionary: [String: Int]) -> [Ranked] {
    dictionary.map { Ranked(label: $0.key, count: $0.value) }.sorted {
      $0.count == $1.count
        ? $1.label.utf8.lexicographicallyPrecedes($0.label.utf8) : $0.count > $1.count
    }
  }

  static func load(_ db: SQLiteConnection, year: Int?) throws -> Self {
    var result = Self()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    let (period, params) = periodFilter(year)
    var dayInterval: DateInterval?
    var lastDay: Date?
    var streakBeginning: Date?
    var yearOfVisit = 0
    var monthOfVisit = 0
    var weekday = 0
    var monthStart: Date?
    var consecutive = 0
    var placeDetails = [String: (city: String?, cuisine: String?)]()
    var missingRestaurantVisits = [String: Int]()
    var yearlyPlaces = [Int: [String: Int]]()
    var awardsByRestaurant = [String: [String: Int]]()
    try db.forEach(
      """
      SELECT v.startTime,v.photoCount,v.restaurantId restaurantID,r.name,r.latitude,r.longitude,m.cuisine,m.location,
             CASE WHEN m.id IS NOT NULL THEN coalesce(v.awardAtVisit,m.award) END award
      FROM visits v LEFT JOIN restaurants r ON v.restaurantId=r.id LEFT JOIN michelin_restaurants m ON m.id=v.restaurantId
      WHERE v.status='confirmed' \(period) ORDER BY v.startTime,v.id
      """, params
    ) { row in
      if result.count.isMultiple(of: 256) { try Task.checkCancellation() }
      let date = Date(timeIntervalSince1970: (row.double("startTime") ?? 0) / 1000)
      // Visits arrive in chronological order. Use the actual local day boundary across DST changes.
      if dayInterval.map({ date >= $0.end }) ?? true {
        dayInterval = calendar.dateInterval(of: .day, for: date)
        let day = dayInterval?.start ?? calendar.startOfDay(for: date)
        if lastDay != day {
          consecutive =
            lastDay.flatMap { calendar.dateComponents([.day], from: $0, to: day).day } == 1
            ? consecutive + 1 : 1
          lastDay = day
          if consecutive == 1 { streakBeginning = day }
          if consecutive > result.streak {
            result.streak = consecutive
            result.streakStart = streakBeginning
            result.streakEnd = day
          }
        }
        let parts = calendar.dateComponents([.year, .month, .weekday], from: date)
        let y = parts.year ?? 0
        let month = parts.month ?? 1
        if yearOfVisit != y || monthOfVisit != month {
          monthStart = calendar.date(from: DateComponents(year: y, month: month, day: 1))
          yearOfVisit = y
          monthOfVisit = month
        }
        weekday = parts.weekday ?? 0
      }
      let hour = calendar.component(.hour, from: date)
      result.start = result.start ?? date
      result.count += 1
      result.hours[hour, default: 0] += 1
      result.days[weekday, default: 0] += 1
      if weekday == 1 || weekday == 7 { result.weekends += 1 }
      let meal: String?
      switch hour {
      case 6...10: meal = "Breakfast"
      case 11...14: meal = "Lunch"
      case 17...20: meal = "Dinner"
      case 21...23: meal = "Late night"
      default: meal = nil
      }
      if let meal { result.meals[meal, default: 0] += 1 }
      if let monthStart {
        result.months[monthStart, default: 0] += 1
      }
      let n = row.int("photoCount") ?? 0
      result.photos += n
      guard let id = row.string("restaurantID") else { return }
      yearlyPlaces[yearOfVisit, default: [:]][id, default: 0] += 1
      if let award = row.string("award"), !award.isEmpty {
        awardsByRestaurant[id, default: [:]][award, default: 0] += 1
      }
      if placeDetails[id] == nil {
        let location = row.string("location")?.trimmingCharacters(
          in: CharacterSet(charactersIn: " "))
        placeDetails[id] = (location, row.string("cuisine"))
      }
      guard let name = row.string("name") else {
        missingRestaurantVisits[id, default: 0] += 1
        return
      }
      if n > result.maxPhotos {
        result.maxPhotos = n
        result.mostPhotographed = name
      }
      if result.restaurants[id] == nil {
        let destination = Destination(
          id: id, name: name, latitude: row.double("latitude") ?? .nan,
          longitude: row.double("longitude") ?? .nan, count: 0)
        result.restaurants[id] = destination
        if destination.isMapPoint { result.pinCount += 1 }
      }
      result.restaurants[id]?.count += 1
    }
    // Keep the small display summary in the period cache. Per-place annual frequencies are only
    // needed to choose the favorite and count distinct restaurants.
    result.years = yearlyPlaces.mapValues { places in
      let favorite = places.lazy.filter { result.restaurants[$0.key] != nil }.min {
        $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
      }
      return Year(
        visits: places.values.reduce(0, +), restaurantCount: places.count,
        topRestaurantID: favorite?.key, topVisitCount: favorite?.value ?? 0)
    }
    result.uniqueRestaurants = result.restaurants.count + missingRestaurantVisits.count
    result.newRestaurants =
      result.restaurants.values.count { $0.count == 1 }
      + missingRestaurantVisits.values.count { $0 == 1 }
    result.returningVisits =
      result.years.values.reduce(0) { $0 + $1.visits } - result.newRestaurants
    result.favorite = result.restaurants.values.lazy.filter { $0.count > 1 }.min {
      $0.count == $1.count
        ? $1.id.utf8.lexicographicallyPrecedes($0.id.utf8) : $0.count > $1.count
    }
    var locationTotals = [String: Int]()
    for (id, details) in placeDetails {
      guard let count = result.restaurants[id]?.count ?? missingRestaurantVisits[id] else {
        continue
      }
      if let raw = details.city, !raw.isEmpty { locationTotals[raw, default: 0] += count }
      if let cuisine = details.cuisine, !cuisine.isEmpty {
        result.cuisines[cuisine, default: 0] += count
      }
    }
    // The legacy report ranks full catalog locations before folding cities that differ only by region.
    // Equal totals retain the first full location in that ranking.
    var groups = [String: (raw: String, count: Int)]()
    for (raw, total) in locationTotals {
      let key = raw.lowercased()
      let old = groups[key]
      let name = old.map { min(raw, $0.raw) } ?? raw
      groups[key] = (name, (old?.count ?? 0) + total)
    }
    var names = [String: String]()
    var order = [String]()
    for group in groups.sorted(by: {
      $0.value.count == $1.value.count
        ? $1.key.utf8.lexicographicallyPrecedes($0.key.utf8) : $0.value.count > $1.value.count
    }) {
      guard let locality = Locality(group.value.raw) else { continue }
      let display = names[locality.key] ?? locality.display
      if names[locality.key] == nil {
        names[locality.key] = display
        order.append(display)
        if let country = locality.country { result.countries.insert(country.lowercased()) }
      }
      result.cities[display, default: 0] += group.value.count
    }
    result.topCities = Array(
      order.map { Ranked(label: $0, count: result.cities[$0] ?? 0) }
        .sorted { $0.count > $1.count }.prefix(10))
    var awardTypes = [String: Award]()
    for (id, visits) in awardsByRestaurant {
      var isStarred = false
      for (award, count) in visits {
        result.guideVisits += count
        let category = awardTypes[award] ?? Award(award)
        awardTypes[award] = category
        if let bucket = category.bucket {
          result.awards[bucket, default: [:]][id, default: 0] += count
          result.distinctAwards[bucket, default: 0] += 1
        }
        if category.isStarred { isStarred = true }
        if category.isGreen { result.green += count }
        result.stars += category.stars * count
        result.accumulatedDistinctStars += category.stars
      }
      if isStarred { result.starredRestaurants += 1 }
    }
    return result
  }

  // A selected year's report only needs the other years' labels. Seek backwards over confirmed
  // visits, jumping from each local Gregorian year directly to the preceding available year.
  static func availableYears(_ db: SQLiteConnection) throws -> [Int] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    var years = Set<Int>()
    var before: Double?
    while true {
      try Task.checkCancellation()
      let upperBound = before == nil ? "" : "AND startTime < ?"
      let rows = try db.rows(
        """
        SELECT startTime FROM visits
        WHERE status='confirmed' AND restaurantId IS NOT NULL \(upperBound)
        ORDER BY startTime DESC LIMIT 1
        """, before.map { [.real($0)] } ?? [])
      guard let timestamp = rows.first?.double("startTime") else { break }
      let date = Date(timeIntervalSince1970: timestamp / 1_000)
      years.insert(calendar.component(.year, from: date))
      let start = calendar.dateInterval(of: .year, for: date)?.start
      before = min(timestamp, start.map { $0.timeIntervalSince1970 * 1_000 } ?? timestamp)
    }
    return years.sorted(by: >)
  }

  static func awardRestaurants(_ db: SQLiteConnection, bucket: String, year: Int?) throws
    -> [JournalPlace]
  {
    let pattern: String
    switch bucket {
    case "3 Stars": pattern = "%3 star%"
    case "2 Stars": pattern = "%2 star%"
    case "1 Star": pattern = "%1 star%"
    case "Bib Gourmand": pattern = "%bib%"
    case "Selected": pattern = "%selected%"
    default: return []
    }
    let (period, params) = periodFilter(year)
    return try db.rows(
      """
      SELECT m.id,m.name,trim(m.cuisine) cuisine,trim(m.location) location,count(*) visitCount
      FROM visits v JOIN michelin_restaurants m ON m.id=v.restaurantId
      WHERE v.status='confirmed' \(period) AND lower(coalesce(v.awardAtVisit,m.award)) LIKE ?
      GROUP BY m.id ORDER BY visitCount DESC,max(v.startTime) DESC,m.name COLLATE NOCASE,m.id
      """, params + [.text(pattern)]
    ).map(JournalPlace.init)
  }

  static func periodFilter(_ year: Int?) -> (String, [SQLValue]) {
    var params = [SQLValue]()
    var period = ""
    if let year {
      // Match the existing SQLite local-year rule (including its timestamp rounding near New Year).
      var utc = Calendar(identifier: .gregorian)
      utc.timeZone = TimeZone(secondsFromGMT: 0)!
      if let from = utc.date(from: .init(year: year, month: 1, day: 1)),
        let until = utc.date(byAdding: .year, value: 1, to: from)
      {
        // Two days cover every civil UTC offset and SQLite's subsecond rounding. Only visits
        // inside the boundary windows need SQLite's exact local-year conversion.
        let margin = 172_800.0
        let first = from.timeIntervalSince1970
        let last = until.timeIntervalSince1970
        period = "AND v.startTime >= ? AND v.startTime < ?"
        params = [.real((first - margin) * 1000), .real((last + margin) * 1000)]
        let localYear = "strftime('%Y',datetime(v.startTime/1000,'unixepoch','localtime'))=?"
        if (1583...9998).contains(year) {
          period += " AND ((v.startTime >= ? AND v.startTime < ?) OR " + localYear + ")"
          params += [.real((first + margin) * 1000), .real((last - margin) * 1000)]
        } else {
          period += " AND " + localYear
        }
        params.append(.text(String(year)))
      }
    }
    return (period, params)
  }
}
