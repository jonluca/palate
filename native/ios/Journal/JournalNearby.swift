import MapKit

/// MapKit work runs only for visible priority cards or an open detail screen.
@MainActor final class JournalNearby {
  static let shared = JournalNearby()
  private struct Coordinate: Hashable {
    let latitude: Double
    let longitude: Double
  }
  private var cache = [Coordinate: (Date, [JournalPlace])]()
  private var running = [Coordinate: Task<[JournalPlace], Error>]()

  func places(latitude: Double, longitude: Double) async throws -> [JournalPlace] {
    let center = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    guard CLLocationCoordinate2DIsValid(center) else { return [] }
    let key = Coordinate(latitude: latitude, longitude: longitude)
    if let value = cache[key], Date().timeIntervalSince(value.0) < 900 { return value.1 }
    if let work = running[key] { return try await work.value }
    let work = Task {
      let region = MKCoordinateRegion(
        center: center, latitudinalMeters: 400, longitudinalMeters: 400)
      let request = MKLocalPointsOfInterestRequest(coordinateRegion: region)
      request.pointOfInterestFilter = .init(including: [
        .restaurant, .cafe, .bakery, .foodMarket, .brewery, .winery,
      ])
      let response = try await Self.search(request)
      let location = CLLocation(latitude: latitude, longitude: longitude)
      var seen = Set<String>()
      return response.mapItems.compactMap { item -> JournalPlace? in
        guard let name = item.name, !name.isEmpty else { return nil }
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

  private static func search(_ request: MKLocalPointsOfInterestRequest) async throws
    -> MKLocalSearch.Response
  {
    for delay in [500, 1_000] {
      do { return try await MKLocalSearch(request: request).start() } catch {
        try Task.checkCancellation()
        try await Task.sleep(for: .milliseconds(delay))
      }
    }
    return try await MKLocalSearch(request: request).start()
  }

  struct Options {
    let places: [JournalPlace]
    let recommended: JournalPlace?
  }

  static func options(guide: [JournalPlace], maps: [JournalPlace], visit: JournalVisit) -> Options {
    let center = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    let guideIDs = Set(guide.map(\.id))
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
        place: place, exact: exact, fuzzy: fuzzy, guide: guideIDs.contains(place.id),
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
