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
    let checkVisits = distinct.count > 1 && distinct.values.contains { $0.localStart == nil }
    let span = checkVisits ? try ReservationImport.longestVisit(db) : .infinity
    review.rows = try distinct.values.compactMap { row in
      let booking = row.missingPlaceKey.flatMap { known[$0] }?.locating(row) ?? row
      if booking.localStart == nil, let reason = try ReservationImport.exclusion(booking, db: db, span: span) {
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
    let first = try await database.read { db in
      try db.transaction(deferred: true) { try candidates(rows, db: db) }
    }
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
      let span = located.count > 1 ? try ReservationImport.longestVisit(db) : .infinity
      var nearby = Nearby()
      review.rows = try located.compactMap { booking, zone -> ProviderBooking? in
        try Task.checkCancellation()
        var row = booking
        if row.located {
          row.match = try nearby.match(row, db: db)
        } else if let key = placeKey(row.restaurantName), let match = fallback[key] {
          row.match = match
          row.latitude = match.latitude
          row.longitude = match.longitude
        }
        guard row.resolveStart(in: zone, now: now) else {
          review.invalid += 1
          return nil
        }
        if let reason = try ReservationImport.exclusion(row, db: db, span: span, includeNearby: true) {
          review.skip(reason)
          return nil
        }
        return row
      }.sorted { $0.startTime > $1.startTime }
      return review
    }
    let unresolved = Set(located.compactMap { $0.booking.missingPlaceKey })
    if unresolved.isEmpty {
      return try await database.read { db in
        try db.transaction(deferred: true) { try finish(db, [:]) }
      }
    }
    guard let url = await database.databaseURL else { throw StorageError("Journal unavailable.") }
    return try await guide.read(unresolved, from: database, url: url, finish: finish)
  }

  static func normalized(_ name: String) -> String {
    CalendarNameNormalizer.normalize(CalendarTitleCleaner.stripComparisonAffixes(name))
  }

  // The legacy comparison alphabet excludes many writing systems. Two different names
  // that both reduce to an empty string must never supply each other's location.
  static func placeKey(_ name: String) -> String? {
    placeKey(name, normalized: normalized(name))
  }

  private static func placeKey(_ name: String, normalized key: String) -> String? {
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

  // Scoped to the current guide snapshot. Byte keys keep canonically equivalent
  // spellings separate when the legacy normalizer would treat them differently.
  private struct Nearby {
    private struct Venue: Hashable {
      let latitude, longitude: Double
      let title: Data
    }

    private var names: [Data: CalendarMatchName] = [:]
    private var matches: [Venue: ProviderBooking.Match?] = [:]

    mutating func match(_ booking: ProviderBooking, db: SQLiteConnection) throws -> ProviderBooking.Match? {
      guard let lat = booking.latitude, let lon = booking.longitude else { return nil }
      let venue = Venue(latitude: lat, longitude: lon, title: Data(booking.restaurantName.utf8))
      if let cached = matches[venue] { return cached }
      let result = try search(booking.restaurantName, lat: lat, lon: lon, db: db)
      matches[venue] = .some(result)
      return result
    }

    private mutating func search(_ title: String, lat: Double, lon: Double, db: SQLiteConnection) throws
      -> ProviderBooking.Match?
    {
      guard let key = placeKey(title) else { return nil }
      // A 1 km spherical cap spans at most asin(sin(1km/R)/cos(latitude))
      // longitude either side. Use the full range at the poles and date line.
      let radians = Double.pi / 180
      let width = asin(min(1, sin(1_000.0 / 6_371_000) / cos(lat * radians))) / radians + 0.000001
      let wraps = abs(lon) + width >= 180 || abs(lat) > 89.99
      let rows = try db.rows(
        """
        SELECT m.rowid,m.name,palate_distance(?1,?2,m.latitude,m.longitude) distance
        FROM michelin_restaurant_spatial_index s CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
        WHERE s.minimumLatitude<=?1+0.0091 AND s.maximumLatitude>=?1-0.0091 AND distance<=1000
          AND m.id IS NOT NULL
          AND s.minimumLongitude<=?3 AND s.maximumLongitude>=?4
          AND m.datasetVersion IN ((SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
            'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
        ORDER BY distance,m.rowid
        """, [.real(lat), .real(lon), .real(wraps ? 180 : lon + width), .real(wraps ? -180 : lon - width)])
      guard let winner = choose(rows, title: title, key: key) else { return nil }
      return try db.first(
        "SELECT id,name,latitude,longitude,address,cuisine,award,? distance FROM michelin_restaurants WHERE rowid=?",
        [winner["distance"], winner["rowid"]]).flatMap(guideMatch)
    }

    private mutating func choose(_ rows: [SQLRow], title: String, key: String) -> SQLRow? {
      var close: [(SQLRow, CalendarMatchName)] = []
      for row in rows {
        guard let value = row.string("name") else { continue }
        let bytes = Data(value.utf8)
        let name = names[bytes] ?? CalendarMatchName(value)
        names[bytes] = name
        if placeKey(value, normalized: name.exact) == key { return row }
        if (row.double("distance") ?? .infinity) <= 250 { close.append((row, name)) }
      }
      guard !key.hasPrefix("="), !close.isEmpty else { return nil }
      // Exact title matching cleans event affixes. Fuzzy matching uses the raw title.
      let event = CalendarMatchName(eventTitle: title)
      let fuzzy = CalendarMatchName(title)
      return close.first { event.matchesExactly($0.1) || fuzzy.matchesFuzzily($0.1) }?.0
    }
  }
}
