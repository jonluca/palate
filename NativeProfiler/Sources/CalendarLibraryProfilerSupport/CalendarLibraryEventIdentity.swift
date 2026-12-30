import Foundation

public struct CalendarLibraryEventIdentity: Comparable, Hashable, Sendable {
  let calendarItemIdentifier: String
  let startDateMilliseconds: Int64
  let endDateMilliseconds: Int64

  public static func < (lhs: Self, rhs: Self) -> Bool {
    (lhs.calendarItemIdentifier, lhs.startDateMilliseconds, lhs.endDateMilliseconds)
      < (rhs.calendarItemIdentifier, rhs.startDateMilliseconds, rhs.endDateMilliseconds)
  }
}

extension CalendarLibraryEventIdentity {
  init?(identifier: String, start: Date?, end: Date?) {
    guard !identifier.isEmpty, let start, let end, start <= end,
      let lower = Int64(exactly: (start.timeIntervalSince1970 * 1_000).rounded()),
      let upper = Int64(exactly: (end.timeIntervalSince1970 * 1_000).rounded())
    else { return nil }
    self.init(calendarItemIdentifier: identifier, startDateMilliseconds: lower, endDateMilliseconds: upper)
  }
}
