import Foundation

enum JournalRead {
  static let active =
    "(m.datasetVersion = (SELECT value FROM app_metadata WHERE key='michelin_dataset_version') OR NOT EXISTS(SELECT 1 FROM app_metadata WHERE key='michelin_dataset_version'))"
  // Older, pre-catalog imports can contain multiple version tags. React only
  // invalidates a present-day award when an installed catalog edition supersedes it.
  static let currentAward = """
    CASE WHEN m.datasetVersion IS COALESCE(
      (SELECT value FROM app_metadata WHERE key='michelin_dataset_version' AND value GLOB 'catalog-v1-*'),
      m.datasetVersion) THEN m.award END
    """
  static let photoOrder =
    "CASE WHEN p.foodDetected = 1 THEN 0 WHEN p.foodDetected = 0 THEN 1 ELSE 2 END, p.creationTime, p.id"
  static let visitSelect = visitProjection(previewCount: 3)
  private static func previewSelection(count: Int) -> String {
    "(SELECT json_group_array(id) FROM (SELECT p.id FROM photos p WHERE p.visitId=v.id ORDER BY \(photoOrder) LIMIT \(count))) preview"
  }

  static func visitProjection(previewCount: Int) -> String {
    """
    SELECT v.*, r.name restaurantName, m.name suggestedName, COALESCE(v.awardAtVisit, m.award) displayAward,
      \(previewSelection(count: previewCount))
    """
  }
  static let visitJoins =
    "LEFT JOIN restaurants r ON r.id=v.restaurantId LEFT JOIN michelin_restaurants m ON m.id=v.suggestedRestaurantId"
  static let visitSQL = "\(visitSelect) FROM visits v \(visitJoins)"
  static let placeColumns = """
    COALESCE(r.id,m.id) id, COALESCE(r.name,m.name) name, COALESCE(r.latitude,m.latitude) latitude,
    COALESCE(r.longitude,m.longitude) longitude, CASE WHEN r.id IS NULL THEN m.address ELSE r.address END address,
    CASE WHEN r.id IS NULL THEN m.cuisine ELSE r.cuisine END cuisine,
    r.phone,r.website,r.priceLevel,r.notes,m.location,\(currentAward) award
    """
  static func place(_ db: SQLiteConnection, id: String) throws -> JournalPlace? {
    try db.rows(
      """
      WITH item(id) AS (VALUES(?)) SELECT \(placeColumns) FROM item
      LEFT JOIN restaurants r ON r.id=item.id LEFT JOIN michelin_restaurants m ON m.id=item.id
      WHERE r.id IS NOT NULL OR m.id IS NOT NULL
      """, [.text(id)]
    ).first.map(JournalPlace.init)
  }

  static func contains(_ column: String, query: String) -> String {
    if query.isEmpty { return "?1=''" }
    let unicode =
      "(length(CAST(\(column) AS BLOB))>length(\(column)) AND palate_contains(\(column),?1))"
    if query.unicodeScalars.allSatisfy({ $0.isASCII }) {
      return "(instr(lower(\(column)),lower(?1))>0 OR \(unicode))"
    }
    // A non-ASCII needle can lowercase to an ASCII name, e.g. Kiku and Kiku.
    return query.lowercased().unicodeScalars.allSatisfy { $0.isASCII }
      ? "palate_contains(\(column),?1)" : unicode
  }

