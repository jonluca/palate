import Foundation

extension PalateCalendar {
  func candidates(store: PalateStore) async throws -> [CalendarCandidate] {
    guard Self.authorized else { return [] }
    let key = context + ":" + String(await store.revision)
    if let cache = matchesCache, cache.key == key, Date.now.timeIntervalSince(cache.date) < 300 {
      return cache.value
    }
    let now = Date.now.timeIntervalSince1970 * 1000
    let recent = records(start: now - 1000 * 86_400_000, end: now)
      .filter { $0.startDateMs <= now }
      .sorted { $0.startDateMs > $1.startDateMs }
    guard !recent.isEmpty else {
      matchesCache = (key, .now, [])
      return []
    }
    let prepared = recent.map { event in
      (
        event,
        CalendarNameNormalizer.normalize(
          CalendarTitleCleaner.stripComparisonAffixes(
            CalendarTitleCleaner.cleanEventTitle(event.title)))
      )
    }.filter { $0.1.count >= 3 }
    let names = Set(prepared.map { $0.1 })
    let version = try await store.database.catalogVersion()
    if nameIndex?.version != version {
      let rows = try await store.database.read { db in
        try db.rows(
          "SELECT id,name FROM michelin_restaurants WHERE datasetVersion IN (?,?) ORDER BY rowid",
          [.text(version), .text("historical-" + version)])
      }
      var index: [String: [String]] = [:]
      for row in rows {
        try Task.checkCancellation()
        guard let id = row.string("id"), let name = row.string("name") else { continue }
        let key = CalendarNameNormalizer.normalize(
          CalendarTitleCleaner.stripComparisonAffixes(name))
        index[key, default: []].append(id)
      }
      nameIndex = (version, index)
    }
    let requested = names.flatMap { nameIndex?.names[$0] ?? [] }
    let identifiers = String(decoding: try JSONEncoder().encode(requested), as: UTF8.self)
    let result = try await store.database.read { db -> [CalendarCandidate] in
      let excluded = Set(
        try db.rows(
          "SELECT calendarEventId id FROM dismissed_calendar_events UNION SELECT calendarEventId FROM visits WHERE calendarEventId IS NOT NULL"
        ).compactMap { $0.string("id") })
      var guide: [String: [CalendarCandidate.Restaurant]] = [:]
      try db.forEach(
        "SELECT m.id,m.name,m.location,m.address,m.award,m.cuisine FROM json_each(?) wanted JOIN michelin_restaurants m ON m.id=wanted.value ORDER BY m.rowid",
        [.text(identifiers)]
      ) { row in
        guard let id = row.string("id"), let name = row.string("name") else { return }
        let normalized = CalendarNameNormalizer.normalize(
          CalendarTitleCleaner.stripComparisonAffixes(name))
        if names.contains(normalized) {
          guide[normalized, default: []].append(
            .init(
              id: id, name: name, location: row.string("location") ?? "",
              address: row.string("address") ?? "", award: row.string("award") ?? "",
              cuisine: row.string("cuisine") ?? ""))
        }
      }
      var lastStart: [String: Double] = [:]
      var results: [CalendarCandidate] = []
      for (event, name) in prepared {
        guard !excluded.contains(event.id), var restaurants = guide[name],
          event.endDateMs <= (lastStart[name] ?? .infinity)
        else { continue }
        guard
          try !restaurants.contains(where: {
            try Self.hasVisit(db, restaurant: $0.id, time: event.startDateMs)
          })
        else { continue }
        let address = CalendarNameNormalizer.normalize(event.location ?? "")
        func score(_ restaurant: CalendarCandidate.Restaurant) -> Int {
          guard !address.isEmpty else { return 0 }
          func includes(_ value: String) -> Bool {
            let field = CalendarNameNormalizer.normalize(value)
            return !field.isEmpty && (field.contains(address) || address.contains(field))
          }
          return (includes(restaurant.address) ? 2 : 0) + (includes(restaurant.location) ? 1 : 0)
        }
        restaurants.sort { score($0) > score($1) }
        lastStart[name] = event.startDateMs
        results.append(.init(event: event, restaurants: restaurants))
      }
      return results
    }
    matchesCache = (key, .now, result)
    return result
  }

  private static func hasVisit(_ db: SQLiteConnection, restaurant: String, time: Double) throws
    -> Bool
  {
    try !db.rows(
      """
      SELECT 1 FROM visits v WHERE v.status='confirmed' AND v.startTime BETWEEN ? AND ?
      AND (v.restaurantId=? OR EXISTS (SELECT 1 FROM visit_suggested_restaurants s WHERE s.visitId=v.id AND s.restaurantId=?)) LIMIT 1
      """,
      [.real(time - 86_400_000), .real(time + 86_400_000), .text(restaurant), .text(restaurant)]
    ).isEmpty
  }

  func accept(_ choices: [(CalendarCandidate, String)], store: PalateStore) async throws -> Int {
    let count = try await store.database.write { db in
      var count = 0
      for (candidate, selection) in choices {
        let e = candidate.event
        guard candidate.restaurants.contains(where: { $0.id == selection }),
          try !candidate.restaurants.contains(where: {
            try Self.hasVisit(db, restaurant: $0.id, time: e.startDateMs)
          }),
          try db.rows(
            "SELECT calendarEventId FROM visits WHERE calendarEventId=? UNION SELECT calendarEventId FROM dismissed_calendar_events WHERE calendarEventId=?",
            [.text(e.id), .text(e.id)]
          ).isEmpty
        else { continue }
        try db.execute(
          "INSERT OR IGNORE INTO restaurants(id,name,latitude,longitude,address,cuisine) SELECT id,name,latitude,longitude,address,cuisine FROM michelin_restaurants WHERE id=?",
          [.text(selection)])
        let id = "cal-\(e.id)-\(Int(e.startDateMs / 3_600_000))"
        let inserted = try db.rows(
          """
          INSERT OR IGNORE INTO visits(id,restaurantId,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,calendarEventId,calendarEventTitle,calendarEventLocation,calendarEventIsAllDay,updatedAt)
          SELECT ?,id,id,'confirmed',?,?,latitude,longitude,?,?,?,0,? FROM michelin_restaurants WHERE id=? RETURNING id
          """,
          [
            .text(id), .real(e.startDateMs), .real(e.endDateMs), .text(e.id), .text(e.title),
            e.location.map(SQLValue.text) ?? .null, .real(Date.now.timeIntervalSince1970 * 1000),
            .text(selection),
          ])
        if !inserted.isEmpty {
          try db.execute(
            "INSERT OR REPLACE INTO visit_suggested_restaurants(visitId,restaurantId,distance) VALUES (?,?,0)",
            [.text(id), .text(selection)])
          count += 1
        }
      }
      return count
    }
    await store.changed()
    return count
  }

  func dismiss(_ id: String, store: PalateStore) async throws {
    try await store.database.write { db in
      try db.execute(
        "INSERT OR IGNORE INTO dismissed_calendar_events VALUES (?,?)",
        [.text(id), .real(Date.now.timeIntervalSince1970 * 1000)])
    }
    await store.changed()
  }
}
