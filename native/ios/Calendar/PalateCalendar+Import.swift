import CryptoKit
import Foundation

extension PalateCalendar {
  enum ImportProgress: Sendable, Equatable {
    case preparing, readingRanges(Int, Int), readingDetails(Int, Int)
    case checkingTitles(Int, Int), readingGuide, indexingGuide(Int, Int), checkingVisits
  }
  typealias ReportImportProgress = @MainActor @Sendable (ImportProgress) -> Void

  // A merged visit can retain a provider ID or export receipt separately from its calendar link.
  private static let excludedEvents = """
    SELECT calendarEventId FROM dismissed_calendar_events
    UNION ALL SELECT calendarEventId FROM visits WHERE calendarEventId IS NOT NULL
    UNION ALL SELECT sourceEventId FROM reservation_import_sources
    UNION ALL SELECT json_extract(value,'$.eventID') FROM app_metadata
      WHERE key GLOB 'calendar_export_intent:*' AND json_valid(value)
    """

  func candidates(
    store: PalateStore, refresh: Bool = false, progress: @escaping ReportImportProgress = { _ in }
  ) async throws -> [CalendarCandidate] {
    while Self.authorized {
      try Task.checkCancellation()
      guard Self.selectedIDs?.isEmpty != true else { return [] }
      let journalRevision = await store.revision
      let key = context + ":" + String(journalRevision)
      if !refresh, let cache = matchesCache, cache.key == key,
        Date.now.timeIntervalSince(cache.date) < 300
      {
        return cache.value
      }
      let result: [CalendarCandidate]
      do {
        result = try await readCandidates(store: store, progress: progress)
      } catch is StaleEnrichment {
        try Task.checkCancellation()
        guard Self.authorized else { return [] }
        if key != context + ":" + String(journalRevision) { continue }
        throw StaleEnrichment()
      }
      try Task.checkCancellation()
      let currentRevision = await store.revision
      guard key == context + ":" + String(currentRevision) else { continue }
      guard Self.authorized else { return [] }
      matchesCache = (key, .now, result)
      return result
    }
    return []
  }

