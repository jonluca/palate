import Foundation

public enum CalendarLibraryReferenceWindowPlanner {
  public static func windows(
    startDate: Date,
    endDate: Date,
    maximumWindowDays: Int
  ) -> [DateInterval] {
    guard maximumWindowDays > 0, endDate > startDate,
      startDate.timeIntervalSince1970.isFinite, endDate.timeIntervalSince1970.isFinite
    else { return [] }

    let maximumWindowSeconds = Double(maximumWindowDays) * CalendarLibraryDateRange.secondsPerDay
    var windows: [DateInterval] = []
    var windowStart = startDate
    while windowStart < endDate {
      let proposedEnd = windowStart.addingTimeInterval(maximumWindowSeconds)
      guard proposedEnd > windowStart else { return [] }
      let windowEnd = min(proposedEnd, endDate)
      windows.append(DateInterval(start: windowStart, end: windowEnd))
      windowStart = windowEnd
    }
    return windows
  }
}
