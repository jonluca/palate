import MapKit

/// MapKit work runs only for visible priority cards or an open detail screen.
@MainActor final class JournalNearby {
  static let shared = JournalNearby()
  private var cache = [String: (Date, [JournalPlace])]()
  private var running = [String: Task<[JournalPlace], Error>]()

  func places(latitude: Double, longitude: Double) async throws -> [JournalPlace] {
    let key = String(
      format: "%.5f,%.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    if let value = cache[key], Date().timeIntervalSince(value.0) < 900 { return value.1 }
    if let work = running[key] { return try await work.value }
    let work = Task {
      let center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
      let region = MKCoordinateRegion(
        center: center, latitudinalMeters: 400, longitudinalMeters: 400)
      let request = MKLocalPointsOfInterestRequest(coordinateRegion: region)
      request.pointOfInterestFilter = .init(including: [
        .restaurant, .cafe, .bakery, .foodMarket, .brewery, .winery,
      ])
      let response = try await MKLocalSearch(request: request).start()
      let location = CLLocation(latitude: latitude, longitude: longitude)
      var seen = Set<String>()
      return response.mapItems.compactMap { item -> JournalPlace? in
        guard item.name != nil else { return nil }
        var place = JournalPlace(mapItem: item)
        place.suggestedDistance = location.distance(from: place.mapLocation)
        return seen.insert(place.id).inserted ? place : nil
      }
    }
    running[key] = work
    defer { running[key] = nil }
    let places = try await work.value
    if cache.count >= 100, let oldest = cache.min(by: { $0.value.0 < $1.value.0 })?.key {
      cache.removeValue(forKey: oldest)
    }
    cache[key] = (.now, places)
    return places
  }

  struct Options {
    let places: [JournalPlace]
    let recommended: JournalPlace?
  }

  static func options(guide: [JournalPlace], maps: [JournalPlace], visit: JournalVisit) -> Options {
    let center = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    let guideNames = Set(guide.map { CalendarNameNormalizer.normalize($0.name) })
    let extra = maps.filter { item in
      !guideNames.contains(CalendarNameNormalizer.normalize(item.name))
        && !guide.contains { place in
          let dy = (place.latitude - item.latitude) * 111_000
          let dx = (place.longitude - item.longitude) * 111_000 * cos(place.latitude * .pi / 180)
          return hypot(dx, dy) < 30
        }
    }
    let event = visit.event
    let cleaned = event.map(CalendarTitleCleaner.cleanEventTitle) ?? ""
    let ranked = (guide + extra).map { place in
      let exact =
        event.map {
          CalendarRestaurantNameMatcher.isExactMatch(calendarTitle: $0, restaurantName: place.name)
        } ?? false
      let fuzzy =
        !cleaned.isEmpty && CalendarRestaurantNameMatcher.isFuzzyMatch(place.name, cleaned)
      return (
        place: place, exact: exact, fuzzy: fuzzy, guide: place.id.hasPrefix("michelin-"),
        distance: place.suggestedDistance ?? center.distance(from: place.mapLocation)
      )
    }.sorted { lhs, rhs in
      if lhs.fuzzy != rhs.fuzzy { return lhs.fuzzy }
      if lhs.fuzzy && lhs.guide != rhs.guide { return lhs.guide }
      return lhs.distance < rhs.distance
    }
    let exact = ranked.filter { $0.exact }.min { $0.distance < $1.distance }
    let recommended =
      exact?.place ?? ranked.first(where: { $0.fuzzy })?.place
      ?? ranked.first(where: { $0.place.id == visit.suggestedID })?.place
    return Options(places: ranked.map { $0.place }, recommended: recommended)
  }
}
