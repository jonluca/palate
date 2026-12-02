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
          return (
            query,
            Place(
              latitude: item.placemark.coordinate.latitude,
              longitude: item.placemark.coordinate.longitude,
              address: item.placemark.title, zone: item.timeZone)
          )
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

  static func review(_ rows: [ProviderBooking], in database: PalateDatabase) async throws
    -> [ProviderBooking]
  {
    let seen = try await database.read { db -> [ProviderBooking] in
      var sourceIDs = Set<String>()
      var distinct: [String: ProviderBooking] = [:]
      for row in rows where sourceIDs.insert(row.sourceEventId).inserted {
        if let previous = distinct[row.fingerprint] {
          func score(_ b: ProviderBooking) -> Int {
            (b.located ? 8 : 0) + (b.address == nil ? 0 : 4) + (b.website == nil ? 0 : 2)
              + (b.partySize == nil ? 0 : 1)
          }
          if score(previous) >= score(row) { continue }
        }
        distinct[row.fingerprint] = row
      }
      let unlocated = Set(
        distinct.values.filter { !$0.located }.map { normalized($0.restaurantName) })
      var known: [String: Place] = [:]
      var ambiguous = Set<String>()
      if !unlocated.isEmpty {
        try db.forEach("SELECT name,latitude,longitude,address FROM restaurants") { record in
          guard let name = record.string("name") else { return }
          let key = normalized(name)
          guard unlocated.contains(key), let lat = record.double("latitude"),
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
      return try distinct.values.compactMap { row in
        var booking = row
        let key = normalized(booking.restaurantName)
        if !booking.located, let place = known[key], !ambiguous.contains(key) {
          booking.latitude = place.latitude
          booking.longitude = place.longitude
          booking.address = booking.address ?? place.address
        }
        if booking.localStart == nil, try ReservationImport.excluded(booking, db: db) { return nil }
        return booking
      }
    }
    func query(_ row: ProviderBooking) -> String {
      [row.restaurantName, row.address].compactMap { $0 }.joined(separator: " ")
    }
    let searched = await places(Set(seen.filter { !$0.located }.map(query)))
    try Task.checkCancellation()
    let zones = Dictionary(
      uniqueKeysWithValues: seen.compactMap { booking in
        searched[query(booking)]?.zone.map { (booking.id, $0) }
      })
    let located = seen.map { booking -> ProviderBooking in
      var item = booking
      if let result = searched[query(item)] {
        if !item.located {
          item.latitude = result.latitude
          item.longitude = result.longitude
          item.address = item.address ?? result.address
        }
      }
      return item
    }
    return try await database.read { db in
      let names = Set(located.filter { !$0.located }.map { normalized($0.restaurantName) })
      var fallback: [String: [ProviderBooking.Match]] = [:]
      if !names.isEmpty {
        try db.forEach(
          """
          SELECT id,name,latitude,longitude,address,cuisine,award,0 distance FROM michelin_restaurants
          WHERE datasetVersion IN ((SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
            'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
          """
        ) { row in
          guard let name = row.string("name") else { return }
          let key = normalized(name)
          if names.contains(key), let match = guideMatch(row) {
            fallback[key, default: []].append(match)
          }
        }
      }
      return try located.compactMap { booking -> ProviderBooking? in
        var row = booking
        if row.located {
          row.match = try nearby(row, db: db)
        } else if let candidates = fallback[normalized(row.restaurantName)], candidates.count == 1,
          let match = candidates.first
        {
          row.match = match
          row.latitude = match.latitude
          row.longitude = match.longitude
        }
        if let local = row.localStart, row.located, let lat = row.latitude, let lon = row.longitude
        {
          let zone =
            zones[booking.id] ?? JournalTimeZone.find(latitude: lat, longitude: lon)
          guard let zone, let date = ReservationFields.instant(local, in: zone) else { return nil }
          let duration = row.endTime - row.startTime
          row.startTime = date.timeIntervalSince1970 * 1000
          row.endTime = row.startTime + duration
        }
        if try ReservationImport.excluded(row, db: db) { return nil }
        if try ReservationImport.bestOverlap(row, db: db, confirmedOnly: true) != nil { return nil }
        return row
      }.sorted { $0.startTime > $1.startTime }
    }
  }

  static func normalized(_ name: String) -> String {
    CalendarNameNormalizer.normalize(CalendarTitleCleaner.stripComparisonAffixes(name))
  }

  private static func guideMatch(_ row: SQLRow) -> ProviderBooking.Match? {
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
    guard let lat = booking.latitude, let lon = booking.longitude else { return nil }
    let matched = try db.rows(
      """
      SELECT m.*, palate_distance(?1,?2,m.latitude,m.longitude) distance
      FROM michelin_restaurant_spatial_index s CROSS JOIN michelin_restaurants m ON m.rowid=s.restaurantRowId
      WHERE s.minimumLatitude<=?1+0.0091 AND s.maximumLatitude>=?1-0.0091 AND distance<=1000
      AND m.datasetVersion IN ((SELECT value FROM app_metadata WHERE key='michelin_dataset_version'),
        'historical-'||(SELECT value FROM app_metadata WHERE key='michelin_dataset_version'))
      ORDER BY distance,m.rowid
      """, [.real(lat), .real(lon)]
    ).compactMap(guideMatch)
    let key = normalized(booking.restaurantName)
    if let exact = matched.first(where: { normalized($0.name) == key }) { return exact }
    return matched.first {
      $0.distance <= 250
        && (CalendarRestaurantNameMatcher.isExactMatch(
          calendarTitle: booking.restaurantName, restaurantName: $0.name)
          || CalendarRestaurantNameMatcher.isFuzzyMatch(booking.restaurantName, $0.name))
    }
  }
}
