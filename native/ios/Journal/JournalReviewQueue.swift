import Foundation

/// The manifest contains every pending ID. Only the requested rows hold full cards.
struct JournalReviewQueue: Sendable {
  struct Filter: Equatable, Sendable {
    let food: Bool
    let restaurant: Bool
    var activeCount: Int { (food ? 1 : 0) + (restaurant ? 1 : 0) }
  }

  private let manifest: JournalReviewManifest
  private let filter: Filter
  // Keep the original order immutable. Most swipes consume the head of one
  // contiguous range. A later card can leave a hole without moving the tail.
  let keys: [JournalReviewManifest.Entry]
  private let manualStart: Int
  private var active: IndexSet
  private(set) var restoredID: String?
  private(set) var eligibleMaps: Set<String>
  var exactCount: Int { active.count(in: 0..<manualStart) }
  var visibleCount: Int { active.count }
  var pendingCount: Int { manifest.entries.count - (keys.count - active.count) }

  init(manifest: JournalReviewManifest, filter: Filter, restoredID: String? = nil) {
    self.manifest = manifest
    self.filter = filter
    var visible = manifest.matching(food: filter.food, restaurant: filter.restaurant)
    manualStart = visible.prefix { $0.matchedRestaurant != nil }.count
    // Undo can turn a pinned exact match into a manual choice excluded by Food.
    // Show just that card after the exact matches without changing the user's filters.
    if let restoredID, !visible.contains(where: { $0.id == restoredID }),
      let restored = manifest.entries.first(where: { $0.id == restoredID })
    {
      visible.insert(restored, at: manualStart)
      self.restoredID = restoredID
    } else {
      self.restoredID = nil
    }
    keys = visible
    active = IndexSet(integersIn: keys.indices)
    eligibleMaps = Set(keys.dropFirst(manualStart).prefix(8).map(\.id))
  }

  func removing(_ ids: Set<String>, loaded: inout Int) -> Self {
    guard !ids.isEmpty else { return self }
    var updated = self
    var removed = IndexSet()
    let loadedBefore = loaded
    for (offset, index) in active.enumerated() where ids.contains(keys[index].id) {
      removed.insert(index)
      if offset < loadedBefore { loaded -= 1 }
      if removed.count == ids.count { break }
    }
    // A filter change can finish while a decision is being saved. Drop hidden
    // targets too, so switching filters again cannot restore a reviewed visit.
    if removed.count < ids.count {
      return Self(manifest: remainingManifest().removing(ids), filter: filter, restoredID: restoredID)
    }
    updated.active.subtract(removed)
    if let restoredID, ids.contains(restoredID) { updated.restoredID = nil }
    if !eligibleMaps.isDisjoint(with: ids) {
      let manual = updated.active.intersection(IndexSet(integersIn: manualStart..<keys.count))
      updated.eligibleMaps = Set(manual.prefix(8).map { keys[$0].id })
    }
    return updated
  }

  // Only a filter change needs to combine the original hidden rows with the
  // surviving visible ones. This happens on the database actor, off the UI.
  func remainingManifest() -> JournalReviewManifest {
    guard active.count < keys.count else { return manifest }
    let reviewed = IndexSet(integersIn: keys.indices).subtracting(active)
    return manifest.removing(Set(reviewed.map { keys[$0].id }))
  }

  func exactMatches() -> [JournalReviewManifest.Entry] {
    active.prefix(while: { $0 < manualStart }).map { keys[$0] }
  }

  // Page offsets count live entries. Skip entire ranges at once, including
  // the untouched suffix of a large queue, instead of walking previous pages.
  private func entries(in range: Range<Int>) -> [JournalReviewManifest.Entry] {
    var offset = 0
    var result = [JournalReviewManifest.Entry]()
    result.reserveCapacity(range.count)
    for run in active.rangeView {
      let end = offset + run.count
      if end > range.lowerBound {
        let start = run.lowerBound + max(0, range.lowerBound - offset)
        let stop = run.lowerBound + min(run.count, range.upperBound - offset)
        result.append(contentsOf: keys[start..<stop])
      }
      if end >= range.upperBound { break }
      offset = end
    }
    return result
  }

  func page(
    _ db: SQLiteConnection, range: Range<Int>, previous: [JournalReviewRow]
  ) throws -> [JournalReviewRow] {
    let entries = entries(in: range)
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
