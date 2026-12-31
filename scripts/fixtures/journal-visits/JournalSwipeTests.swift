import Foundation

enum JournalSwipeTests {
  static func checkQueue(_ db: SQLiteConnection) throws {
    try db.script(
      """
      SAVEPOINT review;
      UPDATE visits SET calendarEventTitle='Guide A' WHERE status='pending' AND startTime%4=0;
      """)
    let manifest = try JournalReviewManifest.load(db)
    let filter = JournalReviewQueue.Filter(food: true, restaurant: true)
    let restored = manifest.entries.first { !$0.food && $0.exact == nil }!.id
    var queue = JournalReviewQueue(manifest: manifest, filter: filter, restoredID: restored)
    var remaining = queue.keys
    let hiddenCount = manifest.entries.count - remaining.count
    var loaded = 12
    func remove(_ ids: Set<String>) throws {
      let expectedLoaded = remaining.prefix(loaded).filter { !ids.contains($0.id) }.count
      queue = queue.removing(ids, loaded: &loaded)
      remaining.removeAll { ids.contains($0.id) }
      let manual = remaining.drop(while: { $0.exact != nil })
      precondition(loaded == expectedLoaded && queue.visibleCount == remaining.count)
      precondition(queue.pendingCount == remaining.count + hiddenCount)
      precondition(queue.exactCount == remaining.count - manual.count)
      precondition(queue.exactMatches().map(\.id) == remaining.prefix(queue.exactCount).map(\.id))
      precondition(queue.eligibleMaps == Set(manual.prefix(8).map(\.id)))
      let refreshed = queue.remainingManifest()
      precondition(refreshed.entries.count == queue.pendingCount)
      precondition(!refreshed.entries.contains { ids.contains($0.id) })
      for start in stride(from: 0, to: remaining.count, by: 13) {
        let range = start..<min(remaining.count, start + 13)
        let page = try queue.page(db, range: range, previous: [])
        precondition(page.map(\.id) == remaining[range].map(\.id))
      }
    }

    // Out-of-order swipes, approval beyond the loaded page, and pinned Undo.
    precondition(queue.exactCount > loaded && queue.restoredID == restored)
    try remove([remaining[6].id])
    try remove([remaining[0].id])
    // Another filter may hide a card while its decision is being saved.
    var before = loaded
    let hidden = manifest.entries.first { !$0.food && $0.exact == nil && $0.id != restored }!
    let raced = queue.removing([hidden.id], loaded: &before)
    precondition(before == loaded && raced.visibleCount == queue.visibleCount)
    precondition(raced.pendingCount == queue.pendingCount - 1)
    precondition(!raced.remainingManifest().entries.contains { $0.id == hidden.id })
    let exact = queue.exactMatches()
    do {
      try JournalReviewManifest.approve(db, records: [exact[0], exact[0]])
      preconditionFailure("An approval must contain distinct visit IDs")
    } catch is StorageError {}
    try JournalReviewManifest.approve(db, records: exact)
    try remove(Set(exact.map(\.id)))
    precondition(loaded == 0 && queue.exactCount == 0)
    loaded = 16
    try remove([restored])
    precondition(queue.restoredID == nil)
    try remove([remaining[2].id, remaining[8].id])
    try remove(Set(remaining.map(\.id)))
    let all = JournalReviewQueue(manifest: queue.remainingManifest(), filter: .init(food: false, restaurant: false))
    precondition(all.visibleCount == hiddenCount && hiddenCount > 0)
    try db.script("ROLLBACK TO review; RELEASE review;")
    print("Passed sparse review decisions, filter changes, pinned Undo and bulk confirmation")
  }

  static func run(_ first: JournalPlace, _ second: JournalPlace) {
    func drag(_ x: CGFloat, _ y: CGFloat = 0) -> CGSize { CGSize(width: x, height: y) }
    let skip = ReviewSwipeTrack(start: drag(-12, 3), choiceID: nil)
    let confirm = ReviewSwipeTrack(start: drag(12, 3), choiceID: first.id)
    func decision(
      _ track: ReviewSwipeTrack, _ x: CGFloat, _ y: CGFloat = 0,
      speed: CGFloat = 0, width: CGFloat = 370, choice: JournalPlace? = first
    ) -> JournalVisit.Status? {
      let result = track.decision(at: drag(x, y), velocity: speed, width: width, choice: choice)
      if case .confirm(let place) = result { precondition(place.id == first.id) }
      return result?.status
    }

    // A short flick past the old threshold is safe, regardless of its speed.
    precondition(decision(skip, -114, speed: -2400) == nil)
    precondition(decision(confirm, 114, speed: 2400) == nil)
    precondition(decision(skip, -155) == nil)
    precondition(decision(confirm, 155) == nil)
    precondition(decision(skip, -156, 12, choice: nil) == .rejected)
    precondition(decision(confirm, 156, -12) == .confirmed)
    precondition(decision(confirm, 156, width: 410) == nil)
    precondition(decision(skip, -220, width: 0) == nil)

    // A vertical or ambiguous start can't turn into a swipe. Reversing direction
    // or pulling back while the card is still displaced also cancels a decision.
    for start in [drag(1, 11), drag(-9, 9), drag(11, -8)] {
      let scroll = ReviewSwipeTrack(start: start, choiceID: first.id)
      precondition(scroll.offset(for: drag(220, 25), width: 370) == 0)
      precondition(decision(scroll, -220) == nil && decision(scroll, 220) == nil)
    }
    precondition(decision(confirm, 220, -180) == nil)
    precondition(decision(skip, 220) == nil && decision(confirm, -220) == nil)
    precondition(decision(skip, -210, speed: 500) == nil)
    precondition(decision(confirm, 210, speed: -500) == nil)
    precondition(skip.offset(for: drag(-50), width: 370) == -42)
    precondition(confirm.offset(for: drag(50), width: 370) == 42)

    let missing = ReviewSwipeTrack(start: drag(14), choiceID: nil)
    precondition(missing.offset(for: drag(220), width: 370) == 0)
    precondition(decision(missing, 220) == nil)
    precondition(decision(confirm, 220, choice: nil) == nil)
    precondition(decision(confirm, 220, choice: second) == nil)
    print("Review swipe direction, distance, reversal and restaurant selection checks passed")
  }
}
