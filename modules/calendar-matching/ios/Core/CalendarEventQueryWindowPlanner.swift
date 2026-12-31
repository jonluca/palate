/// EventKit silently truncates predicates longer than four years to their first four years.
/// Fixed three-year windows stay safely below that limit, including across leap years.
enum CalendarEventQueryWindowPlanner {
  static let maximumWindowMilliseconds = 3 * 365 * 24 * 60 * 60 * 1_000.0

  static func windows(startDateMs: Double, endDateMs: Double) -> [CalendarEventQueryWindow] {
    var result: [CalendarEventQueryWindow] = []
    append(start: startDateMs, end: endDateMs, to: &result)
    return result
  }

  static func append(start: Double, end: Double, to result: inout [CalendarEventQueryWindow]) {
    precondition(
      CalendarMatchingTimestamp.isSupported(start) && CalendarMatchingTimestamp.isSupported(end)
        && end >= start)
    var current = start
    repeat {
      let next = min(current + maximumWindowMilliseconds, end)
      result.append(.init(startDateMs: current, endDateMs: next))
      current = next
    } while current < end
  }
}
