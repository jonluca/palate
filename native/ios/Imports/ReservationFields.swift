import Foundation

enum ReservationFields {
  static func hash(_ value: String) -> String {
    let hash = value.utf16.reduce(Int32(0)) { $0 &* 31 &+ Int32($1) }
    return String(abs(Int64(hash)), radix: 36)
  }

  private static func id(_ value: String) -> String {
    let normalized = value.lowercased().replacingOccurrences(
      of: "[^a-z0-9_-]+", with: "-", options: .regularExpression
    ).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    return normalized.isEmpty ? hash(value) : String(normalized.prefix(80))
  }

  static func booking(
    provider: ReservationProvider, name: String, sourceID: String, venueID: String,
    date: Date, address: String? = nil, seats: Int? = nil, latitude: Double? = nil,
    longitude: Double? = nil, website: String? = nil, localStart: String? = nil
  ) -> ProviderBooking {
    let ms = date.timeIntervalSince1970 * 1000
    let source = provider.source + ":" + id(sourceID)
    return ProviderBooking(
      id: provider.source + "-" + hash(source + ":" + String(Int64(ms.rounded()))),
      sourceEventId: source, sourceName: provider.source, restaurantName: name,
      restaurantId: provider.source + "-" + id(venueID), address: address, startTime: ms,
      endTime: ms + 7_200_000, partySize: seats, latitude: latitude, longitude: longitude,
      website: website, localStart: localStart)
  }

  private static func formatter(_ pattern: String) -> DateFormatter {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = .gmt
    formatter.dateFormat = pattern
    return formatter
  }

  private static let wall = formatter("yyyy-MM-dd'T'HH:mm:ss")
  private static let iso = [wall, formatter("yyyy-MM-dd'T'HH:mm")]
  private static let resy = [formatter("EEE, MMM d, yyyy h:mm a"), formatter("EEEE, MMMM d, yyyy h:mm a")]
  private static let openTable = [formatter("MMM d yyyy h:mm a")]

  /// Keep the venue wall clock until MapKit or the offline guide resolves its zone.
  static func wallDate(_ text: String, from provider: ReservationProvider) -> (Date, String)? {
    let formats = switch provider {
    case .tock: iso
    case .resy: resy
    case .openTable: openTable
    }
    return formats.lazy.compactMap { $0.date(from: text) }.first.map { ($0, wall.string(from: $0)) }
  }

  /// Reject skipped clocks and prefer the first occurrence of a repeated clock.
  static func instant(_ local: String, in zone: TimeZone) -> Date? {
    guard let wall = iso.lazy.compactMap({ $0.date(from: local) }).first else { return nil }
    let offsets = Set(
      [-86_400.0, 0.0, 86_400.0].map { zone.secondsFromGMT(for: wall.addingTimeInterval($0)) })
    return offsets.compactMap { offset in
      let date = wall.addingTimeInterval(-Double(offset))
      return zone.secondsFromGMT(for: date) == offset ? date : nil
    }.min()
  }
}
