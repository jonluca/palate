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

  static func locality(_ location: CLLocation) async -> String? {
    if #available(iOS 26, macOS 26, *) {
      guard let request = MKReverseGeocodingRequest(location: location),
        let item = try? await request.mapItems.first else { return nil }
      return item.addressRepresentations?.cityWithContext ?? item.address?.shortAddress
        ?? item.addressRepresentations?.regionName
    } else {
      guard let mark = try? await CLGeocoder().reverseGeocodeLocation(location).first else { return nil }
      let parts = [
        mark.subAdministrativeArea ?? mark.thoroughfare ?? mark.subLocality,
        mark.locality ?? mark.administrativeArea,
      ].compactMap { $0 }.filter { !$0.isEmpty }
      return parts.isEmpty ? mark.country : parts.joined(separator: ", ")
    }
  }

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

  struct Options: Sendable {
    let places: [JournalPlace]
    let recommended: JournalPlace?
  }

  // Names written entirely in scripts the matcher strips still have distinct identities.
  nonisolated static func nameKey(_ name: String) -> String {
    let normalized = CalendarMatchName.restaurant(name).fuzzy
    return normalized.isEmpty ? "literal:" + name.lowercased() : "normalized:" + normalized
  }

  nonisolated static func extraPlaces(_ maps: [JournalPlace], near guide: [JournalPlace]) -> [JournalPlace] {
    guard !maps.isEmpty else { return [] }
    let names = Set(guide.map { nameKey($0.name) })
    return maps.filter { item in
      !names.contains(nameKey(item.name)) && !guide.contains { distance($0, item) < 30 }
    }
  }

  private nonisolated static func distance(_ a: JournalPlace, _ b: JournalPlace) -> Double {
    SQLiteConnection.meters(a.latitude, a.longitude, b.latitude, b.longitude)
  }

  // A remote search can find another branch, even in a different country. Only
  // substitute a same-name Michelin result if it is near the actual map pin.
  nonisolated static func preferGuide(_ guide: [JournalPlace], for results: [JournalPlace]) -> [JournalPlace] {
    let byName = Dictionary(grouping: guide.filter { $0.id.hasPrefix("michelin-") }) { nameKey($0.name) }
    var seen = Set<String>()
    return results.compactMap { place in
      let candidates = byName[nameKey(place.name)] ?? []
      let closest = candidates.min { distance($0, place) < distance($1, place) }
      let chosen = closest.flatMap { distance($0, place) <= 200 ? $0 : nil } ?? place
      return seen.insert(chosen.id).inserted ? chosen : nil
    }
  }

  nonisolated static func options(guide: [JournalPlace], maps: [JournalPlace], visit: JournalVisit)
    -> Options
  {
    guard !guide.isEmpty || !maps.isEmpty else { return Options(places: [], recommended: nil) }
    let center = CLLocation(latitude: visit.latitude, longitude: visit.longitude)
    let guideIDs = Set(guide.map(\.id))
    let extra = extraPlaces(maps, near: guide)
    let event = visit.event.flatMap { $0.isEmpty ? nil : CalendarMatchName.event($0) }
    let ranked = (guide + extra).map { place in
      var exact = false
      var fuzzy = false
      if let event {
        let name = CalendarMatchName.restaurant(place.name)
        exact = event.matchesExactly(name)
        fuzzy = event.matchesFuzzily(name)
      }
      return (
        place: place, exact: exact, fuzzy: fuzzy, guide: guideIDs.contains(place.id),
        distance: place.suggestedDistance ?? center.distance(from: place.mapLocation)
      )
    }.sorted { lhs, rhs in
      if lhs.fuzzy != rhs.fuzzy { return lhs.fuzzy }
      if lhs.fuzzy && lhs.guide != rhs.guide { return lhs.guide }
      return lhs.distance < rhs.distance
    }
    let exact = ranked.lazy.filter { $0.exact }.min { $0.distance < $1.distance }
    let recommended =
      exact?.place ?? ranked.first(where: { $0.fuzzy })?.place
      ?? ranked.first(where: { $0.place.id == visit.suggestedID })?.place
    return Options(places: ranked.map { $0.place }, recommended: recommended)
  }
}
