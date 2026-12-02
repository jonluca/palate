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
    var cuisine: String?
    var location: String?
  }
  var count = 0
  var restaurants = [String: Destination]()
  var yearlyCounts = [Int: Int]()
  var yearlyPlaces = [Int: [String: Int]]()
  var cities = [String: Int](), countries = Set<String>(), cuisines = [String: Int]()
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
      $0.count == $1.count ? $0.label < $1.label : $0.count > $1.count
    }
  }

  static func load(_ db: SQLiteConnection, year: Int?) throws -> Self {
    var result = Self()
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .current
    var params = [SQLValue]()
    var period = ""
    if let year {
      // Match the existing SQLite local-year rule (including its timestamp rounding near New Year).
      var utc = Calendar(identifier: .gregorian)
      utc.timeZone = TimeZone(secondsFromGMT: 0)!
      if let from = utc.date(from: .init(year: year, month: 1, day: 1)),
        let until = utc.date(byAdding: .year, value: 1, to: from)
      {
        period =
          "AND v.startTime >= ? AND v.startTime < ? AND strftime('%Y',datetime(v.startTime/1000,'unixepoch','localtime'))=?"
        params = [
          .real((from.timeIntervalSince1970 - 172800) * 1000),
          .real((until.timeIntervalSince1970 + 172800) * 1000), .text(String(year)),
        ]
      }
    }
    var dayInterval: DateInterval?
    var lastDay: Date?
    var streakBeginning: Date?
    var yearOfVisit = 0
    var monthOfVisit = 0
    var weekday = 0
    var monthStart: Date?
    var consecutive = 0
    var cityNames = [String: String]()
    var placeDetails = [String: (city: String?, cuisine: String?)]()
    var awardsByRestaurant = [String: [String: Int]]()
    try db.forEach(
      """
      SELECT v.startTime,v.photoCount,r.id restaurantID,r.name,r.latitude,r.longitude,m.cuisine,m.location,
             coalesce(v.awardAtVisit,m.award) award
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
      result.yearlyCounts[yearOfVisit, default: 0] += 1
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
      guard let id = row.string("restaurantID"), let name = row.string("name") else { return }
      if n > result.maxPhotos {
        result.maxPhotos = n
        result.mostPhotographed = name
      }
      if result.restaurants[id] == nil {
        result.restaurants[id] = Destination(
          id: id, name: name, latitude: row.double("latitude") ?? 0,
          longitude: row.double("longitude") ?? 0, count: 0, cuisine: row.string("cuisine"),
          location: row.string("location"))
        var city: String?
        if let location = row.string("location"), !location.isEmpty,
          let locality = Locality(location)
        {
          let display = cityNames[locality.key] ?? locality.display
          cityNames[locality.key] = display
          city = display
          if let country = locality.country { result.countries.insert(country.lowercased()) }
        }
        placeDetails[id] = (city, row.string("cuisine"))
      }
      result.restaurants[id]?.count += 1
      result.yearlyPlaces[yearOfVisit, default: [:]][id, default: 0] += 1
      if let award = row.string("award"), !award.isEmpty {
        awardsByRestaurant[id, default: [:]][award, default: 0] += 1
      }
    }
    for (id, details) in placeDetails {
      guard let count = result.restaurants[id]?.count else { continue }
      if let city = details.city { result.cities[city, default: 0] += count }
      if let cuisine = details.cuisine, !cuisine.isEmpty {
        result.cuisines[cuisine, default: 0] += count
      }
    }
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
}
