import Foundation

struct JournalPlaceSearch: Sendable {
  private let term: String
  private let needle: [UInt16]
  var isEmpty: Bool { needle.isEmpty }

  init(_ value: String) {
    term = Self.normalized(value)
    needle = Array(term.utf16)
  }

  private static func normalized(_ value: String) -> String {
    let key = CalendarNameNormalizer.normalize(value)
    return key.isEmpty ? value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : key
  }

  func score(_ name: String) -> Double {
    guard !isEmpty else { return 0 }
    let value = Self.normalized(name)
    if value == term { return 1 }
    guard !value.isEmpty else { return 0 }
    let length = value.utf16.count
    let maximum = Double(max(length, needle.count))
    if value.contains(term) || term.contains(value) {
      // Reward substrings without letting a partial match outrank an exact name.
      return 0.3 + 0.7 * Double(min(length, needle.count)) / maximum
    }
    var previous = Array(0...needle.count)
    var current = previous
    for (i, char) in value.utf16.enumerated() {
      current[0] = i + 1
      for j in needle.indices {
        current[j + 1] = min(
          current[j] + 1, previous[j + 1] + 1, previous[j] + (char == needle[j] ? 0 : 1))
      }
      swap(&previous, &current)
    }
    return 1 - Double(previous[needle.count]) / maximum
  }
}
