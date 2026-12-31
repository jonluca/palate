import Foundation

struct JournalStats: Sendable {
  struct Ranked: Identifiable, Sendable {
    let label: String
    var count: Int
    var id: String { label }
  }
  struct Destination: Identifiable, Sendable, Equatable {
    let id, name: String
    let latitude, longitude: Double
    let count: Int
    var isMapPoint: Bool {
      !id.isEmpty && !name.isEmpty && (-90...90).contains(latitude)
        && (-180...180).contains(longitude) && (latitude != 0 || longitude != 0)
    }
  }
  struct AwardRestaurant: Identifiable, Sendable {
    let id, name, subtitle: String
    let visitCount, visitsAtAward: Int
    let lastVisit: Double
  }
  var count = 0
  var restaurants = [String: Destination]()
  private(set) var pins = [Destination]()
  var pinCount: Int { pins.count }
  private(set) var uniqueRestaurants = 0
  private(set) var returningVisits = 0
  private(set) var favorite: Destination?
  private(set) var restaurantsWithCity = 0
  var visitsWithRestaurant: Int { uniqueRestaurants + returningVisits }

  struct Year: Sendable {
    let visits, restaurantCount: Int
    let top: (id: String, name: String, visits: Int)?
    var topRestaurantID: String? { top?.id }
  }
  private(set) var years = [Int: Year]()
  var cities = [String: Int](), countries = [String: Int](), cuisines = [String: Int]()
  private(set) var topCities = [Ranked](), topCountries = [Ranked](), topCuisines = [Ranked]()
  var months = [Date: Int](), hours = [Int: Int](), days = [Int: Int](), meals = [String: Int]()
  var monthlyVisits = [Int](repeating: 0, count: 12)
  var weekends: Int { days[1, default: 0] + days[7, default: 0] }
  var photos = 0, stars = 0, green = 0
  var start: Date?, longestRun: (length: Int, first: Date, last: Date)?
  var streak: Int { longestRun?.length ?? 0 }
  private(set) var photoLeader: Ranked?
  var mostPhotographed: String { photoLeader?.label ?? "" }
  var maxPhotos: Int { photoLeader?.count ?? 0 }
  private(set) var guideVisits = 0, starredVisits = 0, guideRestaurants = 0
  private(set) var awards = [String: [AwardRestaurant]]()

  private struct Locality {
    let display: String
    let country: String?

    // Old and current editions use different names for the same destinations.
    private static let aliases = [
      "usa": "United States", "uk": "United Kingdom", "republic of ireland": "Ireland",
      "czech republic": "Czechia", "the philippines": "Philippines",
      "principality of monaco": "Monaco", "china mainland": "Chinese Mainland",
      "hong kong sar china": "Hong Kong SAR", "taiwan": "Taiwan Region",
    ]
    private static let cityCountries = [
      "Singapore": "Singapore", "Monaco": "Monaco", "Luxembourg": "Luxembourg",
      "Dubai": "United Arab Emirates", "Abu Dhabi": "United Arab Emirates", "Macau": "Macau SAR",
    ]

    init?(_ location: String) {
      let parts = location.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      guard let city = parts.first, city.contains(where: \.isLetter) else { return nil }
      if parts.count > 1, let last = parts.last, !last.contains(where: \.isNumber) {
        country = Self.aliases[last.lowercased()] ?? last
      } else {
        country = Self.cityCountries[city]
      }
      display = country.flatMap { city == $0 ? nil : city + ", " + $0 } ?? city
    }
  }

  enum Distinction: String, CaseIterable {
    case three = "3 Stars", two = "2 Stars", one = "1 Star", bib = "Bib Gourmand", selected = "Selected"
  }

  private struct Award {
    let stars: Int
    let bucket: Distinction?
    let isGreen: Bool

    init(_ award: String) {
      stars = JournalPlace.stars(award)
      bucket = switch stars {
      case 3: .three
      case 2: .two
      case 1: .one
      case _ where award.localizedCaseInsensitiveContains("bib"): .bib
      case _ where award.localizedCaseInsensitiveContains("selected"): .selected
      default: nil
      }
      isGreen = award.localizedCaseInsensitiveContains("Green Star")
    }
  }

  private struct Place {
    let name: String?
    let latitude, longitude: Double
    let location, cuisine: String
    var visits = 0, photos = 0
    var lastVisit = -Double.infinity
    var awards = [String: Int]()
    private var fallbackAwards = [Int: String]()

    mutating func record(_ row: SQLRow, photoCount: Int, year: Int, fallback: () -> String) {
      visits += 1
      photos += photoCount
      lastVisit = max(lastVisit, row.double("startTime") ?? -.infinity)
      if let saved = row.string("awardAtVisit") {
        awards[saved, default: 0] += 1
      } else {
        // Resolve legacy visits once per restaurant and year without changing the journal.
        let award = fallbackAwards[year] ?? fallback()
        fallbackAwards[year] = award
        if !award.isEmpty { awards[award, default: 0] += 1 }
      }
    }

    init(_ row: SQLRow) {
      name = row.string("name")
      latitude = row.double("latitude") ?? .nan
      longitude = row.double("longitude") ?? .nan
      location = row.string("location")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      cuisine = row.string("cuisine")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }
  }

  // Keep the first spelling in restaurant ID order while counting tags case-insensitively.
  private struct Ranking {
    private var entries = [String: Ranked]()

    mutating func add(_ label: String, _ visits: Int) {
      entries[label.lowercased(), default: Ranked(label: label, count: 0)].count += visits
    }

    func summarize(limit: Int) -> ([String: Int], [Ranked]) {
      let sorted = entries.values.sorted { (-$0.count, $0.label) < (-$1.count, $1.label) }
      return (Dictionary(sorted.map { ($0.label, $0.count) }, uniquingKeysWith: +), Array(sorted.prefix(limit)))
    }
  }

