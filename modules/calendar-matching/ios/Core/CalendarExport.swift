import Foundation

struct CalendarExport: Sendable {
  let visitID, title: String
  let startMs, endMs: Double
  let location, visitNotes: String?

  static let markerPrefix = "[Palate Export] Visit ID: "
  static func marker(for visitID: String) -> String { markerPrefix + visitID }

  var notes: String {
    [visitNotes, Self.marker(for: visitID)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n\n")
  }

  var interval: DateInterval? {
    guard CalendarMatchingTimestamp.isSupported(startMs), CalendarMatchingTimestamp.isSupported(endMs),
      startMs <= endMs else { return nil }
    return DateInterval(start: Date(timeIntervalSince1970: startMs / 1000),
                        end: Date(timeIntervalSince1970: endMs / 1000))
  }
}
