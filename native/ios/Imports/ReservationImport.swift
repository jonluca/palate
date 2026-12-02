import Foundation

enum ReservationImport {
  private static func nameMatches(_ a: String, _ b: String?) -> Bool {
    guard let b else { return false }
    let x = ReservationHistory.normalized(a)
    let y = ReservationHistory.normalized(b)
    guard min(x.count, y.count) >= 3 else { return false }
    return x == y || (min(x.count, y.count) >= 6 && (x.contains(y) || y.contains(x)))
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
      let encoder = JSONEncoder()
      for row in rows {
        try Task.checkCancellation()
        let json = String(decoding: try encoder.encode(row), as: UTF8.self)
        try db.execute(
          "INSERT OR REPLACE INTO app_metadata(key,value) VALUES(?,?)",
          [.text(prefix + row.id), .text(json)])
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
      try db.forEach("SELECT value FROM app_metadata WHERE key GLOB ?", [.text(prefix + "*")]) {
        record in
        guard let json = record.string("value") else { return }
        let row = try decoder.decode(ProviderBooking.self, from: Data(json.utf8))
        if try !excluded(row, db: db) { rows.append(row) }
      }
      return rows.sorted { $0.startTime > $1.startTime }
    }
  }

  static func excluded(_ booking: ProviderBooking, db: SQLiteConnection) throws -> Bool {
    try exclusion(booking, db: db) != nil
  }

  enum Exclusion { case confirmed, dismissed }

