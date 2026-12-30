import Foundation

public enum CalendarMatchingTimestamp {
  /// ECMAScript Date's TimeClip range: 100,000,000 days on either side of the epoch.
  static let maximumAbsoluteMilliseconds = 8_640_000_000_000_000.0

  public static func isSupported(_ value: Double) -> Bool {
    value.isFinite && abs(value) <= maximumAbsoluteMilliseconds
  }
}

public struct CalendarEventQueryWindow: Equatable, Sendable {
  public let startDateMs: Double
  public let endDateMs: Double

  public init(startDateMs: Double, endDateMs: Double) {
    self.startDateMs = startDateMs
    self.endDateMs = endDateMs
  }
}

/// EventKit silently truncates predicates longer than four years to their first four years.
/// Fixed three-year windows stay safely below that limit, including across leap years.
public enum CalendarEventQueryWindowPlanner {
  public static let maximumWindowMilliseconds = 3 * 365 * 24 * 60 * 60 * 1_000.0

  public static func windows(startDateMs: Double, endDateMs: Double) -> [CalendarEventQueryWindow] {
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
