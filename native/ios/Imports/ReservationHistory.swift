import Foundation
import MapKit

enum ReservationHistory {
  private struct Place: Sendable {
    let latitude, longitude: Double
    let address: String?
    var zone: TimeZone?

    func locating(_ booking: ProviderBooking) -> ProviderBooking {
      var row = booking
      row.latitude = latitude
      row.longitude = longitude
      row.address = row.address ?? address
      return row
    }
  }

  /// Bound both MapKit searches and booking detail requests to four at a time.
  static func lookUp<Input: Sendable, Output: Sendable>(
    _ inputs: some Sequence<Input>, using fetch: @escaping @Sendable (Input) async throws -> Output?
  ) async throws -> [Output] {
    try await withThrowingTaskGroup(of: Output?.self) { group in
      var remaining = inputs.makeIterator()
      func enqueue() {
        if let item = remaining.next() { group.addTask { try await fetch(item) } }
      }
      for _ in 0..<4 { enqueue() }
      var results: [Output] = []
      for try await value in group {
        try Task.checkCancellation()
        if let value { results.append(value) }
        enqueue()
      }
      return results
    }
  }

  private static func places(_ requests: Set<String>) async throws -> [String: Place] {
    let pairs = try await lookUp(requests) { query -> (String, Place)? in
      let request = MKLocalSearch.Request()
      request.naturalLanguageQuery = query
      request.resultTypes = .pointOfInterest
      guard let item = try? await MKLocalSearch(request: request).start().mapItems.first else { return nil }
      let (point, address, _) = item.journalLocation
      return (query, Place(latitude: point.latitude, longitude: point.longitude, address: address, zone: item.timeZone))
    }
    return Dictionary(uniqueKeysWithValues: pairs)
  }

  struct Review: Sendable {
    var rows: [ProviderBooking] = []
    var confirmed = 0
    var dismissed = 0
    var invalid = 0
    mutating func skip(_ reason: ReservationImport.Action) {
      switch reason {
      case .approved: confirmed += 1
      case .dismissed: dismissed += 1
      }
    }
  }

  private static func candidates(_ rows: [ProviderBooking], db: SQLiteConnection) throws -> Review {
    var review = Review()
    var ids = Set<String>()
    let distinct = try Dictionary(rows.filter { row in
      try Task.checkCancellation()
      return ids.insert(row.sourceEventId).inserted
    }.map { ($0.fingerprint, $0) }, uniquingKeysWith: { $0.completeness >= $1.completeness ? $0 : $1 })
    let requested = Set(distinct.values.compactMap(\.missingPlaceKey))
    var known: [String: Place] = [:]
    var ambiguous = Set<String>()
    if !requested.isEmpty {
      try db.forEach("SELECT name,latitude,longitude,address FROM restaurants") { record in
        guard let key = record.string("name").flatMap(placeKey), requested.contains(key),
              let lat = record.double("latitude"), let lon = record.double("longitude") else { return }
        if let other = known[key], abs(other.latitude - lat) > 0.0001 || abs(other.longitude - lon) > 0.0001 {
          ambiguous.insert(key)
        }
        known[key] = Place(latitude: lat, longitude: lon, address: record.string("address"))
      }
      for key in ambiguous { known[key] = nil }
    }
    review.rows = try distinct.values.compactMap { row in
      let booking = row.missingPlaceKey.flatMap { known[$0] }?.locating(row) ?? row
      if booking.localStart == nil, let reason = try ReservationImport.exclusion(booking, db: db) {
        review.skip(reason)
        return nil
      }
      return booking
    }
    return review
  }