  static func load(_ db: SQLiteConnection, year: Int?) throws -> Self {
    var result = Self()
    var calendar = VisitCalendar()
    let (period, params) = periodFilter(year)
    var dayCounts = [DateComponents: Int]()
    var places = [String: Place]()
    var yearCounts = [Int: Int]()
    var yearlyPlaces = [Int: [String: Int]]()
    try db.forEach(
      """
      SELECT v.id,v.startTime,v.centerLat,v.centerLon,v.calendarEventIsAllDay,v.photoCount,
             v.restaurantId restaurantID,coalesce(r.name,m.name) name,r.latitude,r.longitude,
             coalesce(nullif(trim(r.cuisine),''),m.cuisine) cuisine,m.location,
             nullif(trim(v.awardAtVisit),'') awardAtVisit,m.award
      FROM visits v LEFT JOIN restaurants r ON v.restaurantId=r.id
      LEFT JOIN michelin_restaurants m ON m.id=v.restaurantId
      WHERE v.status='confirmed' \(period)
      """, params
    ) { row in
      if result.count.isMultiple(of: 256) { try Task.checkCancellation() }
      var day = calendar.components(row)
      guard let y = day.year, year == nil || year == y else { return }
      if let hour = day.hour, row.int("calendarEventIsAllDay") != 1, row.string("id")?.hasPrefix("manual-") != true {
        result.recordHour(hour)
      }
      day.hour = nil
      dayCounts[day, default: 0] += 1
      yearCounts[y, default: 0] += 1
      result.count += 1
      let photos = row.int("photoCount") ?? 0
      result.photos += photos
      guard let id = row.string("restaurantID"), !id.isEmpty else { return }
      yearlyPlaces[y, default: [:]][id, default: 0] += 1
      places[id, default: Place(row)].record(row, photoCount: photos, year: y) {
        if case .text(let historical) = try? JournalWrite.award(db, restaurantID: id, year: y) {
          return historical
        }
        return row.string("award") ?? ""
      }
    }
    result.summarizeDays(dayCounts)
    result.summarizeRestaurants(places)
    for (year, visits) in yearCounts {
      let frequencies = yearlyPlaces[year] ?? [:]
      let top = frequencies.lazy.compactMap { id, visits in
        result.restaurants[id].map { (id: id, name: $0.name, visits: visits) }
      }.min { (-$0.visits, $0.id) < (-$1.visits, $1.id) }
      result.years[year] = Year(visits: visits, restaurantCount: frequencies.count, top: top)
    }
    return result
  }

  private mutating func summarizeRestaurants(_ places: [String: Place]) {
    uniqueRestaurants = places.count
    var city = Ranking(), country = Ranking(), cuisine = Ranking()
    var awardTypes = [String: Award]()
    // Iterate in ID order so ties in yearly and overall favorites resolve the same way.
    for (id, place) in places.sorted(by: { $0.key < $1.key }) {
      returningVisits += place.visits - 1
      if let name = place.name {
        let destination = Destination(
          id: id, name: name, latitude: place.latitude, longitude: place.longitude,
          count: place.visits)
        restaurants[id] = destination
        if destination.isMapPoint { pins.append(destination) }
        if place.visits > (favorite?.count ?? 1) { favorite = destination }
        if place.photos > maxPhotos { photoLeader = Ranked(label: name, count: place.photos) }
      }
      if let locality = Locality(place.location) {
        restaurantsWithCity += 1
        city.add(locality.display, place.visits)
        if let name = locality.country { country.add(name, place.visits) }
      }
      var tags = Set<String>()
      for part in place.cuisine.split(separator: ",") {
        let label = part.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, tags.insert(label.lowercased()).inserted else { continue }
        cuisine.add(label, place.visits)
      }
      addAwards(id: id, place: place, types: &awardTypes)
    }
    pins.sort { (-$0.count, $0.name, $0.id) < (-$1.count, $1.name, $1.id) }
    (cities, topCities) = city.summarize(limit: 10)
    (countries, topCountries) = country.summarize(limit: 5)
    (cuisines, topCuisines) = cuisine.summarize(limit: 5)
    for bucket in awards.keys {
      awards[bucket]?.sort {
        (-$0.visitCount, -$0.lastVisit, $0.name, $0.id) < (-$1.visitCount, -$1.lastVisit, $1.name, $1.id)
      }
    }
  }

  // The same restaurant can appear at different ratings. Each visit contributes
  // stars once, while each expanded row also shows the full period's visit count.
  private mutating func addAwards(id: String, place: Place, types: inout [String: Award]) {
    guard !place.awards.isEmpty else { return }
    var counts = [Distinction: Int]()
    var isGreen = false
    for (award, count) in place.awards {
      let category = types[award] ?? Award(award)
      types[award] = category
      if let bucket = category.bucket { counts[bucket, default: 0] += count }
      isGreen = isGreen || category.isGreen
      guideVisits += count
      if category.stars > 0 { starredVisits += count }
      stars += category.stars * count
    }
    guideRestaurants += 1
    if isGreen { green += 1 }
    let city = place.location.split(separator: ",").first.map(String.init) ?? ""
    let subtitle = [place.cuisine, city].filter { !$0.isEmpty }.joined(separator: " • ")
    for (bucket, visits) in counts {
      awards[bucket.rawValue, default: []].append(AwardRestaurant(
        id: id, name: place.name ?? "Unknown restaurant", subtitle: subtitle,
        visitCount: place.visits, visitsAtAward: visits, lastVisit: place.lastVisit))
    }
  }
}
