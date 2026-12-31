import Foundation

/// Exercise the real import writer and export receipts without accessing EventKit.
actor PalateCalendar {
  static let authorized = true
  let context = "fixture"
  var matchesCache: (key: String, date: Date, value: [CalendarCandidate])?
  var nameIndex: (key: Data, names: [String: [String]])?
  var mutationInProgress = false

  func invalidate() { matchesCache = nil }
  func recentEvents(start: Double, end: Double, progress: ReportImportProgress) async throws -> [CalendarMatchingEvent] {
    try Task.checkCancellation()
    return []
  }
}