  static func exclusion(_ booking: ProviderBooking, db: SQLiteConnection) throws -> Exclusion? {
    let id = SQLValue.text(booking.sourceEventId)
    if let action = try db.rows(
      """
      SELECT 'approved' action FROM reservation_import_sources WHERE sourceEventId=?1
      UNION ALL SELECT 'dismissed' FROM dismissed_reservation_import_sources WHERE sourceEventId=?1
      UNION ALL SELECT 'approved' FROM visits WHERE calendarEventId=?1 AND status='confirmed'
      UNION ALL SELECT action FROM reservation_import_review_exclusions WHERE fingerprint=?2 LIMIT 1
      """, [id, .text(booking.fingerprint)]
    ).first?.string("action") {
      return action == "dismissed" ? .dismissed : .confirmed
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
        return row.string("action") == "dismissed" ? .dismissed : .confirmed
      }
    }
    let rows = try db.rows(
      """
      SELECT v.restaurantId,v.suggestedRestaurantId,r.name,m.name suggested,v.calendarEventTitle title FROM visits v
      LEFT JOIN restaurants r ON r.id=v.restaurantId LEFT JOIN michelin_restaurants m ON m.id=v.suggestedRestaurantId
      WHERE v.status='confirmed' AND v.startTime < ? AND v.endTime > ?
      """, [.real(booking.endTime + 1_800_000), .real(booking.startTime - 1_800_000)])
    let restaurantIDs = [booking.restaurantId, booking.match?.id].compactMap { $0 }
    return rows.contains { row in
      restaurantIDs.contains {
        $0 == row.string("restaurantId") || $0 == row.string("suggestedRestaurantId")
      }
        || ["name", "suggested", "title"].contains {
          nameMatches(booking.restaurantName, row.string($0))
        }
    } ? .confirmed : nil
  }

  static func bestOverlap(_ b: ProviderBooking, db: SQLiteConnection, confirmedOnly: Bool = false)
    throws -> SQLRow?
  {
    guard let lat = b.match?.latitude ?? b.latitude, let lon = b.match?.longitude ?? b.longitude
    else { return nil }
    let whereStatus = confirmedOnly ? "v.status='confirmed'" : "v.status IN ('pending','confirmed')"
    let rows = try db.rows(
      """
      SELECT v.*,r.name,m.name suggestedName,palate_distance(v.centerLat,v.centerLon,?,?) meters
      FROM visits v LEFT JOIN restaurants r ON r.id=v.restaurantId LEFT JOIN michelin_restaurants m ON m.id=v.suggestedRestaurantId
      WHERE \(whereStatus) AND v.startTime < ? AND v.endTime > ? ORDER BY v.startTime,v.id
      """, [.real(lat), .real(lon), .real(b.endTime + 1_800_000), .real(b.startTime - 1_800_000)])
    var best: SQLRow?
    var high = 0.0
    for row in rows {
      if row.string("calendarEventId") == b.sourceEventId { return row }
      let ids = [b.restaurantId, b.match?.id].compactMap { $0 }
      let matches =
        ids.contains {
          $0 == row.string("restaurantId") || $0 == row.string("suggestedRestaurantId")
        }
        || ["name", "suggestedName", "calendarEventTitle"].contains {
          nameMatches(b.restaurantName, row.string($0))
        }
      let distance = row.double("meters") ?? .infinity
      if !matches
        && (distance > 350
          || (row.string("status") == "confirmed" && row.string("restaurantId") != nil
            && distance > 100))
      {
        continue
      }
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
    _ bookings: [ProviderBooking], provider: ReservationProvider, dismiss: Bool,
    database: PalateDatabase
  ) async throws -> Set<String> {
    try await database.write { db in
      let now = SQLValue.real(Date.now.timeIntervalSince1970 * 1000)
      var processed = Set<String>()
      for booking in bookings where booking.sourceName == provider.source {
        try db.execute(
          "DELETE FROM app_metadata WHERE key=?", [.text(reviewPrefix(provider) + booking.id)])
        if dismiss {
          try db.execute(
            "INSERT OR IGNORE INTO dismissed_reservation_import_sources(sourceEventId,dismissedAt) VALUES (?,?)",
            [.text(booking.sourceEventId), now])
        } else {
          if try excluded(booking, db: db) {
            processed.insert(booking.id)
            continue
          }
          guard booking.located else { continue }
          try confirm(booking, provider: provider, db: db, now: now)
        }
        try db.execute(
          """
          INSERT INTO reservation_import_review_exclusions(fingerprint,source,restaurantName,visitDate,action,excludedAt)
          VALUES (?,?,?,date(?/1000.0,'unixepoch','localtime'),?,?)
          ON CONFLICT(fingerprint) DO UPDATE SET action=excluded.action,excludedAt=excluded.excludedAt
          """,
          [
            .text(booking.fingerprint), .text(booking.sourceName), .text(booking.restaurantName),
            .real(booking.startTime),
            .text(dismiss ? "dismissed" : "approved"), now,
          ])
        processed.insert(booking.id)
      }
      return processed
    }
  }

  private static func confirm(
    _ b: ProviderBooking, provider: ReservationProvider, db: SQLiteConnection, now: SQLValue
  ) throws {
    guard let lat = b.match?.latitude ?? b.latitude, let lon = b.match?.longitude ?? b.longitude
    else { return }
    let restaurant = b.match?.id ?? b.restaurantId
    let match = b.match.map { SQLValue.text($0.id) } ?? .null
    let address =
      (b.match?.address.isEmpty == false ? b.match?.address : b.address).map(SQLValue.text) ?? .null
    let existing = try bestOverlap(b, db: db)
    let visit = existing?.string("id") ?? b.id
    let award: SQLValue
    if let id = b.match?.id {
      let year = Calendar.current.component(.year, from: b.date)
      let history = try db.rows(
        """
        SELECT NULLIF(CASE WHEN green_star=1 THEN
          CASE WHEN distinction='' THEN 'Green Star' ELSE distinction||', Green Star' END ELSE distinction END,'') AS award
        FROM catalog.restaurant_awards WHERE restaurant_id=CAST(substr(?1,10) AS INTEGER)
        ORDER BY year<=?2 DESC, CASE WHEN year<=?2 THEN -year ELSE year END LIMIT 1
        """, [.text(id), .integer(Int64(year))]
      ).first?.string("award")
      award = history.map(SQLValue.text) ?? .null
    } else {
      award = .null
    }
    try db.execute(
      """
      INSERT INTO restaurants(id,name,latitude,longitude,address,website,cuisine) VALUES (?,?,?,?,?,?,?)
      ON CONFLICT(id) DO UPDATE SET name=excluded.name,latitude=excluded.latitude,longitude=excluded.longitude,
        address=COALESCE(excluded.address,address),website=COALESCE(excluded.website,website),cuisine=COALESCE(excluded.cuisine,cuisine)
      """,
      [
        .text(restaurant), .text(b.match?.name ?? b.restaurantName), .real(lat), .real(lon),
        address,
        b.website.map(SQLValue.text) ?? .null, b.match.map { .text($0.cuisine) } ?? .null,
      ])
    if let existing {
      let oldRestaurant = existing.string("restaurantId")
      let canAssign =
        existing.string("status") != "confirmed" || oldRestaurant == nil
        || oldRestaurant == restaurant
        || (b.match != nil
          && ReservationProvider.allCases.contains {
            oldRestaurant?.hasPrefix($0.source + "-") == true
          })
      if canAssign {
        try db.execute(
          "UPDATE visits SET restaurantId=?,suggestedRestaurantId=COALESCE(?,suggestedRestaurantId),status='confirmed', awardAtVisit=CASE WHEN restaurantId=? THEN COALESCE(awardAtVisit,?) ELSE ? END,updatedAt=? WHERE id=?",
          [.text(restaurant), match, .text(restaurant), award, award, now, .text(visit)])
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
          .text(visit), .text(restaurant), match, .real(b.startTime), .real(b.endTime), .real(lat),
          .real(lon),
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
