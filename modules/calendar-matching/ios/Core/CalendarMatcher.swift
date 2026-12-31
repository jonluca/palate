import Foundation

struct CalendarMatcher {
  private struct IndexedEvent {
    let event: CalendarMatchingEvent
    var baseScore: Int?
    var latestEnd: Double
  }

  private var events: [IndexedEvent]
  private let buffer: Double

  private var titles = [Int: CalendarMatchName]()
  private var names = [Data: CalendarMatchName]()

  init(eligibleEvents: [CalendarMatchingEvent], buffer: Double) {
    self.buffer = buffer
    var sorted = eligibleEvents.compactMap { event -> IndexedEvent? in
      guard event.startDateMs.isFinite, event.endDateMs.isFinite else { return nil }
      var trimmed = event
      trimmed.title = CalendarJavaScriptWhitespace.trim(event.title)
      return IndexedEvent(event: trimmed, latestEnd: trimmed.endDateMs)
    }
    sorted.sort {
      let a = $0.event, b = $1.event
      return (a.startDateMs, a.endDateMs, a.id) < (b.startDateMs, b.endDateMs, b.id)
    }
    // A long event only widens searches while it can still overlap the visit.
    var latestEnd = -Double.infinity
    for i in sorted.indices {
      latestEnd = max(latestEnd, sorted[i].latestEnd)
      sorted[i].latestEnd = latestEnd
    }
    self.events = sorted
  }

  private func firstOverlap(_ visit: CalendarMatchingVisit) -> Int? {
    guard visit.startTimeMs.isFinite, visit.endTimeMs.isFinite, !buffer.isNaN else { return nil }
    var low = 0, high = events.count
    while low < high {
      let mid = low + (high - low) / 2
      if events[mid].latestEnd + buffer <= visit.startTimeMs {
        low = mid + 1
      } else {
        high = mid
      }
    }
    guard low < events.count, events[low].event.startDateMs - buffer < visit.endTimeMs
    else { return nil }
    return low
  }

  func overlaps(_ visit: CalendarMatchingVisit) -> Bool { firstOverlap(visit) != nil }

  private mutating func score(_ index: Int, for visit: CalendarMatchingVisit) -> Int {
    let event = events[index].event
    let base = events[index].baseScore ?? CalendarMatchingEventEvaluator.baseScore(event)
    events[index].baseScore = base
    return base + CalendarMatchingEventEvaluator.proximityScore(
      event, visitStartMs: visit.startTimeMs, visitEndMs: visit.endTimeMs)
  }

  mutating func match(_ visit: CalendarMatchingVisit) -> CalendarVisitMatch? {
    guard let first = firstOverlap(visit) else { return nil }
    // The first prefix maximum past the visit start is itself an overlap. Most
    // visits have no second event, so avoid scanning their notes for ranking.
    var ranked = [(index: first, score: 0)]
    for index in (first + 1)..<events.count {
      let event = events[index].event
      if event.startDateMs - buffer >= visit.endTimeMs { break }
      guard event.endDateMs + buffer > visit.startTimeMs else { continue }
      if ranked.count == 1 { ranked[0].score = score(first, for: visit) }
      ranked.append((index, score(index, for: visit)))
    }

    // Stable sort preserves start, end and identifier order for score ties.
    ranked.sort { $0.score > $1.score }
    let fallback = CalendarVisitMatch(visitId: visit.id, event: events[ranked[0].index].event, suggestedRestaurantId: nil)
    guard !visit.suggestedRestaurants.isEmpty else { return fallback }
    let restaurants = visit.suggestedRestaurants.map { restaurant in
      let key = Data(restaurant.name.utf8)
      let name = names[key] ?? CalendarMatchName(restaurant.name)
      names[key] = name
      return (restaurant.id, name)
    }
    // Any exact match wins over even the best-scoring fuzzy match.
    for compare in [CalendarMatchName.matchesExactly, CalendarMatchName.matchesFuzzily] {
      for (index, _) in ranked {
        let event = events[index].event
        let title = titles[index] ?? CalendarMatchName(eventTitle: event.title)
        titles[index] = title
        guard title.display.utf16.count >= 3 else { continue }
        if let match = restaurants.first(where: { compare(title)($0.1) }) {
          return CalendarVisitMatch(visitId: visit.id, event: event, suggestedRestaurantId: match.0)
        }
      }
    }
    return fallback
  }
}
