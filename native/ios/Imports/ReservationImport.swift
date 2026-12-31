import Foundation

enum ReservationImport {
  private static func nameMatches(_ a: String, _ b: String?) -> Bool {
    guard let b else { return false }
    let x = ReservationHistory.normalized(a), y = ReservationHistory.normalized(b)
    let length = min(x.count, y.count)
    return length >= 3 && (x == y || (length >= 6 && (x.contains(y) || y.contains(x))))
  }

  // Store only normalized, reviewable bookings. Sign-in data and private booking URLs
  // stay in the browser session. Journal reset also clears these app_metadata entries.
  private static func reviewPrefix(_ provider: ReservationProvider) -> String {
    "reservation_review:" + provider.source + ":"
  }

  static func saveReview(
    _ rows: [ProviderBooking], provider: ReservationProvider, database: PalateDatabase
  ) async throws {
    let prefix = reviewPrefix(provider)
    try await database.write { db in
      try db.execute("DELETE FROM app_metadata WHERE key GLOB ?", [.text(prefix + "*")])
      for row in rows {
        try Task.checkCancellation()
        try db.execute(
          "INSERT OR REPLACE INTO app_metadata(key,value) VALUES(?,?)",
          [.text(prefix + row.id), .json(row)])
      }
    }
  }

  static func savedReview(provider: ReservationProvider, database: PalateDatabase) async throws
    -> [ProviderBooking]
  {
    let prefix = reviewPrefix(provider)
    return try await database.read { db in
      let decoder = JSONDecoder()
      var rows: [ProviderBooking] = []
      var span: Double?
      try db.forEach("SELECT value FROM app_metadata WHERE key GLOB ?", [.text(prefix + "*")]) {
        record in
        try Task.checkCancellation()
        guard let json = record.string("value") else { return }
        let row = try decoder.decode(ProviderBooking.self, from: Data(json.utf8))
        // The active SELECT holds the same snapshot for all of its nested queries.
        let duration = try span ?? longestVisit(db)
        span = duration
        if try exclusion(row, db: db, span: duration) == nil { rows.append(row) }
      }
      return rows.sorted { $0.startTime > $1.startTime }
    }
  }

  enum Action: String { case approved, dismissed }

  // For a visit ending after t, start >= t - longest duration. Compute the
  // bound once per snapshot to seek into idx_visits_status_time on both sides.
  // An arbitrary day cutoff would silently lose long visits. Legacy nonnumeric
  // timestamps disable the lower bound and leave the original comparisons intact.
  static func longestVisit(_ db: SQLiteConnection, pending: Bool = false) throws -> Double {
    let statuses = pending ? "status IN ('pending','confirmed')" : "status='confirmed'"
    let span = try db.first(
      """
      SELECT MAX(CASE WHEN typeof(startTime) IN ('integer','real') AND typeof(endTime) IN ('integer','real')
        THEN endTime-startTime ELSE 1e999 END) span FROM visits WHERE \(statuses)
      """)?.double("span") ?? 0
    return max(0, span).nextUp
  }

  static func exclusion(
    _ booking: ProviderBooking, db: SQLiteConnection, span: Double, includeNearby: Bool = false
  ) throws -> Action? {
    let id = SQLValue.text(booking.sourceEventId)
    // SQLite can otherwise choose the status index and scan all confirmed
    // visits for each provider ID, twice per booking during a full review.
    if let action = try db.first(
      """
      SELECT 'approved' action FROM reservation_import_sources WHERE sourceEventId=?1
      UNION ALL SELECT 'dismissed' FROM dismissed_reservation_import_sources WHERE sourceEventId=?1
      UNION ALL SELECT 'approved' FROM visits INDEXED BY idx_visits_calendar_event
        WHERE calendarEventId=?1 AND status='confirmed'
      UNION ALL SELECT action FROM reservation_import_review_exclusions WHERE fingerprint=?2 LIMIT 1
      """, [id, .text(booking.fingerprint)]
    )?.string("action") {
      return Action(rawValue: action) ?? .approved
    }
    if booking.sourceName == ReservationProvider.resy.source {
      // Older readers received Resy's internal venue and reservation IDs. Its rendered
      // account cards preserve the restaurant name and the exact venue-local booking time.
      let previous = try db.rows(
        """
        SELECT restaurantName,action FROM reservation_import_review_exclusions
        WHERE source='resy' AND visitDate BETWEEN date(?1/1000.0,'unixepoch','-2 days')
        AND date(?1/1000.0,'unixepoch','+2 days') AND json_valid(fingerprint)
        AND json_extract(fingerprint,'$[2]')=?1
        """, [.real(booking.startTime)])
      if let row = previous.first(where: {
        nameMatches(booking.restaurantName, $0.string("restaurantName"))
      }) {
        return row.string("action").flatMap(Action.init(rawValue:)) ?? .approved
      }
    }
    let scope: Overlap = includeNearby && booking.located ? .confirmed : .identified
    return try bestOverlap(booking, db: db, scope: scope, span: span).map { _ in .approved }
  }