  private func readCandidates(
    store: PalateStore, progress: @escaping ReportImportProgress
  ) async throws -> [CalendarCandidate] {
    await progress(.preparing)
    try Task.checkCancellation()
    let now = Date.now.timeIntervalSince1970 * 1000
    let excluded = try await store.database.read { db in
      var ids = Set<String>()
      try db.forEach(Self.excludedEvents) { if let id = $0.string("calendarEventId") { ids.insert(id) } }
      return ids
    }
    await progress(.readingGuide)
    let version = try await store.database.catalogVersion()
    let index = try await guideNames(store: store, version: version, progress: progress)
    let prepared = try await recentEvents(
      start: now - 1000 * 86_400_000, end: now, excluding: excluded, guide: index, progress: progress)
    let names = Set(prepared.map(\.name))
    let requested = names.flatMap { index[$0] ?? [] }
    guard !requested.isEmpty else { return [] }
    await progress(.checkingVisits)
    return try await store.database.read { db -> [CalendarCandidate] in
      try Task.checkCancellation()
      var guide: [String: [CalendarCandidate.Restaurant]] = [:]
      // Drive the join from the short ID list. Otherwise SQLite can walk the entire
      // JSON array once per guide row when the datasetVersion index is present.
      try db.forEach(
        """
        SELECT m.id,m.name,m.location,m.address,m.award,m.cuisine
        FROM json_each(?) wanted CROSS JOIN michelin_restaurants m ON m.id=wanted.value
        WHERE m.datasetVersion IN (?,?) ORDER BY m.rowid
        """,
        [.json(requested), .text(version), .text("historical-" + version)]
      ) { row in
        try Task.checkCancellation()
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
      let span = try ReservationImport.longestVisit(db, pending: true)
      for (event, name) in prepared {
        try Task.checkCancellation()
        guard let matches = guide[name] else { continue }
        let restaurants = try Self.matchingRestaurants(db, event: event, restaurants: matches, span: span)
        guard let best = restaurants.first,
          lastByRestaurant[best.id].map({ !Self.overlaps($0, event) }) ?? true
        else { continue }
        lastByRestaurant[best.id] = event
        results.append(.init(event: event, restaurants: restaurants))
      }
      return results.sorted { $0.event.startDateMs > $1.event.startDateMs }
    }
  }

  private struct SavedGuideNames: Codable {
    let key: Data
    let checksum: Data
    let compressedNames: Data
  }

  private func guideNames(
    store: PalateStore, version: String, progress: @escaping ReportImportProgress
  ) async throws -> [String: [String]] {
    // Read the exact guide inputs together. A projection repair can change historical
    // membership without changing the edition. Calendar events and saved places stay out.
    // Both arrays follow the same row order, without a JSON object per listing.
    let source = try await store.database.read { db in
      try Task.checkCancellation()
      let row = try db.first(
        """
        SELECT json_group_array(id) ids, json_group_array(name) names FROM (
          SELECT id,name FROM michelin_restaurants NOT INDEXED WHERE datasetVersion IN (?,?)
          AND typeof(id)='text' AND typeof(name)='text' ORDER BY rowid)
        """, [.text(version), .text("historical-" + version)])
      return (
        ids: Data((row?.string("ids") ?? "[]").utf8),
        names: Data((row?.string("names") ?? "[]").utf8))
    }
    // Bump the format tag if normalization changes between developer builds.
    let identity = [
      "normalized-guide-names-v2", version,
      Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
      ProcessInfo.processInfo.operatingSystemVersionString, Locale.current.identifier,
    ]
    var digest = SHA256()
    digest.update(data: try JSONEncoder().encode(identity))
    digest.update(data: source.ids)
    digest.update(data: source.names)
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
    let rawNames = try JSONDecoder().decode([String].self, from: source.names)
    let ids = try JSONDecoder().decode([String].self, from: source.ids)
    let names = try await Self.normalize(rawNames, progress: { progress(.indexingGuide($0, $1)) }) {
      CalendarNameNormalizer.normalize(CalendarTitleCleaner.stripComparisonAffixes($0))
    }
    var index = [String: [String]](minimumCapacity: ids.count)
    for (id, name) in zip(ids, names) {
      index[name, default: []].append(id)
    }
    try Task.checkCancellation()
    nameIndex = (key, index)
    // Only future launches need the compressed guide. Readers verify the key and
    // checksum, so a late atomic write from an older edition is just a cache miss.
    Task.detached(priority: .utility) { [index] in
      Self.persistGuideNames(index, key: key, file: file)
    }
    return index
  }

  private static func persistGuideNames(_ index: [String: [String]], key: Data, file: URL) {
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
  }

  // Keep the calendar actor available for cancellation and invalidation during ICU work.
  // Bound both parallelism and main-actor updates. Reassemble results in source order.
  private static func normalize<Input: Sendable, Output: Sendable>(
    _ rows: [Input], progress: @MainActor @Sendable (Int, Int) -> Void,
    transform: @escaping @Sendable (Input) -> Output
  ) async throws -> [Output] {
    try Task.checkCancellation()
    guard !rows.isEmpty else { return [] }
    await progress(0, rows.count)
    let size = max(128, (rows.count + 7) / 8)
    return try await withThrowingTaskGroup(of: (Int, [Output]).self) { group in
      for start in stride(from: 0, to: rows.count, by: size) {
        group.addTask {
          let batch = rows[start..<min(start + size, rows.count)]
          return (start, try batch.map { row in
            try Task.checkCancellation()
            return transform(row)
          })
        }
      }
      var completed = 0
      var batches: [(Int, [Output])] = []
      for try await batch in group {
        try Task.checkCancellation()
        batches.append(batch)
        completed += batch.1.count
        await progress(completed, rows.count)
      }
      return batches.sorted { $0.0 < $1.0 }.flatMap(\.1)
    }
  }

  private static func overlaps(_ a: CalendarMatchingEvent, _ b: CalendarMatchingEvent) -> Bool {
    let buffer = 2 * 60 * 60 * 1000.0
    return a.startDateMs <= b.endDateMs + buffer && a.endDateMs >= b.startDateMs - buffer
  }

  static func titleNames(
    _ titles: Set<Data>, progress: @escaping ReportImportProgress
  ) async throws -> [Data: CalendarMatchName] {
    let pairs = try await normalize(Array(titles), progress: { progress(.checkingTitles($0, $1)) }) {
      ($0, CalendarMatchName(eventTitle: String(decoding: $0, as: UTF8.self)))
    }
    return Dictionary(uniqueKeysWithValues: pairs)
  }

  // A more complete duplicate can win even if it has different comparison
  // affixes. Keep the whole family until the notes and location are available.
  static func relevantTitles(_ names: [Data: CalendarMatchName], guide: [String: [String]]) -> Set<Data> {
    let possible = Set(names.values.compactMap { name in
      name.stripped.count >= 3 && !name.exact.isEmpty && guide[name.exact] != nil ? name.fuzzy : nil
    })
    return Set(names.compactMap { possible.contains($0.value.fuzzy) ? $0.key : nil })
  }

  static func deduplicate(
    _ events: [CalendarMatchingEvent], names: [Data: CalendarMatchName]
  ) throws -> [(event: CalendarMatchingEvent, name: String)] {
    typealias Candidate = (event: CalendarMatchingEvent, name: CalendarMatchName)
    var best: [String: Candidate] = [:]
    var distinct: [Candidate] = []
    func completeness(_ event: CalendarMatchingEvent) -> Int {
      (event.location?.isEmpty == false ? 1 : 0) + (event.notes?.isEmpty == false ? 1 : 0)
    }
    // EventKit returns simultaneous events in a different order for different
    // ranges. Break ties consistently, still preferring a more complete entry.
    let ordered = events.sorted {
      ($0.startDateMs, $0.endDateMs, $0.id) < ($1.startDateMs, $1.endDateMs, $1.id)
    }
    for event in ordered {
      try Task.checkCancellation()
      guard let name = names[Data(event.title.utf8)] else { continue }
      guard name.fuzzy.count >= 3 else {
        distinct.append((event, name))
        continue
      }
      if let previous = best[name.fuzzy] {
        if overlaps(previous.event, event) {
          if completeness(event) > completeness(previous.event) { best[name.fuzzy] = (event, name) }
          continue
        }
        distinct.append(previous)
      }
      best[name.fuzzy] = (event, name)
    }
    distinct.append(contentsOf: best.values)
    distinct.sort { ($0.event.startDateMs, $0.event.id) < ($1.event.startDateMs, $1.event.id) }
    return distinct.compactMap { event, name in
      guard name.stripped.count >= 3, !name.exact.isEmpty else { return nil }
      return (event, name.exact)
    }
  }

  static func matchingRestaurants(
    _ db: SQLiteConnection, event: CalendarMatchingEvent, restaurants: [CalendarCandidate.Restaurant],
    span: Double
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
      if try hasVisit(db, restaurant: match.place, event: event, span: span) {
        // A duplicate at the best address must not silently move to a weaker namesake.
        // A less likely namesake should not hide an event at a different address.
        if match.score == ranked.first?.score { return [] }
      } else {
        choices.append(match.place)
      }
    }
    return choices
  }

