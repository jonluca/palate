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

  var fingerprint: String {
    // Match JSON.stringify([provider, restaurantId, startTime]) from the existing journal.
    let data = try? JSONSerialization.data(
      withJSONObject: [sourceName, restaurantId, startTime], options: [.withoutEscapingSlashes])
    return data.map { String(decoding: $0, as: UTF8.self) } ?? sourceEventId
  }
}
