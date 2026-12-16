import Foundation

/// Exercise the real import writer without accessing EventKit.
actor PalateCalendar {
  static let authorized = true
  let context = "fixture"
  var matchesCache: (key: String, date: Date, value: [CalendarCandidate])?
  var nameIndex: (key: Data, names: [String: [String]])?

  func records(start: Double, end: Double) -> [CalendarMatchingEvent] { [] }
}