  private static func hasVisit(
    _ db: SQLiteConnection, restaurant: CalendarCandidate.Restaurant, event: CalendarMatchingEvent,
    span: Double
  ) throws -> Bool {
    // Keep the existing one-day window and include longer visits that overlap the reservation.
    // An assigned restaurant supersedes any suggestions left over from photo matching.
    let start = event.startDateMs, day = 86_400_000.0
    let visits = try db.rows(
      """
      SELECT v.calendarEventTitle,r.name,
        (v.restaurantId=?1 OR (v.status='confirmed' AND v.restaurantId IS NULL AND (v.suggestedRestaurantId=?1 OR EXISTS (
          SELECT 1 FROM visit_suggested_restaurants s WHERE s.visitId=v.id AND s.restaurantId=?1
        )))) sameID,
        palate_distance(m.latitude,m.longitude,coalesce(r.latitude,v.centerLat),coalesce(r.longitude,v.centerLon)) meters
      FROM visits v JOIN michelin_restaurants m ON m.id=?1
      LEFT JOIN restaurants r ON r.id=v.restaurantId
      WHERE v.status IN ('confirmed','pending') AND v.startTime BETWEEN ?2 AND ?3
        AND (v.startTime>=?4 OR v.endTime>=?5)
        AND (v.status='confirmed' OR (v.calendarEventId IS NOT NULL AND v.endTime>=?5 AND v.startTime<=?6))
      """,
      [
        .text(restaurant.id), .real((start - max(day, span)).nextDown), .real(max(start + day, event.endDateMs)),
        .real(start - day), .real(start), .real(event.endDateMs),
      ])
    // Provider, Maps and older guide entries can have different IDs for the same venue.
    // Use the provider matcher's exact-name radius so distant namesakes stay available.
    return visits.contains { visit in
      if visit.int("sameID") == 1 { return true }
      guard (visit.double("meters") ?? .infinity) <= 1_000,
        let key = ReservationHistory.placeKey(restaurant.name)
      else { return false }
      if let name = visit.string("name"), ReservationHistory.placeKey(name) == key { return true }
      guard let title = visit.string("calendarEventTitle") else { return false }
      return CalendarMatchName(eventTitle: title).exact == key
    }
  }

