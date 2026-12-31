import Foundation

struct JournalReviewManifest: Sendable {
  // Entries are sorted, filtered and retained for the whole queue. Share the details of
  // repeated matches instead of embedding the full restaurant struct in every entry.
  final class MatchedRestaurant: Sendable {
    let place: JournalPlace
    init(_ row: SQLRow) { place = JournalPlace(row) }
  }
  struct Entry: Identifiable, Sendable {
    let id: String
    let startMilliseconds: Double
    var time: Date { Date(timeIntervalSince1970: startMilliseconds / 1000) }
    let food: Bool
    let photoCount: Int
    let matched: Bool
    let matchedRestaurant: MatchedRestaurant?
    var exact: JournalPlace? { matchedRestaurant?.place }
    var priority: Int { (matched ? 0 : 2) + (food ? 0 : 1) }
  }
  let entries: [Entry]
  var exact: [Entry] { entries.filter { $0.matchedRestaurant != nil } }

  func matching(food: Bool, restaurant: Bool) -> [Entry] {
    guard food || restaurant else { return entries }
    return entries.filter {
      $0.matchedRestaurant != nil || ((!food || $0.food) && (!restaurant || $0.matched))
    }
  }

  func removing(_ ids: Set<String>) -> Self {
    Self(entries: entries.filter { !ids.contains($0.id) })
  }

  static func load(_ db: SQLiteConnection, quickOrder: Bool = false) throws -> Self {
    try load(db, quickOrder: quickOrder, validating: nil)
  }

  private static func load(_ db: SQLiteConnection, quickOrder: Bool, validating ids: [String]?) throws -> Self {
    // A bulk approval must re-run the same matching logic inside its transaction.
    // Start both reads at the approved IDs so neither scans unrelated pending visits.
    let source = ids == nil ? "visits v" : "json_each(?) requested CROSS JOIN visits v ON v.id=requested.value"
    let parameters: [SQLValue] = try ids.map { [try .json($0)] } ?? []
    let sql = """
      SELECT v.id,v.startTime,v.photoCount,v.foodProbable,
           coalesce(v.calendarEventTitle,'')<>'' hasCalendar,
           v.suggestedRestaurantId IS NOT NULL OR EXISTS(SELECT 1 FROM visit_suggested_restaurants s JOIN michelin_restaurants m
                    ON m.id=s.restaurantId WHERE s.visitId=v.id) hasSuggestions FROM \(source)
      WHERE status='pending' ORDER BY v.startTime DESC,v.id
      """
    struct Match {
      var exact: MatchedRestaurant?
      var fuzzy = false
    }
    struct Pair: Hashable { let title, name: String }
    var calendarMatches = [String: Match]()
    var places = [String: MatchedRestaurant]()
    var matchesForPair = [Pair: (exact: Bool, fuzzy: Bool)]()
    // An exact calendar title cannot override a different restaurant kept by Undo.
    try db.forEach(
      """
      SELECT v.id visitId,v.calendarEventTitle title,m.id,m.name,m.latitude,m.longitude,m.address,m.cuisine
      FROM \(source) JOIN visit_suggested_restaurants s ON s.visitId=v.id JOIN michelin_restaurants m ON m.id=s.restaurantId
      WHERE v.status='pending' AND v.calendarEventTitle IS NOT NULL AND v.calendarEventTitle<>''
        AND (v.restaurantId IS NULL OR v.restaurantId=m.id) ORDER BY v.id,s.distance,m.id
      """, parameters
    ) { row in
      try Task.checkCancellation()
      guard let id = row.string("visitId"), let title = row.string("title"),
        let name = row.string("name")
      else { return }
      var match = calendarMatches[id] ?? Match()
      guard match.exact == nil || !match.fuzzy else { return }
      let key = Pair(title: title, name: name)
      let flags: (exact: Bool, fuzzy: Bool)
      if let cached = matchesForPair[key] {
        flags = cached
      } else {
        let event = CalendarMatchName.event(title)
        let restaurant = CalendarMatchName.restaurant(name)
        flags = (event.matchesExactly(restaurant), event.matchesFuzzily(restaurant))
        if matchesForPair.count < 4096 { matchesForPair[key] = flags }
      }
      if flags.exact, match.exact == nil, let placeID = row.string("id") {
        let place = places[placeID] ?? MatchedRestaurant(row)
        places[placeID] = place
        match.exact = place
      }
      match.fuzzy = match.fuzzy || flags.fuzzy
      calendarMatches[id] = match
    }
    // SQLite streams visits newest first, breaking ties by binary ID. Preserve that order per rank.
    var groups = Array(repeating: [Entry](), count: 24)
    try db.forEach(sql, parameters) { row in
      try Task.checkCancellation()
      let id = row.string("id") ?? ""
      let match = calendarMatches[id]
      let entry = Entry(
        id: id, startMilliseconds: row.double("startTime") ?? 0,
        food: row.int("foodProbable") == 1,
        photoCount: row.int("photoCount") ?? 0,
        matched: row.int("hasSuggestions") == 1,
        matchedRestaurant: match?.exact)
      let category = quickOrder || entry.matchedRestaurant != nil ? 0 : row.int("hasCalendar") == 1 ? 1 : 2
      let rank = category * 8 + (match?.fuzzy == true ? 0 : 4) + entry.priority
      groups[rank].append(entry)
    }
    return Self(entries: groups.flatMap { $0 })
  }

