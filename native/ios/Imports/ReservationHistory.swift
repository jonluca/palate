import Foundation
import MapKit

enum ReservationHistory {
  private struct Place: Sendable {
    let latitude, longitude: Double
    let address: String?
    let zone: TimeZone?
  }

  private static func places(_ requests: Set<String>) async -> [String: Place] {
    await withTaskGroup(of: (String, Place?).self, returning: [String: Place].self) { group in
      var queries = requests.makeIterator()
      var result: [String: Place] = [:]
      func enqueue(_ query: String) {
        group.addTask {
          let request = MKLocalSearch.Request()
          request.naturalLanguageQuery = query
          request.resultTypes = .pointOfInterest
          let search = MKLocalSearch(request: request)
          guard let item = try? await search.start().mapItems.first else { return (query, nil) }
          let (coordinate, address, _) = item.journalLocation
          return (query, Place(
            latitude: coordinate.latitude, longitude: coordinate.longitude,
            address: address, zone: item.timeZone))
        }
      }
      for _ in 0..<min(requests.count, 4) { if let query = queries.next() { enqueue(query) } }
      while let (query, match) = await group.next() {
        result[query] = match
        if !Task.isCancelled, let next = queries.next() { enqueue(next) }
      }
      return result
    }
  }

  struct Review: Sendable {
    var rows: [ProviderBooking] = []
    var confirmed = 0
    var dismissed = 0
    var invalid = 0
    mutating func skip(_ reason: ReservationImport.Exclusion) {
      switch reason {
      case .confirmed: confirmed += 1
      case .dismissed: dismissed += 1
      }
    }
  }

  static func review(
    _ rows: [ProviderBooking], in database: PalateDatabase, guide: ReservationGuideReader
  ) async throws
    -> Review
  {
    let first = try await database.read { db -> Review in
      var first = Review()
      var sourceIDs = Set<String>()
      var distinct: [String: ProviderBooking] = [:]
      for row in rows where sourceIDs.insert(row.sourceEventId).inserted {
        try Task.checkCancellation()
        let fingerprint = row.fingerprint
        if let previous = distinct[fingerprint] {
          func score(_ b: ProviderBooking) -> Int {
            (b.located ? 8 : 0) + (b.address == nil ? 0 : 4) + (b.website == nil ? 0 : 2)
              + (b.partySize == nil ? 0 : 1)
          }
          if score(previous) >= score(row) { continue }
        }
        distinct[fingerprint] = row
      }
      let unlocated = Set(
        distinct.values.lazy.filter { !$0.located }.compactMap { placeKey($0.restaurantName) })
      var known: [String: Place] = [:]
      var ambiguous = Set<String>()
      if !unlocated.isEmpty {
        try db.forEach("SELECT name,latitude,longitude,address FROM restaurants") { record in
          guard let name = record.string("name") else { return }
          guard let key = placeKey(name), unlocated.contains(key),
            let lat = record.double("latitude"),
            let lon = record.double("longitude")
          else { return }
          if let other = known[key],
            abs(other.latitude - lat) > 0.0001 || abs(other.longitude - lon) > 0.0001
          {
            ambiguous.insert(key)
          }
          known[key] = Place(
            latitude: lat, longitude: lon, address: record.string("address"), zone: nil)
        }
      }
      first.rows = try distinct.values.compactMap { row in
        var booking = row
        if !booking.located, let key = placeKey(booking.restaurantName), let place = known[key],
          !ambiguous.contains(key)
        {
          booking.latitude = place.latitude
          booking.longitude = place.longitude
          booking.address = booking.address ?? place.address
        }
        if booking.localStart == nil, let reason = try ReservationImport.exclusion(booking, db: db)
        {
          first.skip(reason)
          return nil
        }
        return booking
      }
      return first
    }
    let seen = first.rows
    func query(_ row: ProviderBooking) -> String {
      [row.restaurantName, row.address].compactMap { $0 }.joined(separator: " ")
    }
    try Task.checkCancellation()
    let searched = await places(Set(seen.lazy.filter { !$0.located }.map(query)))
    try Task.checkCancellation()
    let located = seen.map { booking -> (booking: ProviderBooking, zone: TimeZone?) in
      guard !booking.located, let result = searched[query(booking)] else { return (booking, nil) }
      var item = booking
      item.latitude = result.latitude
      item.longitude = result.longitude
      item.address = item.address ?? result.address
      return (item, result.zone)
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
        if let local = row.localStart, row.located, let lat = row.latitude, let lon = row.longitude
        {
          guard let zone = zone ?? JournalTimeZone.find(latitude: lat, longitude: lon),
            let date = ReservationFields.instant(local, in: zone)
          else {
            review.invalid += 1
            return nil
          }
          let duration = row.endTime - row.startTime
          row.startTime = date.timeIntervalSince1970 * 1000
          row.endTime = row.startTime + duration
        }
        if row.startTime > now && (row.located || row.localStart == nil) {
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
    let unresolved = Set(
      located.lazy.filter { !$0.booking.located }.compactMap { placeKey($0.booking.restaurantName) })
    if unresolved.isEmpty { return try await database.read { try finish($0, [:]) } }
    guard let url = await database.databaseURL else { throw StorageError("Journal unavailable.") }
    return try await guide.read(
      unresolved, from: database, url: url, finish: finish)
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
