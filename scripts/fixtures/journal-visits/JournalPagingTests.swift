import Foundation

enum JournalPagingTests {
  @MainActor static func run(_ db: SQLiteConnection) throws {
    let pages = JournalPageWindow<String>()
    let first = pages.request(filter: "all", revision: 0)
    let initial = pages.begin(first)!
    pages.succeed(first)
    precondition(first.count == 64 && pages.begin(first) == nil)
    // Checking the healthy list must not observe the next request and force a redraw.
    var requestReads = 0
    func currentRequest() -> JournalPageWindow<String>.Request {
      requestReads += 1
      return pages.request(filter: "all", revision: 0)
    }
    precondition(!pages.hasFailed(currentRequest()) && requestReads == 0)
    pages.advance(near: 55, loadedCount: 64, request: first)
    precondition(pages.request(filter: "all", revision: 0) == first)
    pages.advance(near: 56, loadedCount: 64, request: first)
    let second = pages.request(filter: "all", revision: 0)
    precondition(second.count == 128 && pages.isAppend(second))
    let stale = pages.begin(second)!
    precondition(!pages.accepts(initial))
    pages.fail(second)
    precondition(pages.displayed == first && pages.failed == second)
    precondition(pages.hasFailed(currentRequest()) && !pages.hasFailed(first))
    let retry = pages.begin(second)!
    precondition(!pages.accepts(stale) && pages.accepts(retry) && pages.failed == nil)
    pages.succeed(second)
    let edited = pages.request(filter: "all", revision: 1)
    precondition(edited.count == 128 && !pages.isAppend(edited))
    let edit = pages.begin(edited)!
    let filtered = pages.request(filter: "food", revision: 1)
    precondition(filtered.count == 64 && !pages.isAppend(filtered))
    let newRead = pages.begin(filtered)!
    precondition(!pages.accepts(edit) && pages.accepts(newRead))
    pages.succeed(filtered)
    precondition(pages.begin(filtered, refresh: true) != nil)

    // Pin a calendar match even when that visit would fail the food filter.
    try db.execute("UPDATE visits SET calendarEventTitle='Guide A',foodProbable=0 WHERE id='v007'")
    let all = try JournalReviewManifest.load(db)
    let queue = JournalReviewQueue(manifest: all, filter: .init(food: false, restaurant: false))
    precondition(queue.exactCount == 1 && queue.keys.first?.id == "v007")
    precondition(queue.eligibleMaps.count == 8 && !queue.eligibleMaps.contains("v007"))
    let firstRows = try queue.page(db, range: 0..<64, previous: [])
    let remaining = try queue.page(db, range: 64..<queue.keys.count, previous: [])
    precondition((firstRows + remaining).map(\.id) == queue.keys.map(\.id))
    precondition(firstRows[0].exact?.id == "A" && firstRows[0].options.places.isEmpty)
    let food = JournalReviewQueue(manifest: all, filter: .init(food: true, restaurant: true))
    let reused = try food.page(db, range: food.keys.indices, previous: firstRows)
    precondition(reused.map(\.id) == food.keys.map(\.id) && reused.first?.exact?.id == "A")
    precondition(
      reused.dropFirst().allSatisfy { $0.options.recommended?.id == ($0.visit.restaurantID ?? "A") })
    // Undo kept B on this visit. Review must offer it even though the only suggestion was A.
    let restored = reused.first { $0.id == "v001" }!
    precondition(restored.options.places.contains { $0.id == "B" }, "Saved B missing after Undo")
    try db.execute("UPDATE visits SET calendarEventTitle='Guide A' WHERE id='v001'")
    try db.execute("DELETE FROM visit_suggested_restaurants WHERE visitId='v010'")
    let current = try JournalReviewManifest.load(db)
    precondition(current.exact.map(\.id) == ["v007"], "Bulk approval would replace saved B with A")
    let refreshed = JournalReviewQueue(
      manifest: current, filter: .init(food: false, restaurant: false))
    let cards = try refreshed.page(db, range: refreshed.keys.indices, previous: [])
    let conflicting = cards.first { $0.id == "v001" }!
    precondition(conflicting.options.recommended?.id == "A")
    precondition(conflicting.choice(in: conflicting.options, selectedID: nil)?.id == "B")
    precondition(conflicting.choice(in: conflicting.options, selectedID: "A")?.id == "A")
    let primaryOnly = cards.first { $0.id == "v010" }!
    precondition(primaryOnly.choice(in: primaryOnly.options, selectedID: nil)?.id == "A")

    // The user can return a visit to Review while an older approval prompt is open.
    try db.execute("UPDATE visits SET restaurantId='B' WHERE id='v007'")
    do {
      try db.transaction { try JournalReviewManifest.approve(db, records: current.exact) }
      preconditionFailure("Stale approval replaced a newer restaurant selection")
    } catch is StorageError {}
    let pending = try JournalVisitDetails.load(db, id: "v007")!
    precondition(pending.visit.status == "pending" && pending.visit.restaurantID == "B")
    let afterUndo = try JournalReviewManifest.load(db)
    let restoredQueue = JournalReviewQueue(
      manifest: afterUndo, filter: .init(food: true, restaurant: true), restoredID: "v007")
    precondition(restoredQueue.exactCount == 0 && restoredQueue.keys.first?.id == "v007")
    precondition(restoredQueue.keys.dropFirst().allSatisfy(\.food))
    precondition(JournalNearby.nameKey("東京") != JournalNearby.nameKey("寿司"))
    print("Passed page retries, stale reads, refresh depth and Review filtering")
  }
}
