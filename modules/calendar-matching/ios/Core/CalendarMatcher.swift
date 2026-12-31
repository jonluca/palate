import Foundation

struct CalendarMatcher {
  private struct IndexedEvent {
    let event: CalendarMatchingEvent
    let baseScore: Int
    var latestEnd: Double
  }

  private let events: [IndexedEvent]
  private let buffer: Double

  private var titles = [Int: CalendarMatchName]()
  private var names = [Data: CalendarMatchName]()

  init(eligibleEvents: [CalendarMatchingEvent], buffer: Double) {
    self.buffer = buffer
    var sorted = eligibleEvents.compactMap { event -> IndexedEvent? in
      guard event.startDateMs.isFinite, event.endDateMs.isFinite else { return nil }
      var trimmed = event
      trimmed.title = CalendarJavaScriptWhitespace.trim(event.title)
      return IndexedEvent(
        event: trimmed, baseScore: CalendarMatchingEventEvaluator.baseScore(trimmed),
        latestEnd: trimmed.endDateMs)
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

  mutating func match(_ visit: CalendarMatchingVisit) -> CalendarVisitMatch? {
    guard let first = firstOverlap(visit) else { return nil }
    var ranked = [(index: Int, score: Int)]()
    for index in first..<events.count {
      let event = events[index].event
      if event.startDateMs - buffer >= visit.endTimeMs { break }
      guard event.endDateMs + buffer > visit.startTimeMs else { continue }
      let score = events[index].baseScore + CalendarMatchingEventEvaluator.proximityScore(
        event, visitStartMs: visit.startTimeMs, visitEndMs: visit.endTimeMs)
      ranked.append((index, score))
    }

    // Stable sort preserves start, end and identifier order for score ties.
    ranked.sort { $0.score > $1.score }
    guard let best = ranked.first else { return nil }
    let fallback = CalendarVisitMatch(visitId: visit.id, event: events[best.index].event, suggestedRestaurantId: nil)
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
