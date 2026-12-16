import Foundation

/// The manifest contains every pending ID. Only the requested rows hold full cards.
struct JournalReviewQueue: Sendable {
  struct Filter: Equatable, Sendable {
    let food: Bool
    let restaurant: Bool
    var activeCount: Int { (food ? 1 : 0) + (restaurant ? 1 : 0) }
  }

  let manifest: JournalReviewManifest
  let keys: [JournalReviewManifest.Entry]
  let exactCount: Int
  let eligibleMaps: Set<String>
  let restoredID: String?

  init(manifest: JournalReviewManifest, filter: Filter, restoredID: String? = nil) {
    self.manifest = manifest
    var visible = manifest.matching(food: filter.food, restaurant: filter.restaurant)
    exactCount = visible.prefix { $0.matchedRestaurant != nil }.count
    // Undo can turn a pinned exact match into a manual choice excluded by Food.
    // Show just that card after the exact matches without changing the user's filters.
    if let restoredID, !visible.contains(where: { $0.id == restoredID }),
      let restored = manifest.entries.first(where: { $0.id == restoredID })
    {
      visible.insert(restored, at: exactCount)
      self.restoredID = restoredID
    } else {
      self.restoredID = nil
    }
    keys = visible
    eligibleMaps = Set(keys.dropFirst(exactCount).prefix(8).map(\.id))
  }

  func page(
    _ db: SQLiteConnection, range: Range<Int>, previous: [JournalReviewRow]
  ) throws -> [JournalReviewRow] {
    let entries = keys[range]
    // SQLite keys compare byte-for-byte. Using the UTF-8 bytes avoids reusing
    // a different visit whose ID has a canonically equivalent spelling.
    var rows = Dictionary(uniqueKeysWithValues: previous.map { (Data($0.id.utf8), $0) })
    let missing = entries.filter { rows[Data($0.id.utf8)] == nil }
    let ids = missing.map(\.id)
    let visits = try JournalReviewManifest.hydrate(db, ids: ids)
    let places = try JournalReviewManifest.suggestions(db, ids: ids)
    let exact = Dictionary(
      uniqueKeysWithValues: missing.compactMap { entry in
        entry.exact.map { (Data(entry.id.utf8), $0) }
      })
    for visit in visits {
      try Task.checkCancellation()
      let key = Data(visit.id.utf8)
      var guide = places[visit.id] ?? []
      // Undo retains the saved restaurant. It may never have been a nearby suggestion.
      if let id = visit.restaurantID ?? visit.suggestedID,
        !guide.contains(where: { $0.id == id }), let primary = try JournalRead.place(db, id: id)
      {
        guide.append(primary)
      }
      rows[key] = JournalReviewRow(visit: visit, guide: guide, exact: exact[key])
    }
    return entries.compactMap { rows[Data($0.id.utf8)] }
  }
}
