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
    let primary: Bool
    let photoCount: Int
    let calendar: Bool
    let suggestionCount: Int
    let fuzzy: Bool
    let matchedRestaurant: MatchedRestaurant?
    var exact: JournalPlace? { matchedRestaurant?.place }
    var priority: Int { (suggestionCount > 0 || primary ? 0 : 2) + (food ? 0 : 1) }
  }
  let entries: [Entry]
  var exact: [Entry] { entries.filter { $0.matchedRestaurant != nil } }

  func matching(food: Bool, restaurant: Bool) -> [Entry] {
    guard food || restaurant else { return entries }
    return entries.filter {
      $0.matchedRestaurant != nil || ((!food || $0.food) && (!restaurant || $0.suggestionCount > 0))
    }
  }

  func removing(_ ids: Set<String>) -> Self {
    Self(entries: entries.filter { !ids.contains($0.id) })
  }

  static func load(_ db: SQLiteConnection) throws -> Self {
    try load(db, quickOrder: false)
  }

  private static func load(_ db: SQLiteConnection, quickOrder: Bool) throws -> Self {
    let sql = """
      SELECT v.id,v.startTime,v.photoCount,v.foodProbable,v.suggestedRestaurantId IS NOT NULL hasPrimary,
           coalesce(v.calendarEventTitle,'')<>'' hasCalendar,
           EXISTS(SELECT 1 FROM visit_suggested_restaurants s JOIN michelin_restaurants m
                    ON m.id=s.restaurantId WHERE s.visitId=v.id) hasSuggestions FROM visits v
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
    var suggestionRows = 0
    // An exact calendar title cannot override a different restaurant kept by Undo.
    try db.forEach(
      """
      SELECT v.id visitId,v.calendarEventTitle title,m.id,m.name,m.latitude,m.longitude,m.address,m.cuisine
      FROM visits v JOIN visit_suggested_restaurants s ON s.visitId=v.id JOIN michelin_restaurants m ON m.id=s.restaurantId
      WHERE v.status='pending' AND v.calendarEventTitle IS NOT NULL AND v.calendarEventTitle<>''
        AND (v.restaurantId IS NULL OR v.restaurantId=m.id) ORDER BY v.id,s.distance,m.id
      """
    ) { row in
      if suggestionRows.isMultiple(of: 256) { try Task.checkCancellation() }
      suggestionRows += 1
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
        let event = PreparedReviewName.event(title)
        let restaurant = PreparedReviewName.restaurant(name)
        flags = (
          CalendarRestaurantNameMatcher.isExactMatch(
            normalizedCalendar: event.exact, cleanedRestaurant: restaurant.stripped,
            normalizedRestaurant: restaurant.exact),
          CalendarRestaurantNameMatcher.isFuzzyMatch(
            normalizedFirst: event.fuzzy, normalizedSecond: restaurant.fuzzy)
        )
        if matchesForPair.count < 4096 { matchesForPair[key] = flags }
      }
      if flags.exact, match.exact == nil, let placeID = row.string("id") {
        let place = places[placeID] ?? MatchedRestaurant(row)
        places[placeID] = place
        match.exact = place
      }
      if flags.fuzzy { match.fuzzy = true }
      if match.exact != nil || match.fuzzy { calendarMatches[id] = match }
    }
    // SQLite streams visits newest first. Retain that order in each review-priority group.
    // Time and binary ID order already come from SQLite. Within each category
    // fuzzy matches precede the other entries, followed by the four review priorities.
    let prioritiesPerCategory = 8
    var groups = Array(repeating: [Entry](), count: quickOrder ? 8 : 24)
    var total = 0
    try db.forEach(sql) { row in
      if total.isMultiple(of: 256) { try Task.checkCancellation() }
      let id = row.string("id") ?? ""
      let match = calendarMatches[id]
      total += 1
      let entry = Entry(
        id: id, startMilliseconds: row.double("startTime") ?? 0,
        food: row.int("foodProbable") == 1,
        primary: row.int("hasPrimary") == 1,
        photoCount: row.int("photoCount") ?? 0,
        calendar: row.int("hasCalendar") == 1,
        suggestionCount: row.int("hasSuggestions") ?? 0, fuzzy: match?.fuzzy ?? false,
        matchedRestaurant: match?.exact)
      let category = quickOrder || entry.matchedRestaurant != nil ? 0 : entry.calendar ? 1 : 2
      let rank = category * prioritiesPerCategory + (entry.fuzzy ? 0 : 4) + entry.priority
      groups[rank].append(entry)
    }
    var entries = [Entry]()
    entries.reserveCapacity(total)
    for group in groups { entries.append(contentsOf: group) }
    return Self(entries: entries)
  }

  static func quickActions(_ db: SQLiteConnection) throws -> (
    [Entry], [String: Set<String>], [String]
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
    order.sort { counts[$0]!.count > counts[$1]!.count }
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
    var id: String?
    var scores = [String: Double]()
    var order = [String]()
    var valid = true
    var previousJSON: String?
    var previousLabels: [Label]?
    func finishVisit() {
      guard valid, let id else { return }
      result[id] = Array(order.sorted(by: { scores[$0]! > scores[$1]! }).prefix(5))
    }
    try db.forEach(
      """
      SELECT p.visitId,p.foodLabels FROM photos p
      WHERE p.visitId IN (SELECT id FROM visits WHERE status='pending' AND foodProbable=1)
        AND p.foodDetected=1 AND p.foodLabels IS NOT NULL ORDER BY p.visitId
      """
    ) { row in
      guard let visit = row.string("visitId") else { return }
      if id?.utf8.elementsEqual(visit.utf8) != true {
        finishVisit()
        id = visit
        order.removeAll(keepingCapacity: true)
        scores.removeAll(keepingCapacity: true)
        valid = true
      }
      guard valid, let json = row.string("foodLabels") else { return }
      if previousJSON?.utf8.elementsEqual(json.utf8) != true {
        previousLabels = try? decoder.decode([Label].self, from: Data(json.utf8))
        previousJSON = json
      }
      guard let labels = previousLabels else {
        valid = false
        return
      }
      for label in labels {
        if scores[label.label] == nil { order.append(label.label) }
        scores[label.label] = max(scores[label.label] ?? -.infinity, label.confidence)
      }
    }
    finishVisit()
    return result
  }

  static func hydrate(_ db: SQLiteConnection, ids: [String]) throws -> [JournalVisit] {
    guard !ids.isEmpty else { return [] }
    let json = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    return try db.rows(
      "\(JournalRead.visitSelect) FROM json_each(?) page CROSS JOIN visits v ON v.id=page.value \(JournalRead.visitJoins) WHERE v.status='pending' ORDER BY CAST(page.key AS INTEGER)",
      [.text(json)]
    ).map(JournalVisit.init)
  }

  static func suggestions(_ db: SQLiteConnection, ids: [String]) throws -> [String: [JournalPlace]]
  {
    guard !ids.isEmpty else { return [:] }
    let json = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    var result = [String: [JournalPlace]]()
    try db.forEach(
      """
      SELECT s.visitId,json_extract(json_array(s.distance),'$[0]') suggestedDistance,m.* FROM json_each(?) page CROSS JOIN visit_suggested_restaurants s ON s.visitId=page.value
      JOIN michelin_restaurants m ON m.id=s.restaurantId ORDER BY page.key,s.distance,m.id
      """, [.text(json)]
    ) { row in
      if let id = row.string("visitId") { result[id, default: []].append(JournalPlace(row)) }
    }
    return result
  }

  static func previewVideos(_ db: SQLiteConnection, visits: [JournalVisit]) throws -> [String:
    Double]
  {
    let ids = visits.flatMap(\.preview)
    guard !ids.isEmpty else { return [:] }
    let json = String(decoding: try JSONEncoder().encode(ids), as: UTF8.self)
    var videos = [String: Double]()
    try db.forEach(
      "SELECT p.id,p.duration FROM json_each(?) page CROSS JOIN photos p ON p.id=page.value WHERE p.mediaType='video'",
      [.text(json)]
    ) { row in
      if let id = row.string("id") { videos[id] = row.double("duration") ?? -1 }
    }
    return videos
  }

  static func approve(_ db: SQLiteConnection, records: [Entry]) throws {
    // The confirmation dialog may outlive a calendar edit or a second review.
    // Recheck its matches in the same write transaction as the confirmations.
    let current = try load(db).exact
    let matches = Dictionary(uniqueKeysWithValues: current.map { (Data($0.id.utf8), $0) })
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