  private enum Overlap { case identified, confirmed, any }

  private static func bestOverlap(_ b: ProviderBooking, db: SQLiteConnection, scope: Overlap, span: Double)
    throws -> SQLRow?
  {
    let whereStatus = scope == .any ? "v.status IN ('pending','confirmed')" : "v.status='confirmed'"
    let lat = b.match?.latitude ?? b.latitude, lon = b.match?.longitude ?? b.longitude
    let ids = [b.restaurantId, b.match?.id].compactMap { $0 }
    let after = b.startTime - 1_800_000
    let rows = try db.rows(
      """
      SELECT v.id,v.status,v.restaurantId,v.calendarEventId,v.calendarEventTitle,v.photoCount,v.startTime,v.endTime,
        r.name,m.id suggestedRestaurantId,m.name suggestedName,palate_distance(v.centerLat,v.centerLon,?,?) meters
      FROM visits v LEFT JOIN restaurants r ON r.id=v.restaurantId
      LEFT JOIN michelin_restaurants m ON m.id=v.suggestedRestaurantId AND (v.status='pending' OR v.restaurantId IS NULL)
      WHERE \(whereStatus) AND v.startTime >= ? AND v.startTime < ? AND v.endTime > ? ORDER BY v.startTime,v.id
      """, [
        lat.map(SQLValue.real) ?? .null, lon.map(SQLValue.real) ?? .null,
        .real((after - span).nextDown), .real(b.endTime + 1_800_000), .real(after),
      ])
    var best: SQLRow?
    var high = 0.0
    for row in rows {
      if row.string("calendarEventId") == b.sourceEventId { return row }
      let matches = ids.contains { $0 == row.string("restaurantId") || $0 == row.string("suggestedRestaurantId") }
        || ["name", "suggestedName", "calendarEventTitle"].contains { nameMatches(b.restaurantName, row.string($0)) }
      if matches && scope != .any { return row }
      if scope == .identified { continue }
      let distance = row.double("meters") ?? .infinity
      let assigned = row.string("status") == "confirmed" && row.string("restaurantId") != nil
      guard matches || distance <= (assigned ? 100 : 350) else { continue }
      let interval =
        min(row.double("endTime") ?? 0, b.endTime) - max(row.double("startTime") ?? 0, b.startTime)
      var score = max(0, interval) / max(1, b.endTime - b.startTime) * 100
      if matches { score += 500 }
      score += distance <= 75 ? 250 : (distance <= 150 ? 150 : (distance <= 250 ? 75 : 0))
      if (row.int("photoCount") ?? 0) > 0 { score += 25 }
      if row.string("status") == "pending" { score += 20 }
      if score > high {
        best = row
        high = score
      }
    }
    return best
  }

  static func apply(
    _ bookings: [ProviderBooking], provider: ReservationProvider, action: Action,
    database: PalateDatabase
  ) async throws -> Set<String> {
    try await database.write { db in
      let now = SQLValue.real(Date.now.timeIntervalSince1970 * 1000)
      var processed = Set<String>()
      var span = bookings.count > 1 ? try longestVisit(db, pending: action == .approved) : .infinity
      for booking in bookings where booking.sourceName == provider.source {
        try Task.checkCancellation()
        if try exclusion(booking, db: db, span: span) != nil {
          processed.insert(booking.id)
          continue
        }
        switch action {
        case .dismissed:
          try db.execute(
            "INSERT OR IGNORE INTO dismissed_reservation_import_sources(sourceEventId,dismissedAt) VALUES (?,?)",
            [.text(booking.sourceEventId), now])
        case .approved:
          guard booking.located else { continue }
          try confirm(booking, provider: provider, db: db, now: now, span: span)
          // A new visit can overlap a later booking in this same transaction.
          span = max(span, (booking.endTime - booking.startTime).nextUp)
        }
        try db.execute(
          """
          INSERT INTO reservation_import_review_exclusions(fingerprint,source,restaurantName,visitDate,action,excludedAt)
          VALUES (?,?,?,date(?/1000.0,'unixepoch','localtime'),?,?)
          ON CONFLICT(fingerprint) DO UPDATE SET action=excluded.action,excludedAt=excluded.excludedAt
          """,
          [
            .text(booking.fingerprint), .text(booking.sourceName), .text(booking.restaurantName),
            .real(booking.startTime), .text(action.rawValue), now,
          ])
        processed.insert(booking.id)
      }
      try db.execute(
        "DELETE FROM app_metadata WHERE key IN (SELECT ? || value FROM json_each(?))",
        [.text(reviewPrefix(provider)), .json(processed)])
      return processed
    }
  }

