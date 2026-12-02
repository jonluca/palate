import Foundation

enum ReservationFields {
  static func hash(_ value: String) -> String {
    let hash = value.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }
    return String(abs(Int64(hash)), radix: 36)
  }

  static func id(_ value: String) -> String {
    String(
      value.lowercased().replacingOccurrences(
        of: "[^a-z0-9_-]+", with: "-", options: .regularExpression
      )
      .trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(80))
  }

  static func captures(_ pattern: String, _ value: String) -> [String]? {
    guard let expression = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
      let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
    else { return nil }
    return (0..<match.numberOfRanges).map { i in
      Range(match.range(at: i), in: value).map { String(value[$0]) } ?? ""
    }
  }

  static func booking(
    provider: ReservationProvider, name: String, sourceID: String, venueID: String,
    date: Date, address: String? = nil, seats: Int? = nil, latitude: Double? = nil,
    longitude: Double? = nil, website: String? = nil, localStart: String? = nil
  ) -> ProviderBooking {
    let ms = date.timeIntervalSince1970 * 1000
    let raw = id(sourceID)
    let source = provider.source + ":" + (raw.isEmpty ? hash(sourceID) : raw)
    return ProviderBooking(
      id: provider.source + "-" + hash(source + ":" + String(Int64(ms.rounded()))),
      sourceEventId: source, sourceName: provider.source, restaurantName: name,
      restaurantId: provider.source + "-" + id(venueID), address: address, startTime: ms,
      endTime: ms + 7_200_000, partySize: seats, latitude: latitude, longitude: longitude,
      website: website, localStart: localStart)
  }

  static func formatter(_ pattern: String, zone: TimeZone = .gmt) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = zone
    formatter.dateFormat = pattern
    formatter.isLenient = false
    return formatter
  }

  private static let patterns = [
    "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "EEE, MMM d, yyyy h:mm a",
    "EEEE, MMMM d, yyyy h:mm a", "MMM d yyyy h:mm a",
  ]
  private static let formatters = Dictionary(
    uniqueKeysWithValues: patterns.map { ($0, formatter($0)) })

  /// Keep the venue wall clock until MapKit or the offline guide resolves its zone.
  static func wallDate(_ text: String, patterns: [String]) -> (Date, String)? {
    for pattern in patterns {
      if let date = formatters[pattern]?.date(from: text),
        let wall = formatters["yyyy-MM-dd'T'HH:mm:ss"]?.string(from: date)
      {
        return (date, wall)
      }
    }
    return nil
  }

  /// An exact offset round trip rejects skipped clocks and prefers the first occurrence of
  /// a repeated clock. Local dates are independent of the phone’s current time zone.
  static func instant(_ local: String, in zone: TimeZone) -> Date? {
    guard let wall = wallDate(local, patterns: ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm"])?.0
    else { return nil }
    let offsets = Set(
      [-86_400.0, 0.0, 86_400.0].map { zone.secondsFromGMT(for: wall.addingTimeInterval($0)) })
    return offsets.compactMap { offset in
      let date = wall.addingTimeInterval(-Double(offset))
      return zone.secondsFromGMT(for: date) == offset ? date : nil
    }.min()
  }
}