  static func home(
    _ db: SQLiteConnection, query: String, sort: String, stars: String, offset: Int, limit: Int = 64
  )
    throws -> [JournalPlace]
  {
    let order =
      [
        "A–Z": "name COLLATE palate_locale, lastVisit DESC", "Most Visits": "visitCount DESC, lastVisit DESC",
        "Recently Confirmed": "confirmed DESC, lastVisit DESC",
      ][sort] ?? "lastVisit DESC"
    let star = { (column: String) in
      "CASE WHEN \(column) LIKE '%3 Star%' THEN 3 WHEN \(column) LIKE '%2 Star%' THEN 2 WHEN \(column) LIKE '%1 Star%' THEN 1 ELSE 0 END"
    }
    let current = star("award")
    let previous = star("coalesce(nullif(previousAward,''),award)")
    let filter =
      [
        "1 star": "\(current)=1", "2 stars": "\(current)=2", "3 stars": "\(current)=3",
        "Lost Stars": "\(previous)>\(current)", "Gained Stars": "\(previous)<\(current)",
      ][stars]
    let previousAward = """
      (SELECT v.awardAtVisit FROM visits v WHERE v.restaurantId=r.id AND v.status='confirmed'
        AND v.awardAtVisit IS NOT NULL ORDER BY v.startTime,v.id LIMIT 1)
      """
    let filtersAward = filter != nil
    let comparesAwards = stars == "Lost Stars" || stars == "Gained Stars"
    let awardColumn = filtersAward ? ", \(currentAward) award" : ""
    let priorColumn = comparesAwards ? ", \(previousAward) previousAward" : ""
    let filterGuide = filtersAward ? "LEFT JOIN michelin_restaurants m ON m.id=r.id" : ""
    // The existing restaurant/status/time index groups visits in place. Only one sort
    // needs to fetch updatedAt from each visit; hydrate full cards after paging.
    let confirmed = sort == "Recently Confirmed" ? ", max(updatedAt) confirmed" : ""
    // Count this snapshot once. SQLite can then limit the sorted page without a window over every match.
    return try db.rows(
      """
      WITH summary AS (
        SELECT restaurantId, count(*) visitCount, max(startTime) lastVisit \(confirmed)
        FROM visits INDEXED BY idx_visits_restaurant_status_time
        WHERE restaurantId IS NOT NULL AND status='confirmed' GROUP BY restaurantId
      ), matches AS (
        SELECT r.id,r.name,s.* \(awardColumn) \(priorColumn)
        FROM summary s JOIN restaurants r ON r.id=s.restaurantId
        \(filterGuide) WHERE \(contains("r.name",query:query))
      ), filtered AS MATERIALIZED (
        SELECT * FROM matches WHERE \(filter ?? "1")
      ), page AS MATERIALIZED (
        SELECT * FROM filtered ORDER BY \(order),id LIMIT ? OFFSET ?
      )
      SELECT \(placeColumns),page.visitCount,page.lastVisit,(SELECT count(*) FROM filtered) matchCount,
        \(comparesAwards ? "page.previousAward" : previousAward) previousAward,
        (SELECT json_group_array(id) FROM (
          SELECT p.id FROM visits v JOIN photos p ON p.visitId=v.id WHERE v.restaurantId=page.id AND v.status='confirmed'
          ORDER BY \(photoOrder.replacingOccurrences(of:"p.creationTime",with:"p.creationTime DESC")) LIMIT 3)) preview
      FROM page JOIN restaurants r ON r.id=page.id LEFT JOIN michelin_restaurants m ON m.id=r.id
      ORDER BY page.\(order),page.id
      """, [.text(query), .integer(Int64(limit)), .integer(Int64(offset))]
    ).map(JournalPlace.init)
  }

  struct GuideSearchPage: Sendable {
    let revision: Int
    let query: String
    let unvisited: Bool
    let results: [JournalPlace]
  }

  static func search(
    _ db: SQLiteConnection, _ query: String, unvisited: Bool,
    revision: Int? = nil, previous: GuideSearchPage? = nil
  ) throws -> [JournalPlace] {
    guard !query.isEmpty else { return [] }
    var source = "michelin_restaurants m"
    var parameters: [SQLValue] = [.text(query)]
    if let previous, previous.revision == revision, previous.unvisited == unvisited,
      !previous.query.isEmpty
    {
      // A longer printable-ASCII literal can only narrow an exhaustive result. Unicode
      // composition can change the last character, so those queries use the full catalog.
      let repeats = query.utf8.elementsEqual(previous.query.utf8)
      let extendsASCII =
        query.utf8.starts(with: previous.query.utf8)
        && query.utf8.allSatisfy { (32...126).contains($0) }
      if previous.results.count < 50 && (repeats || extendsASCII) {
        guard !previous.results.isEmpty else { return [] }
        source = "json_each(?2) prior CROSS JOIN michelin_restaurants m ON m.id=prior.value"
        let ids = try JSONEncoder().encode(previous.results.map(\.id))
        parameters.append(.text(String(decoding: ids, as: UTF8.self)))
      }
    }
    let condition =
      unvisited
      ? "AND NOT EXISTS(SELECT 1 FROM visits v WHERE v.restaurantId=m.id AND v.status='confirmed')"
      : ""
    return try db.rows(
      """
      SELECT m.* FROM \(source) WHERE \(active) AND \(contains("m.name",query:query)) \(condition)
      ORDER BY m.name COLLATE palate_locale,m.id COLLATE palate_locale LIMIT 50
      """, parameters
    ).map(JournalPlace.init)
  }

  static func searchedVisits(_ db: SQLiteConnection, name: String, offset: Int) throws
    -> [JournalPlace]
  {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    // The confirmed-visit join wins on sparse histories. Above roughly one visit per
    // three saved places, filtering names first avoids repeated lookups and sorts.
    let scanSaved =
      try db.rows(
        """
        SELECT EXISTS(SELECT 1 FROM visits WHERE status='confirmed' LIMIT 1
          OFFSET ((SELECT count(*) FROM restaurants) / 3)) AS smaller
        """
      ).first?.int("smaller") == 1
    let arguments: [SQLValue] = [.text(name), .integer(Int64(offset))]
    if !scanSaved {
      return try db.rows(
        """
        SELECT \(placeColumns),count(v.id) visitCount,max(v.startTime) lastVisit
        FROM restaurants r JOIN visits v ON v.restaurantId=r.id AND v.status='confirmed'
        LEFT JOIN michelin_restaurants m ON m.id=r.id
        WHERE \(contains("r.name", query: name)) GROUP BY r.id
        ORDER BY lastVisit DESC,r.id LIMIT 64 OFFSET ?2
        """, arguments
      ).map(JournalPlace.init)
    }
    let confirmed = "FROM visits v WHERE v.restaurantId=r.id AND v.status='confirmed'"
    return try db.rows(
      """
      WITH page AS MATERIALIZED (
        SELECT r.id,(SELECT v.startTime \(confirmed) ORDER BY v.startTime DESC LIMIT 1) lastVisit
        FROM restaurants r WHERE \(contains("r.name", query: name)) AND EXISTS(SELECT 1 \(confirmed))
        ORDER BY lastVisit DESC,r.id LIMIT 64 OFFSET ?2
      )
      SELECT \(placeColumns),(SELECT count(v.id) \(confirmed)) visitCount,page.lastVisit
      FROM page CROSS JOIN restaurants r ON r.id=page.id LEFT JOIN michelin_restaurants m ON m.id=r.id
      ORDER BY page.lastVisit DESC,page.id
      """, arguments
    ).map(JournalPlace.init)
  }

