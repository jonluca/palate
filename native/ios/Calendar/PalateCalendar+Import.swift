import CryptoKit
import Foundation

extension PalateCalendar {
  func candidates(store: PalateStore, refresh: Bool = false) async throws -> [CalendarCandidate] {
    while Self.authorized {
      try Task.checkCancellation()
      let journalRevision = await store.revision
      let key = context + ":" + String(journalRevision)
      if !refresh, let cache = matchesCache, cache.key == key,
        Date.now.timeIntervalSince(cache.date) < 300
      {
        return cache.value
      }
      let result = try await readCandidates(store: store)
      try Task.checkCancellation()
      let currentRevision = await store.revision
      guard key == context + ":" + String(currentRevision) else { continue }
      guard Self.authorized else { return [] }
      matchesCache = (key, .now, result)
      return result
    }
    return []
  }

  private func readCandidates(store: PalateStore) async throws -> [CalendarCandidate] {
    let now = Date.now.timeIntervalSince1970 * 1000
    let recent = records(start: now - 1000 * 86_400_000, end: now + 86_400_000)
    let excluded = try await store.database.read { db in
      Set(
        try db.rows(
          "SELECT calendarEventId id FROM dismissed_calendar_events UNION SELECT calendarEventId FROM visits WHERE calendarEventId IS NOT NULL"
        ).compactMap { $0.string("id") })
    }
    let events = Self.deduplicate(recent.filter { !excluded.contains($0.id) })
    let prepared = events.compactMap { event -> (CalendarMatchingEvent, String)? in
      let cleaned = CalendarTitleCleaner.stripComparisonAffixes(
        CalendarTitleCleaner.cleanEventTitle(event.title))
      guard cleaned.count >= 3 else { return nil }
      let name = CalendarNameNormalizer.normalize(cleaned)
      return name.isEmpty ? nil : (event, name)
    }
    guard !prepared.isEmpty else { return [] }
    let names = Set(prepared.map { $0.1 })
    let version = try await store.database.catalogVersion()
    let index = try await guideNames(store: store, version: version)
    let requested = names.flatMap { index[$0] ?? [] }
    let identifiers = String(decoding: try JSONEncoder().encode(requested), as: UTF8.self)
    let result = try await store.database.read { db -> [CalendarCandidate] in
      var guide: [String: [CalendarCandidate.Restaurant]] = [:]
      try db.forEach(
        "SELECT m.id,m.name,m.location,m.address,m.award,m.cuisine FROM json_each(?) wanted JOIN michelin_restaurants m ON m.id=wanted.value WHERE m.datasetVersion IN (?,?) ORDER BY m.rowid",
        [.text(identifiers), .text(version), .text("historical-" + version)]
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
      var lastByRestaurant: [String: CalendarMatchingEvent] = [:]
      var results: [CalendarCandidate] = []
      for (event, name) in prepared {
        guard let matches = guide[name] else { continue }
        let restaurants = try Self.matchingRestaurants(db, event: event, restaurants: matches)
        guard let best = restaurants.first,
          lastByRestaurant[best.id].map({ !Self.overlaps($0, event) }) ?? true
        else { continue }
        lastByRestaurant[best.id] = event
        if event.startDateMs <= now {
          results.append(.init(event: event, restaurants: restaurants))
        }
      }
      return results.sorted { $0.event.startDateMs > $1.event.startDateMs }
    }
    return result
  }

  private struct SavedGuideNames: Codable {
    let key: Data
    let checksum: Data
    let compressedNames: Data
  }

  private func guideNames(store: PalateStore, version: String) async throws -> [String: [String]] {
    // Read the exact guide inputs together. A projection repair can change historical
    // membership without changing the edition. Calendar events and saved places stay out.
    let source = try await store.database.read { db in
      let json =
        try db.rows(
          """
          SELECT json_group_array(json_array(id,name)) pairs FROM (
            SELECT id,name FROM michelin_restaurants WHERE datasetVersion IN (?,?)
            AND typeof(id)='text' AND typeof(name)='text' ORDER BY rowid)
          """, [.text(version), .text("historical-" + version)]
        ).first?.string("pairs") ?? "[]"
      return Data(json.utf8)
    }
    // Bump the format tag if normalization changes between developer builds.
    let identity = [
      "normalized-guide-names-v1", version,
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
      ProcessInfo.processInfo.operatingSystemVersionString, Locale.current.identifier,
    ]
    var digest = SHA256()
    digest.update(data: try JSONEncoder().encode(identity))
    digest.update(data: source)
    let key = Data(digest.finalize())
    if let cached = nameIndex, cached.key == key { return cached.names }

    let file = URL.cachesDirectory.appendingPathComponent("palate-calendar-guide-names")
    if let bytes = try? Data(contentsOf: file),
      let saved = try? PropertyListDecoder().decode(SavedGuideNames.self, from: bytes),
      saved.key == key, Data(SHA256.hash(data: saved.compressedNames)) == saved.checksum,
      let json = try? (saved.compressedNames as NSData).decompressed(using: .lzfse),
      let index = try? JSONDecoder().decode([String: [String]].self, from: json as Data)
    {
      nameIndex = (key, index)
      return index
    }
    var index: [String: [String]] = [:]
    for pair in try JSONDecoder().decode([[String]].self, from: source) {
      try Task.checkCancellation()
      let name = CalendarNameNormalizer.normalize(
        CalendarTitleCleaner.stripComparisonAffixes(pair[1]))
      index[name, default: []].append(pair[0])
    }
    nameIndex = (key, index)
    if let json = try? JSONEncoder().encode(index),
      let compressed = try? (json as NSData).compressed(using: .lzfse)
    {
      let bytes = compressed as Data
      let saved = SavedGuideNames(
        key: key, checksum: Data(SHA256.hash(data: bytes)), compressedNames: bytes)
      if let encoded = try? PropertyListEncoder().encode(saved) {
        try? encoded.write(to: file, options: .atomic)
      }
    }
    return index
  }

  private static func overlaps(_ a: CalendarMatchingEvent, _ b: CalendarMatchingEvent) -> Bool {
    let buffer = 2 * 60 * 60 * 1000.0
    return a.startDateMs <= b.endDateMs + buffer && a.endDateMs >= b.startDateMs - buffer
  }

  private static func deduplicate(_ events: [CalendarMatchingEvent]) -> [CalendarMatchingEvent] {
    var best: [String: CalendarMatchingEvent] = [:]
    var distinct: [CalendarMatchingEvent] = []
    func completeness(_ event: CalendarMatchingEvent) -> Int {
      (event.location?.isEmpty == false ? 1 : 0) + (event.notes?.isEmpty == false ? 1 : 0)
    }
    for event in events.sorted(by: { $0.startDateMs < $1.startDateMs }) {
      let name = CalendarNameNormalizer.normalize(CalendarTitleCleaner.cleanEventTitle(event.title))
      guard name.count >= 3 else {
        distinct.append(event)
        continue
      }
      if let previous = best[name] {
        if overlaps(previous, event) {
          if completeness(event) > completeness(previous) { best[name] = event }
          continue
        }
        distinct.append(previous)
      }
      best[name] = event
    }
    distinct.append(contentsOf: best.values)
    return distinct.sorted { ($0.startDateMs, $0.id) < ($1.startDateMs, $1.id) }
  }

  static func matchingRestaurants(
    _ db: SQLiteConnection, event: CalendarMatchingEvent, restaurants: [CalendarCandidate.Restaurant]
  ) throws -> [CalendarCandidate.Restaurant] {
    let address = CalendarNameNormalizer.normalize(event.location ?? "")
    func score(_ restaurant: CalendarCandidate.Restaurant) -> Int {
      guard !address.isEmpty else { return 0 }
      func includes(_ value: String) -> Bool {
        let field = CalendarNameNormalizer.normalize(value)
        return !field.isEmpty && (field.contains(address) || address.contains(field))
      }
      return (includes(restaurant.address) ? 2 : 0) + (includes(restaurant.location) ? 1 : 0)
    }
    let ranked = restaurants.map { (place: $0, score: score($0)) }.sorted { $0.score > $1.score }
    var choices = [CalendarCandidate.Restaurant]()
    for match in ranked {
      if try hasVisit(db, restaurant: match.place.id, time: event.startDateMs) {
        // A duplicate at the best address must not silently move to a weaker namesake.
        // A less likely namesake should not hide an event at a different address.
        if match.score == ranked.first?.score { return [] }
      } else {
        choices.append(match.place)
      }
    }
    return choices
  }

  private static func hasVisit(_ db: SQLiteConnection, restaurant: String, time: Double) throws
    -> Bool
  {
    // Manual visits have no suggestion rows. A confirmed choice supersedes nearby alternatives.
    try !db.rows(
      """
      SELECT 1 FROM visits v WHERE v.status='confirmed' AND v.startTime BETWEEN ?1 AND ?2
      AND (v.restaurantId=?3 OR (v.restaurantId IS NULL AND EXISTS (
        SELECT 1 FROM visit_suggested_restaurants s WHERE s.visitId=v.id AND s.restaurantId=?3
      ))) LIMIT 1
      """,
      [.real(time - 86_400_000), .real(time + 86_400_000), .text(restaurant)]
    ).isEmpty
  }

  func accept(_ candidates: [CalendarCandidate], selections: [String: String], store: PalateStore)
    async throws -> Int
  {
    let count = try await store.database.write { db in
      var count = 0
      for candidate in candidates {
        let e = candidate.event
        guard let selection = candidate.selectedRestaurantID(in: selections),
          try !Self.hasVisit(db, restaurant: selection, time: e.startDateMs),
          try db.rows(
            "SELECT calendarEventId FROM visits WHERE calendarEventId=? UNION SELECT calendarEventId FROM dismissed_calendar_events WHERE calendarEventId=?",
            [.text(e.id), .text(e.id)]
          ).isEmpty,
          let row = try db.rows("SELECT * FROM michelin_restaurants WHERE id=?", [.text(selection)]).first
        else { continue }
        let place = JournalPlace(row)
        try JournalWrite.register(db, place)
        let date = Date(timeIntervalSince1970: e.startDateMs / 1_000)
        let id = "cal-\(e.id)-\(Int(e.startDateMs / 3_600_000))"
        let inserted = try db.rows(
          """
          INSERT OR IGNORE INTO visits(id,restaurantId,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,calendarEventId,calendarEventTitle,calendarEventLocation,calendarEventIsAllDay,updatedAt,awardAtVisit)
          VALUES (?,?,?,'confirmed',?,?,?,?,?,?,?,?,?,?) RETURNING id
          """,
          [
            .text(id), .text(selection), .text(selection), .real(e.startDateMs), .real(e.endDateMs),
            .real(place.latitude), .real(place.longitude), .text(e.id), .text(e.title),
            e.location.map(SQLValue.text) ?? .null, .integer(e.isAllDay ? 1 : 0),
            JournalWrite.now, JournalWrite.award(db, place: place, date: date),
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