  static func quickActions(_ db: SQLiteConnection) throws -> (
    entries: [Entry], labels: [String: Set<String>], order: [String]
  ) {
    let entries = try load(db, quickOrder: true).entries
    let labelsByVisit = try Self.foodLabels(db)
    var counts = [String: Set<String>]()
    var order = [String]()
    for entry in entries {
      for label in labelsByVisit[entry.id] ?? [] {
        if counts[label] == nil { order.append(label) }
        counts[label, default: []].insert(entry.id)
      }
    }
    order.sort { counts[$0, default: []].count > counts[$1, default: []].count }
    return (entries, counts, order)
  }

  // Review's food labels use the five highest-confidence labels per food visit,
  // with first occurrence breaking ties. Only positively classified photos contribute.
  private static func foodLabels(_ db: SQLiteConnection) throws -> [String: [String]] {
    struct Label: Decodable {
      let label: String
      let confidence: Double
    }
    let decoder = JSONDecoder()
    var result = [String: [String]]()
    // Group one visit at a time. A malformed photo invalidates its whole visit.
    var previous: (json: String, labels: [String])?
    try db.forEach(
      """
      SELECT p.visitId, json_group_array(CASE WHEN json_valid(p.foodLabels) THEN json(p.foodLabels) END) labels
      FROM photos p
      WHERE p.visitId IN (SELECT id FROM visits WHERE status='pending' AND foodProbable=1)
        AND p.foodDetected=1 AND p.foodLabels IS NOT NULL GROUP BY p.visitId
      """
    ) { row in
      guard let visit = row.string("visitId"), let json = row.string("labels") else { return }
      if let previous, previous.json.utf8.elementsEqual(json.utf8) {
        result[visit] = previous.labels
        return
      }
      guard let photos = try? decoder.decode([[Label]].self, from: Data(json.utf8)) else { return }
      var scores = [String: Double]()
      var order = [String]()
      for item in photos.joined() {
        if scores[item.label] == nil { order.append(item.label) }
        scores[item.label] = max(scores[item.label] ?? -.infinity, item.confidence)
      }
      order.sort { scores[$0, default: 0] > scores[$1, default: 0] }
      let labels = Array(order.prefix(5))
      result[visit] = labels
      previous = (json, labels)
    }
    return result
  }

  static func hydrate(_ db: SQLiteConnection, ids: [String]) throws -> [JournalVisit] {
    guard !ids.isEmpty else { return [] }
    return try db.rows(
      "\(JournalRead.visitSelect) FROM json_each(?) page CROSS JOIN visits v ON v.id=page.value \(JournalRead.visitJoins) WHERE v.status='pending' ORDER BY CAST(page.key AS INTEGER)",
      [.json(ids)], map: JournalVisit.init)
  }

  static func suggestions(_ db: SQLiteConnection, ids: [String]) throws -> [String: [JournalPlace]] {
    guard !ids.isEmpty else { return [:] }
    var result = [String: [JournalPlace]]()
    try db.forEach(
      """
      SELECT s.visitId,s.distance suggestedDistance,m.* FROM json_each(?) page CROSS JOIN visit_suggested_restaurants s ON s.visitId=page.value
      JOIN michelin_restaurants m ON m.id=s.restaurantId ORDER BY page.key,s.distance,m.id
      """, [.json(ids)]
    ) { row in
      if let id = row.string("visitId") { result[id, default: []].append(JournalPlace(row)) }
    }
    return result
  }

  static func previewVideos(_ db: SQLiteConnection, visits: [JournalVisit]) throws -> [String: Double] {
    let ids = visits.flatMap(\.preview)
    guard !ids.isEmpty else { return [:] }
    var videos = [String: Double]()
    try db.forEach(
      "SELECT p.id,p.duration FROM json_each(?) page CROSS JOIN photos p ON p.id=page.value WHERE p.mediaType='video'",
      [.json(ids)]
    ) { row in
      if let id = row.string("id") { videos[id] = row.double("duration") ?? -1 }
    }
    return videos
  }

  static func approve(_ db: SQLiteConnection, records: [Entry]) throws {
    // The confirmation dialog may outlive a calendar edit or a second review.
    // Recheck its matches in the same write transaction as the confirmations.
    guard !records.isEmpty else { return }
    let ids = Set(records.map { Data($0.id.utf8) })
    guard ids.count == records.count else { throw StorageError("A visit was selected more than once.") }
    let verified = try load(db, quickOrder: false, validating: records.map(\.id))
    let matches = Dictionary(uniqueKeysWithValues: verified.exact.lazy.map { (Data($0.id.utf8), $0) })
    for record in records {
      guard let match = matches[Data(record.id.utf8)], let place = match.exact,
        place.id == record.exact?.id, match.startMilliseconds == record.startMilliseconds
      else {
        throw StorageError("The matching visits changed. Please review them again.")
      }
      try JournalWrite.confirm(db, visitID: match.id, date: match.time, place: place)
    }
  }
}