  private static func confirm(
    _ b: ProviderBooking, provider: ReservationProvider, db: SQLiteConnection, now: SQLValue, span: Double
  ) throws {
    guard let lat = b.match?.latitude ?? b.latitude, let lon = b.match?.longitude ?? b.longitude
    else { return }
    let restaurant = b.match?.id ?? b.restaurantId
    let match = b.match.map { SQLValue.text($0.id) } ?? .null
    let address =
      (b.match?.address.isEmpty == false ? b.match?.address : b.address).map(SQLValue.text) ?? .null
    let existing = try bestOverlap(b, db: db, scope: .any, span: span)
    let visit = existing?.string("id") ?? b.id
    let award = try b.match.map {
      try JournalWrite.award(db, restaurantID: $0.id, date: b.date, latitude: lat, longitude: lon)
    } ?? .null
    try db.execute(
      """
      INSERT INTO restaurants(id,name,latitude,longitude,address,website,cuisine) VALUES (?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET name=excluded.name,latitude=excluded.latitude,longitude=excluded.longitude,
        address=COALESCE(excluded.address,address),website=COALESCE(excluded.website,website),cuisine=COALESCE(excluded.cuisine,cuisine)
      """,
      [
        .text(restaurant), .text(b.match?.name ?? b.restaurantName), .real(lat), .real(lon), address,
        b.website.map(SQLValue.text) ?? .null, b.match.map { .text($0.cuisine) } ?? .null,
      ])
    if let existing {
      let oldRestaurant = existing.string("restaurantId")
      let imported = ReservationProvider.allCases.contains { oldRestaurant?.hasPrefix($0.source + "-") == true }
      if existing.string("status") != "confirmed" || oldRestaurant == nil || oldRestaurant == restaurant
        || (b.match != nil && imported) {
        try db.execute(
          """
          UPDATE visits SET restaurantId=?1,suggestedRestaurantId=COALESCE(?2,suggestedRestaurantId),
            status='confirmed',awardAtVisit=CASE WHEN restaurantId=?1 THEN COALESCE(awardAtVisit,?3) ELSE ?3 END,
            updatedAt=?4 WHERE id=?5
          """, [.text(restaurant), match, award, now, .text(visit)])
      }
      if existing.string("calendarEventId") == nil {
        try db.execute(
          "UPDATE visits SET calendarEventId=?,calendarEventTitle=?,calendarEventLocation=?,calendarEventIsAllDay=0,updatedAt=? WHERE id=?",
          [
            .text(b.sourceEventId), .text(b.restaurantName), b.address.map(SQLValue.text) ?? .null,
            now, .text(visit),
          ])
      }
    } else {
      let note =
        "Imported from " + provider.rawValue + "." + (b.partySize.map { " Party of \($0)." } ?? "")
      try db.execute(
        """
        INSERT INTO visits(id,restaurantId,suggestedRestaurantId,status,startTime,endTime,centerLat,centerLon,
          calendarEventId,calendarEventTitle,calendarEventLocation,calendarEventIsAllDay,notes,updatedAt,awardAtVisit)
        VALUES (?,?,?,'confirmed',?,?,?,?,?,?,?,0,?,?,?)
        """,
        [
          .text(visit), .text(restaurant), match, .real(b.startTime), .real(b.endTime), .real(lat), .real(lon),
          .text(b.sourceEventId), .text(b.restaurantName), b.address.map(SQLValue.text) ?? .null,
          .text(note), now, award,
        ])
    }
    try db.execute(
      "INSERT INTO reservation_import_sources(sourceEventId,source,visitId,importedAt) VALUES (?,?,?,?)",
      [.text(b.sourceEventId), .text(provider.source), .text(visit), now])
    if let match = b.match {
      try db.execute(
        "INSERT OR REPLACE INTO visit_suggested_restaurants(visitId,restaurantId,distance) VALUES (?,?,?)",
        [.text(visit), .text(match.id), .real(match.distance)])
    }
  }
}
