import Foundation

/// Exercise the real import writer and export receipts without accessing EventKit.
actor PalateCalendar {
  struct StaleEnrichment: Error {}
  static let authorized = true
  static let selectedIDs: Set<String>? = []
  let context = "fixture"
  var matchesCache: (key: String, date: Date, value: [CalendarCandidate])?
  var nameIndex: (key: Data, names: [String: [String]])?
  var mutationInProgress = false

  func invalidate() { matchesCache = nil }
  func recentEvents(
    start: Double, end: Double, excluding excluded: Set<String>, guide: [String: [String]],
    progress: @escaping ReportImportProgress
  ) async throws -> [(event: CalendarMatchingEvent, name: String)] {
    try Task.checkCancellation()
    return []
  }
}
