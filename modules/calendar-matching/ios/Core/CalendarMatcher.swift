import Foundation

public struct CalendarMatcher {
  private struct IndexedEvent {
    let event: CalendarMatchingEvent
    let baseScore: Int
    var latestEnd: Double
  }

  private let events: [IndexedEvent]
  private let buffer: Double

  public static func match(
    visits: [CalendarMatchingVisit],
    events: [CalendarMatchingEvent],
    bufferMilliseconds: Double = 30 * 60 * 1_000
  ) -> [CalendarVisitMatch] {
    guard !visits.isEmpty else { return [] }
    return CalendarMatcher(events: events, buffer: bufferMilliseconds).matches(visits)
  }

  /// Matches events that have already passed the native EventKit eligibility filter.
  public static func matchEligibleEvents(
    visits: [CalendarMatchingVisit],
    events: [CalendarMatchingEvent],
    bufferMilliseconds: Double = 30 * 60 * 1_000
  ) -> [CalendarVisitMatch] {
    guard !visits.isEmpty else { return [] }
    return CalendarMatcher(events: events, buffer: bufferMilliseconds, eligible: true).matches(visits)
  }

  init(events: [CalendarMatchingEvent], buffer: Double, eligible: Bool = false) {
    self.buffer = buffer
    var sorted = events.compactMap { event -> IndexedEvent? in
      guard event.startDateMs.isFinite, event.endDateMs.isFinite,
        eligible || CalendarMatchingEventEvaluator.isEligible(event)
      else { return nil }
      let trimmed = event.trimmingTitle()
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

  func matches(_ visits: [CalendarMatchingVisit]) -> [CalendarVisitMatch] {
    guard !events.isEmpty else { return [] }
    var titles = [Int: CalendarMatchName]()
    var names = [Data: CalendarMatchName]()
    var ranked = [(index: Int, score: Int)]()
    var results = [CalendarVisitMatch]()
    results.reserveCapacity(visits.count)

    for visit in visits {
      guard let first = firstOverlap(visit) else { continue }
      let hasSuggestions = !visit.suggestedRestaurants.isEmpty
      var best = first, bestScore = Int.min
      ranked.removeAll(keepingCapacity: true)
      for index in first..<events.count {
        let event = events[index].event
        if event.startDateMs - buffer >= visit.endTimeMs { break }
        guard event.endDateMs + buffer > visit.startTimeMs else { continue }
        let score = events[index].baseScore + CalendarMatchingEventEvaluator.proximityScore(
          event, visitStartMs: visit.startTimeMs, visitEndMs: visit.endTimeMs)
        if hasSuggestions {
          ranked.append((index, score))
        } else if score > bestScore {
          best = index
          bestScore = score
        }
      }

      var restaurantID: String?
      if hasSuggestions {
        // Stable sorting preserves start, end and identifier order for score ties.
        ranked.sort { $0.score > $1.score }
        guard let fallback = ranked.first else { continue }
        best = fallback.index
        let restaurants = visit.suggestedRestaurants.map { restaurant in
          let key = Data(restaurant.name.utf8)
          let name = names[key] ?? CalendarMatchName(restaurant.name)
          names[key] = name
          return (restaurant.id, name)
        }
        // An exact match on any candidate beats even the best-scoring fuzzy match.
        matching: for exact in [true, false] {
          for (index, _) in ranked {
            let title = titles[index] ?? CalendarMatchName(eventTitle: events[index].event.title)
            titles[index] = title
            guard title.display.utf16.count >= 3 else { continue }
            if let match = restaurants.first(where: {
              exact ? title.matchesExactly($0.1) : title.matchesFuzzily($0.1)
            }) {
              best = index
              restaurantID = match.0
              break matching
            }
          }
        }
      }
      results.append(.init(visitId: visit.id, event: events[best].event, suggestedRestaurantId: restaurantID))
    }
    return results
  }
}
