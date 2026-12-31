import Foundation

struct ProviderBooking: Codable, Identifiable, Sendable {
  let id, sourceEventId, sourceName, restaurantName, restaurantId: String
  var address: String?
  var startTime, endTime: Double
  let partySize: Int?
  var latitude, longitude: Double?
  let website, localStart: String?
  var match: Match? = nil

  struct Match: Codable, Sendable {
    let id, name, address, cuisine, award: String
    let latitude, longitude, distance: Double
  }

  var date: Date { Date(timeIntervalSince1970: startTime / 1000) }

  var located: Bool {
    guard let latitude, let longitude else { return false }
    return (-90...90).contains(latitude) && (-180...180).contains(longitude)
  }

  var completeness: Int {
    (located ? 8 : 0) + (address == nil ? 0 : 4) + (website == nil ? 0 : 2) + (partySize == nil ? 0 : 1)
  }

  var missingPlaceKey: String? { located ? nil : ReservationHistory.placeKey(restaurantName) }
  var missingPlaceQuery: String? { located ? nil : [restaurantName, address].compactMap { $0 }.joined(separator: " ") }

  mutating func resolveStart(in zone: TimeZone?, now: Double) -> Bool {
    guard let localStart else { return startTime <= now }
    // Leave unlocated bookings in review until a later approval can resolve the venue.
    guard located, let latitude, let longitude else { return true }
    guard let zone = zone ?? JournalTimeZone.find(latitude: latitude, longitude: longitude),
          let date = ReservationFields.instant(localStart, in: zone) else { return false }
    let duration = endTime - startTime
    startTime = date.timeIntervalSince1970 * 1000
    endTime = startTime + duration
    return startTime <= now
  }

  var fingerprint: String {
    // Match JSON.stringify([provider, restaurantId, startTime]) from the existing journal.
    let data = try? JSONSerialization.data(
      withJSONObject: [sourceName, restaurantId, startTime], options: [.withoutEscapingSlashes])
    return data.map { String(decoding: $0, as: UTF8.self) } ?? sourceEventId
  }
}