  func accept(_ candidates: [CalendarCandidate], selections: [String: String], store: PalateStore)
    async throws -> Int
  {
    let count = try await store.database.write { db in
      var count = 0
      var span = try ReservationImport.longestVisit(db, pending: true)
      for candidate in candidates {
        try Task.checkCancellation()
        let e = candidate.event
        guard CalendarMatchingTimestamp.isSupported(e.startDateMs),
          CalendarMatchingTimestamp.isSupported(e.endDateMs), e.endDateMs >= e.startDateMs,
          let selection = candidate.selectedRestaurantID(in: selections),
          try !db.hasRow(
            "SELECT 1 FROM (\(Self.excludedEvents)) WHERE calendarEventId=?", [.text(e.id)]),
          // Recheck the original choice after earlier writes, including this batch's imports.
          try Self.matchingRestaurants(db, event: e, restaurants: candidate.restaurants, span: span)
            .contains(where: { $0.id == selection }),
          let row = try db.first("SELECT * FROM michelin_restaurants WHERE id=?", [.text(selection)])
        else { continue }
        let place = JournalPlace(row)
        try JournalWrite.register(db, place)
        let date = Date(timeIntervalSince1970: e.startDateMs / 1_000)
        let id = "cal-\(e.id)-\(Int(e.startDateMs / 3_600_000))"
        try db.execute(
          """
          INSERT OR IGNORE INTO visits(id,restaurantId,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,calendarEventId,calendarEventTitle,calendarEventLocation,calendarEventIsAllDay,updatedAt,awardAtVisit)
          VALUES (?,?,?,'confirmed',?,?,?,?,?,?,?,?,?,?)
          """,
          [
            .text(id), .text(selection), .text(selection), .real(e.startDateMs), .real(e.endDateMs),
            .real(place.latitude), .real(place.longitude), .text(e.id), .text(e.title),
            e.location.map(SQLValue.text) ?? .null, .integer(e.isAllDay ? 1 : 0),
            JournalWrite.now, JournalWrite.award(db, place: place, date: date),
          ])
        if db.changes == 1 {
          span = max(span, (e.endDateMs - e.startDateMs).nextUp)
          try db.execute(
            "INSERT OR REPLACE INTO visit_suggested_restaurants(visitId,restaurantId,distance) VALUES (?,?,0)",
            [.text(id), .text(selection)])
          count += 1
        }
      }
      return count
    }
    if count > 0 { await store.changed() }
    return count
  }

  func dismiss(_ id: String, store: PalateStore) async throws {
    let changed = try await store.database.write { db in
      try db.execute(
        "INSERT OR IGNORE INTO dismissed_calendar_events VALUES (?,?)",
        [.text(id), .real(Date.now.timeIntervalSince1970 * 1000)])
      return db.changes > 0
    }
    if changed { await store.changed() }
  }
}
