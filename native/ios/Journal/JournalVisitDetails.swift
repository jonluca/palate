import Foundation

/// One visit and its related data, read together on the journal database actor.
struct JournalVisitDetails: Sendable {
  let visit: JournalVisit
  let primary: JournalPlace?
  let guide: [JournalPlace]
  let ids: [String]
  let videos: [String: Double]
  let unscanned: Int
  let canScan, hasLabels: Bool
  let timeZone: TimeZone?
  private(set) var options: JournalNearby.Options

  var award: String {
    if let award = visit.originalAward?.trimmingCharacters(in: .whitespacesAndNewlines), !award.isEmpty { return award }
    return primary?.award ?? ""
  }

  func choice(selectedID: String?) -> JournalPlace? {
    // Undo retains the saved restaurant, which can differ from the original suggestion.
    if visit.restaurantID != nil { return primary }
    let selected = options.places.first { $0.id == selectedID }
    return selected ?? options.recommended ?? primary ?? options.places.first
  }

  // Match titles only when new places arrive, never while rendering or typing notes.
  @concurrent func includingNearby(_ maps: [JournalPlace]) async -> Self {
    guard !maps.isEmpty, visit.status == "pending", visit.restaurantID == nil else { return self }
    var details = self
    details.options = JournalNearby.options(guide: guide, maps: maps, visit: visit)
    return details
  }

  static func load(_ db: SQLiteConnection, id: String) throws -> Self? {
    let args = [SQLValue.text(id)]
    guard let row = try db.first("\(JournalRead.visitSQL) WHERE v.id=?", args) else {
      return nil
    }
    let visit = JournalVisit(row)
    let restaurantID = visit.restaurantID ?? (visit.status == "confirmed" ? nil : visit.suggestedID)
    let primary = try restaurantID.flatMap { try JournalRead.place(db, id: $0) }
    var guide = [JournalPlace]()
    var options = JournalNearby.Options(places: [], recommended: nil)
    if visit.status == "pending" {
      guide = try JournalReviewManifest.suggestions(db, ids: [id])[id] ?? []
      if visit.restaurantID == nil {
        if let primary, !guide.contains(where: { $0.id == primary.id }) {
          guide.append(primary)
        }
        options = JournalNearby.options(guide: guide, maps: [], visit: visit)
      }
    }

    var ids = [String]()
    var videos = [String: Double]()
    var unscanned = 0
    var canScan = false
    var hasLabels = false
    var photoTimeZone: TimeZone?
    try db.forEach(
      """
      SELECT p.id,p.mediaType,p.duration,p.latitude,p.longitude,
        CASE WHEN p.foodDetected IS NULL THEN p.foodDetectionFailureCount END failures,
       (CASE WHEN json_valid(p.allLabels) THEN json_array_length(p.allLabels)>0 ELSE 0 END
         OR (?2 IS 1 AND p.foodDetected=1 AND CASE WHEN json_valid(p.foodLabels) THEN json_array_length(p.foodLabels)>0 ELSE 0 END)) hasLabels
      FROM photos p WHERE p.visitId=?1 ORDER BY \(JournalRead.photoOrder)
      """, args + [.integer(visit.food ? 1 : 0)]
    ) { row in
      try Task.checkCancellation()
      guard let asset = row.string("id") else { return }
      ids.append(asset)
      if row.string("mediaType") == "video" { videos[asset] = row.double("duration") ?? -1 }
      if let failures = row.int("failures") {
        unscanned += 1
        if failures < PalateSchema.foodRetryLimit { canScan = true }
      }
      if row.int("hasLabels") == 1 { hasLabels = true }
      if photoTimeZone == nil, let lat = row.double("latitude"), let lon = row.double("longitude") {
        photoTimeZone = JournalTimeZone.find(latitude: lat, longitude: lon)
      }
    }
    return Self(
      visit: visit, primary: primary, guide: guide, ids: ids, videos: videos,
      unscanned: unscanned, canScan: canScan, hasLabels: hasLabels, timeZone: photoTimeZone ?? visit.timeZone,
      options: options)
  }
}
