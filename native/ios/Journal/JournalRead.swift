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
  private static let visitColumns = "v.*,r.name restaurantName,m.name suggestedName"
  static let visitSelect = "SELECT \(visitColumns),\(previewSelection(count: 3))"

  private static func previewSelection(count: Int) -> String {
    "(SELECT json_group_array(id) FROM (SELECT p.id FROM photos p WHERE p.visitId=v.id ORDER BY \(photoOrder) LIMIT \(count))) preview"
  }

  static let visitJoins =
    "LEFT JOIN restaurants r ON r.id=v.restaurantId LEFT JOIN michelin_restaurants m ON m.id=v.suggestedRestaurantId"
  static let visitSQL = "SELECT \(visitColumns) FROM visits v \(visitJoins)"
  static let placeColumns = """
    COALESCE(r.id,m.id) id, COALESCE(r.name,m.name) name, COALESCE(r.latitude,m.latitude) latitude,
    COALESCE(r.longitude,m.longitude) longitude, CASE WHEN r.id IS NULL THEN m.address ELSE r.address END address,
    CASE WHEN r.id IS NULL THEN m.cuisine ELSE r.cuisine END cuisine,
    r.phone,r.website,r.priceLevel,r.notes,m.location,\(currentAward) award
    """
  static func place(_ db: SQLiteConnection, id: String) throws -> JournalPlace? {
    try db.first(
      """
      WITH item(id) AS (VALUES(?)) SELECT \(placeColumns) FROM item
      LEFT JOIN restaurants r ON r.id=item.id LEFT JOIN michelin_restaurants m ON m.id=item.id
      WHERE r.id IS NOT NULL OR m.id IS NOT NULL
      """, [.text(id)]
    ).map(JournalPlace.init)
  }

  private static func contains(_ column: String, query: String) -> String {
    if query.isEmpty { return "?1=''" }
    let unicode =
      "(length(CAST(\(column) AS BLOB))>length(\(column)) AND palate_contains_lowercase(\(column),?1))"
    return query.utf8.allSatisfy { $0 < 128 }
      ? "(instr(lower(\(column)),?1)>0 OR \(unicode))" : unicode
  }

  enum Sort: String, CaseIterable, Sendable {
    case recent = "Recent", confirmed = "Recently Confirmed", name = "A–Z", visits = "Most Visits"
  }

  enum Stars: String, CaseIterable, Sendable {
    case all = "All", one = "1 star", two = "2 stars", three = "3 stars"
    case lost = "Lost Stars", gained = "Gained Stars"
  }

  static func home(
    _ db: SQLiteConnection, query: String, sort: Sort, stars: Stars, offset: Int, limit: Int = 64
  ) throws -> [JournalPlace] {
    let query = query.lowercased()
    let order = switch sort {
    case .recent: "lastVisit DESC"
    case .confirmed: "confirmed DESC, lastVisit DESC"
    case .name: "name COLLATE palate_locale, lastVisit DESC"
    case .visits: "visitCount DESC, lastVisit DESC"
    }
    let star = { (column: String) in
      "CASE WHEN \(column) LIKE '%3 Star%' THEN 3 WHEN \(column) LIKE '%2 Star%' THEN 2 WHEN \(column) LIKE '%1 Star%' THEN 1 ELSE 0 END"
    }
    let current = star("award")
    let previous = star("coalesce(nullif(previousAward,''),award)")
    let filter = switch stars {
    case .all: "1"
    case .one: "\(current)=1"
    case .two: "\(current)=2"
    case .three: "\(current)=3"
    case .lost: "\(previous)>\(current)"
    case .gained: "\(previous)<\(current)"
    }
    let previousAward = """
      (SELECT v.awardAtVisit FROM visits v WHERE v.restaurantId=r.id AND v.status='confirmed'
        AND v.awardAtVisit IS NOT NULL ORDER BY v.startTime,v.id LIMIT 1)
      """
    let filtersAward = stars != .all
    let comparesAwards = stars == .lost || stars == .gained
    let awardColumn = filtersAward ? ", \(currentAward) award" : ""
    let priorColumn = comparesAwards ? ", \(previousAward) previousAward" : ""
    let filterGuide = filtersAward ? "LEFT JOIN michelin_restaurants m ON m.id=r.id" : ""
    // The existing restaurant/status/time index groups visits in place. Only one sort
    // needs to fetch updatedAt from each visit; hydrate full cards after paging.
    let confirmed = sort == .confirmed ? ", max(updatedAt) confirmed" : ""
    let sortName = sort == .name ? ",r.name" : ""
    // Count this snapshot once. SQLite can then limit the sorted page without a window over every match.
    return try db.rows(
      """
      WITH summary AS (
        SELECT restaurantId id, count(*) visitCount, max(startTime) lastVisit \(confirmed)
        FROM visits INDEXED BY idx_visits_restaurant_status_time
        WHERE restaurantId IS NOT NULL AND status='confirmed' GROUP BY restaurantId
      ), matches AS (
        SELECT s.* \(sortName) \(awardColumn) \(priorColumn)
        FROM summary s CROSS JOIN restaurants r ON r.id=s.id
        \(filterGuide) WHERE \(contains("r.name",query:query))
      ), filtered AS MATERIALIZED (
        SELECT * FROM matches WHERE \(filter)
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
      """, [.text(query), .integer(Int64(limit)), .integer(Int64(offset))], map: JournalPlace.init)
  }

  struct GuideSearchPage: Sendable {
    let revision: Int
    let query: String
    let results: [JournalPlace]
    // Keep only the current search's row IDs, never a second set of restaurant cards.
    fileprivate let candidateRows: String?
  }

  static func search(
    _ db: SQLiteConnection, _ query: String, revision: Int, previous: GuideSearchPage? = nil
  ) throws -> GuideSearchPage {
    let empty = GuideSearchPage(revision: revision, query: query, results: [], candidateRows: nil)
    guard !query.isEmpty else { return empty }
    var source = "michelin_restaurants m"
    let needle = query.lowercased()
    let ascii = query.utf8.allSatisfy { (32...126).contains($0) }
    var parameters: [SQLValue] = [.text(needle)]
    if let previous, previous.revision == revision, !previous.query.isEmpty {
      // A longer printable-ASCII literal can only narrow an exhaustive result. Unicode
      // composition can change the last character, so those queries use the full catalog.
      if query.utf8.elementsEqual(previous.query.utf8) { return previous }
      if ascii, query.utf8.starts(with: previous.query.utf8) {
        guard !previous.results.isEmpty else { return empty }
        if let candidates = previous.candidateRows {
          source = "json_each(?2) prior CROSS JOIN michelin_restaurants m ON m.rowid=prior.value"
          parameters.append(.text(candidates))
        } else if previous.results.count < 50 {
          source = "json_each(?2) prior CROSS JOIN michelin_restaurants m ON m.id=prior.value"
          parameters.append(try .json(previous.results.map(\.id)))
        }
      }
    }
    var from = """
      FROM \(source) WHERE \(active) AND \(contains("m.name", query: needle))
        AND NOT EXISTS(SELECT 1 FROM visits v WHERE v.restaurantId=m.id AND v.status='confirmed')
      """
    // Preserve matches beyond the displayed 50 for the next keystroke. Skip single letters,
    // and fall back to a direct search if the candidate list would exceed the memory budget.
    var candidates: String?
    if ascii, query.utf8.count > 1, let page = try db.first(
      "SELECT count(*) n,json_group_array(rid) ids FROM (SELECT m.rowid rid \(from) LIMIT 8193)", parameters),
      let count = page.int("n"), count <= 8192, let ids = page.string("ids")
    {
      guard count > 0 else { return empty }
      try Task.checkCancellation()
      candidates = ids
      from = "FROM json_each(?1) items CROSS JOIN michelin_restaurants m ON m.rowid=items.value"
      parameters = [.text(ids)]
    }
    let results = try db.rows(
      """
      SELECT m.* \(from)
      ORDER BY m.name COLLATE palate_locale,m.id COLLATE palate_locale LIMIT 50
      """, parameters, map: JournalPlace.init)
    return GuideSearchPage(revision: revision, query: query, results: results, candidateRows: candidates)
  }

  static func searchedVisits(_ db: SQLiteConnection, name: String, offset: Int) throws
    -> [JournalPlace]
  {
    guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
    let name = name.lowercased()
    // Test the name once per saved restaurant. The (restaurantId, status, startTime DESC)
    // index supplies its last visit in one seek, and only the visible page needs counts.
    return try db.rows(
      """
      WITH page AS MATERIALIZED (
        SELECT r.id,
          (SELECT v.startTime FROM visits v WHERE v.restaurantId=r.id AND v.status='confirmed'
            ORDER BY v.startTime DESC LIMIT 1) lastVisit
        FROM restaurants r
        WHERE \(contains("r.name", query: name)) AND lastVisit IS NOT NULL
        ORDER BY lastVisit DESC,r.id LIMIT 64 OFFSET ?2
      )
      SELECT \(placeColumns),page.lastVisit,
        (SELECT count(*) FROM visits v WHERE v.restaurantId=page.id AND v.status='confirmed') visitCount
      FROM page JOIN restaurants r ON r.id=page.id LEFT JOIN michelin_restaurants m ON m.id=r.id
      ORDER BY page.lastVisit DESC,page.id
      """, [.text(name), .integer(Int64(offset))], map: JournalPlace.init)
  }

  struct MergeGroup: Identifiable, Sendable, Equatable {
    let id: String
    let name: String
    var sources: [String] = []
  }

  static func duplicateVisits(_ db: SQLiteConnection) throws -> [MergeGroup] {
    var result = [MergeGroup]()
    var group: MergeGroup?
    var restaurant: String?
    var end = -Double.infinity
    try db.forEach(
      """
      SELECT v.id,v.restaurantId,r.name,v.startTime,v.endTime FROM visits v JOIN restaurants r ON r.id=v.restaurantId
      WHERE v.status='confirmed' ORDER BY v.restaurantId,v.startTime,v.id
      """
    ) { row in
      guard let id = row.string("id"), let place = row.string("restaurantId"),
        let start = row.double("startTime"), let finish = row.double("endTime")
      else { return }
      if place == restaurant, start - end <= 43_200_000 {
        group?.sources.append(id)
        end = max(end, finish)
      } else {
        if let group, !group.sources.isEmpty { result.append(group) }
        restaurant = place
        group = MergeGroup(id: id, name: row.string("name") ?? "")
        end = finish
      }
    }
    if let group, !group.sources.isEmpty { result.append(group) }
    return result
  }

  // At most 50 rows on either side can reach the final page. Use the time index
  // in both directions and break equal-distance ties by visit ID.
  static func mergeCandidates(_ db: SQLiteConnection, for visit: JournalVisit) throws -> [JournalVisit] {
    try db.rows(
      """
      WITH prior AS (
        SELECT id FROM visits WHERE id<>?1 AND startTime<=?2 ORDER BY startTime DESC,id LIMIT 50
      ), following AS (
        SELECT id FROM visits WHERE id<>?1 AND startTime>?2 ORDER BY startTime,id LIMIT 50
      )
      SELECT \(visitColumns),\(previewSelection(count: 1))
      FROM (SELECT id FROM prior UNION ALL SELECT id FROM following) choices
      CROSS JOIN visits v ON v.id=choices.id \(visitJoins)
      ORDER BY abs(v.startTime-?2),v.id LIMIT 50
      """, [.text(visit.id), .real(visit.startMilliseconds)], map: JournalVisit.init)
  }

  enum HistoryFilter: String, CaseIterable, Sendable { case all, confirmed, pending, rejected, food }

  static func visits(
    _ db: SQLiteConnection, after: JournalVisit?, restaurantID: String, limit: Int = 64
  ) throws -> [JournalVisit] {
    try history(db, filter: .confirmed, after: after, limit: limit, restaurantID: restaurantID)
  }

  static func historyCounts(_ db: SQLiteConnection) throws -> [HistoryFilter: Int] {
    var counts = [HistoryFilter: Int]()
    try db.forEach("SELECT status,count(*) n,sum(foodProbable=1) food FROM visits GROUP BY status") { row in
      let count = row.int("n") ?? 0
      if let status = row.string("status").flatMap(HistoryFilter.init) { counts[status] = count }
      counts[.all, default: 0] += count
      counts[.food, default: 0] += row.int("food") ?? 0
    }
    return counts
  }

  static func history(
    _ db: SQLiteConnection, filter: HistoryFilter, after: JournalVisit?, limit: Int, restaurantID: String? = nil
  ) throws -> [JournalVisit] {
    var condition: String
    var args = [SQLValue]()
    switch filter {
    case .all: condition = "1"
    case .food: condition = "v.foodProbable=1"
    default:
      condition = "v.status=?"
      args.append(.text(filter.rawValue))
    }
    if let restaurantID {
      condition += " AND v.restaurantId=?"
      args.append(.text(restaurantID))
    }
    if let after {
      condition += " AND (v.startTime,v.id)<(?,?)"
      args += [.real(after.startMilliseconds), .text(after.id)]
    }
    let preview = previewSelection(count: restaurantID == nil ? 3 : 4)
    return try db.rows(
      """
      SELECT \(visitColumns),\(preview) FROM visits v \(visitJoins)
      WHERE \(condition) ORDER BY v.startTime DESC,v.id DESC LIMIT ?
      """, args + [.integer(Int64(limit))], map: JournalVisit.init)
  }
}