  static func visits(
    _ db: SQLiteConnection, filter: String, after: JournalVisit?, restaurantID: String? = nil,
    limit: Int = 64
  ) throws -> [JournalVisit] {
    try visitPage(
      db, filter: filter, cursor: after.map { ($0.startMilliseconds, $0.id) },
      restaurantID: restaurantID, limit: limit,
      projection: restaurantID == nil ? visitSelect : visitProjection(previewCount: 4),
      decode: JournalVisit.init)
  }

  static func history(
    _ db: SQLiteConnection, filter: String, after: JournalVisitSummary?, limit: Int
  ) throws -> [JournalVisitSummary] {
    let projection = """
      SELECT v.id,v.status,v.startTime,v.centerLat,v.centerLon,v.photoCount,v.foodProbable,v.calendarEventTitle,v.calendarEventIsAllDay,
        COALESCE(r.name,m.name) name,\(previewSelection(count: 3))
      """
    return try visitPage(
      db, filter: filter, cursor: after.map { ($0.startMilliseconds, $0.id) },
      restaurantID: nil, limit: limit, projection: projection, decode: JournalVisitSummary.init)
  }

  static func historyCounts(_ db: SQLiteConnection) throws -> [String: Int] {
    var counts = [String: Int]()
    try db.forEach("SELECT status,count(*) n,sum(foodProbable) food FROM visits GROUP BY status") {
      row in
      counts[row.string("status") ?? ""] = row.int("n") ?? 0
      counts["all", default: 0] += row.int("n") ?? 0
      counts["food", default: 0] += row.int("food") ?? 0
    }
    return counts
  }

  private static func visitPage<Row>(
    _ db: SQLiteConnection, filter: String, cursor: (time: Double, id: String)?,
    restaurantID: String?,
    limit: Int, projection: String, decode: (SQLRow) -> Row
  ) throws -> [Row] {
    var whereSQL = ["1"]
    var args = [SQLValue]()
    if filter == "Food" {
      whereSQL.append("v.foodProbable=1")
    } else if filter != "All" {
      whereSQL.append("v.status=?")
      args.append(.text(filter.lowercased()))
    }
    if let restaurantID {
      whereSQL.append("v.restaurantId=?")
      args.append(.text(restaurantID))
    }
    if let cursor {
      whereSQL.append("(v.startTime,v.id)<(?,?)")
      args += [.real(cursor.time), .text(cursor.id)]
    }
    var page = [Row]()
    try db.forEach(
      "\(projection) FROM visits v \(visitJoins) WHERE \(whereSQL.joined(separator: " AND ")) ORDER BY v.startTime DESC,v.id DESC LIMIT ?",
      args + [.integer(Int64(limit))]
    ) { page.append(decode($0)) }
    return page
  }
}

/// The visit-history list only retains values it presents or needs for pagination.
struct JournalVisitSummary: Identifiable, Sendable {
  let id, status: String
  let name, eventTitle: String?
  let startMilliseconds: Double
  var start: Date { Date(timeIntervalSince1970: startMilliseconds / 1_000) }
  let timeZone: TimeZone?
  let photoCount: Int
  let food, allDay: Bool
  let preview: [String]

  init(_ row: SQLRow) {
    id = row.string("id") ?? ""
    status = row.string("status") ?? "pending"
    name = row.string("name")
    // Clean once on the database actor when the page is read.
    eventTitle = row.string("calendarEventTitle").map(CalendarTitleCleaner.cleanEventTitle)
    startMilliseconds = row.double("startTime") ?? 0
    if let latitude = row.double("centerLat"), let longitude = row.double("centerLon") {
      timeZone = JournalTimeZone.find(latitude: latitude, longitude: longitude)
    } else {
      timeZone = nil
    }
    photoCount = row.int("photoCount") ?? 0
    food = row.int("foodProbable") == 1
    allDay = row.int("calendarEventIsAllDay") == 1
    preview = JournalVisit.photoIDs(row)
  }
}
