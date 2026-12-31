/// Read nearby date ranges together, while retaining the original query boundaries
/// that determine which occurrence wins when more than one has the same identifier.
struct CalendarEnrichmentPlan {
  static let buffer = 1_800_000.0
  static let pageSize = 128

  struct Batch {
    let range: CalendarEventQueryWindow
    let windows: ArraySlice<CalendarEventQueryWindow>

    func firstWindow(start: Double, end: Double) -> Int? {
      var low = windows.startIndex, high = windows.endIndex
      while low < high {
        let mid = low + (high - low) / 2
        if windows[mid].endDateMs <= start { low = mid + 1 } else { high = mid }
      }
      return low < windows.endIndex && windows[low].startDateMs < end ? low : nil
    }
  }

  let batches: [Batch]
  let visitCount: Int

  init(visits: [CalendarMatchingVisit]) throws {
    visitCount = visits.count
    let day = 86_400_000.0
    let maxSpan = 90 * day
    let windows = try CalendarVisitEventQueryWindowPlanner.windows(
      visits: visits, bufferMilliseconds: Self.buffer, coalescingGapMilliseconds: day)
    var result: [Batch] = []
    var first = windows.startIndex
    while first < windows.endIndex {
      var last = first
      // Amortize EventKit's per-request overhead without bridging long gaps or
      // loading years of unrelated events for a small incremental refresh.
      while last + 1 < windows.endIndex,
        windows[last + 1].startDateMs - windows[last].endDateMs <= 30 * day,
        windows[last + 1].endDateMs - windows[first].startDateMs <= maxSpan
      {
        last += 1
      }
      // Daily visits can form a single multi-year window. Split its fetches
      // too, retaining the original boundaries for events spanning a split.
      var start = windows[first].startDateMs
      repeat {
        let end = min(start + maxSpan, windows[last].endDateMs)
        let range = CalendarEventQueryWindow(startDateMs: start, endDateMs: end)
        result.append(Batch(range: range, windows: windows[first...last]))
        start = end
      } while start < windows[last].endDateMs
      first = last + 1
    }
    batches = result
  }

  enum Stage: Sendable, Equatable {
    case reading(completed: Int, total: Int)
    case matching(completed: Int, total: Int)
    case saving, finished
  }

  struct Progress: Sendable, Equatable {
    let stage: Stage
    let fraction: Double
  }

  // Count complete EventKit reads, journal pages and the final atomic commit.
  // Never round up to a displayed 100% while the transaction can still roll back.
  private func progress(_ stage: Stage, completed: Int) -> Progress {
    let pages = (visitCount + Self.pageSize - 1) / Self.pageSize
    let total = batches.count + pages + 1
    return Progress(stage: stage, fraction: min(0.99, Double(completed) / Double(total)))
  }

  func reading(_ count: Int) -> Progress {
    progress(.reading(completed: count, total: batches.count), completed: count)
  }

  func matching(_ count: Int) -> Progress {
    let pages = (count + Self.pageSize - 1) / Self.pageSize
    return progress(.matching(completed: count, total: visitCount), completed: batches.count + pages)
  }

  var saving: Progress { Progress(stage: .saving, fraction: matching(visitCount).fraction) }
  static let finished = Progress(stage: .finished, fraction: 1)
}