  static func review(
    _ rows: [ProviderBooking], in database: PalateDatabase, guide: ReservationGuideReader
  ) async throws -> Review {
    let first = try await database.read { try candidates(rows, db: $0) }
    try Task.checkCancellation()
    let searched = try await places(Set(first.rows.compactMap(\.missingPlaceQuery)))
    try Task.checkCancellation()
    let located = first.rows.map { row in
      let place = row.missingPlaceQuery.flatMap { searched[$0] }
      return (booking: place?.locating(row) ?? row, zone: place?.zone)
    }
    let finish: @Sendable (SQLiteConnection, [String: ProviderBooking.Match]) throws -> Review = {
      db, fallback in
      var review = Review(confirmed: first.confirmed, dismissed: first.dismissed)
      let now = Date.now.timeIntervalSince1970 * 1000
      review.rows = try located.compactMap { booking, zone -> ProviderBooking? in
        try Task.checkCancellation()
        var row = booking
        if row.located {
          row.match = try nearby(row, db: db)
        } else if let key = placeKey(row.restaurantName), let match = fallback[key] {
          row.match = match
          row.latitude = match.latitude
          row.longitude = match.longitude
        }
        guard row.resolveStart(in: zone, now: now) else {
          review.invalid += 1
          return nil
        }
        if let reason = try ReservationImport.exclusion(row, db: db, includeNearby: true) {
          review.skip(reason)
          return nil
        }
        return row
      }.sorted { $0.startTime > $1.startTime }
      return review
    }
    let unresolved = Set(located.compactMap { $0.booking.missingPlaceKey })
    if unresolved.isEmpty { return try await database.read { try finish($0, [:]) } }
    guard let url = await database.databaseURL else { throw StorageError("Journal unavailable.") }
    return try await guide.read(unresolved, from: database, url: url, finish: finish)
  }

  static func normalized(_ name: String) -> String {
    CalendarNameNormalizer.normalize(CalendarTitleCleaner.stripComparisonAffixes(name))
  }

  // The legacy comparison alphabet excludes many writing systems. Two different names
  // that both reduce to an empty string must never supply each other's location.
  static func placeKey(_ name: String) -> String? {
    let key = normalized(name)
    if !key.isEmpty { return key }
    let literal = name.trimmingCharacters(in: .whitespacesAndNewlines)
    // "=" is outside the normalized alphabet, keeping these literal keys disjoint.
    return literal.isEmpty ? nil : "=" + literal
  }

  static func guideMatch(_ row: SQLRow) -> ProviderBooking.Match? {
    guard let id = row.string("id"), let name = row.string("name"),
      let lat = row.double("latitude"), let lon = row.double("longitude")
    else { return nil }
    return .init(
      id: id, name: name, address: row.string("address") ?? "",
      cuisine: row.string("cuisine") ?? "",
      award: row.string("award") ?? "", latitude: lat, longitude: lon,
      distance: row.double("distance") ?? 0)
  }

  private static func nearby(_ booking: ProviderBooking, db: SQLiteConnection) throws
    -> ProviderBooking.Match?
  {
    guard let lat = booking.latitude, let lon = booking.longitude,
      let key = placeKey(booking.restaurantName) else { return nil }
    let matched = try db.rows(
      """
      SELECT m.id,m.name,m.latitude,m.longitude,m.address,m.cuisine,m.award,
        palate_distance(?1,?2,m.latitude,m.longitude) distance
      FROM michelin_restaurant_spatial_index s CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
      WHERE s.minimumLatitude<=?1+0.0091 AND s.maximumLatitude>=?1-0.0091 AND distance<=1000
      AND (abs(?1)>84 OR abs(?2)>179.9 OR (s.minimumLongitude<=?2+0.1 AND s.maximumLongitude>=?2-0.1))
      AND m.datasetVersion IN ((SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
        'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
      ORDER BY distance,m.rowid
      """, [.real(lat), .real(lon)]
    ).compactMap(guideMatch)
    if let exact = matched.first(where: { placeKey($0.name) == key }) { return exact }
    guard !key.hasPrefix("=") else { return nil }
    return matched.first {
      $0.distance <= 250
        && (CalendarRestaurantNameMatcher.isExactMatch(
          calendarTitle: booking.restaurantName, restaurantName: $0.name)
          || CalendarRestaurantNameMatcher.isFuzzyMatch(booking.restaurantName, $0.name))
    }
  }
}
