import Foundation
import MapKit

struct JournalPlace: Identifiable, Sendable {
  let id: String
  var name: String
  var latitude: Double
  var longitude: Double
  var address: String
  var cuisine = ""
  var phone: String
  var website: String
  var notes = ""
  var price: Int?
  private(set) var location = ""
  private(set) var award = ""
  private(set) var visitedAwardBadge: String?
  private(set) var visitCount = 0
  private(set) var suggestedDistance: Double?
  private(set) var matchCount = 0
  private(set) var lastVisit: Date?
  private(set) var preview: [String] = []

  init(_ row: SQLRow) {
    id = row.string("id") ?? ""
    name = row.string("name") ?? ""
    latitude = row.double("latitude") ?? 0
    longitude = row.double("longitude") ?? 0
    address = row.string("address") ?? ""
    cuisine = row.string("cuisine") ?? ""
    phone = row.string("phone") ?? ""
    website = row.string("website") ?? ""
    notes = row.string("notes") ?? ""
    price = row.int("priceLevel")
    location = row.string("location") ?? ""
    award = row.string("award") ?? ""
    if let previous = row.string("previousAward"), previous != award,
      let badge = Self.awardBadge(previous), badge != Self.awardBadge(award)
    {
      visitedAwardBadge = badge
    }
    visitCount = row.int("visitCount") ?? 0
    lastVisit = row.double("lastVisit").map { Date(timeIntervalSince1970: $0 / 1000) }
    suggestedDistance = row.double("suggestedDistance")
    matchCount = row.int("matchCount") ?? 0
    preview = JournalVisit.photoIDs(row)
  }

  init(mapItem: MKMapItem, distanceFrom center: CLLocation) {
    let (coordinate, street, city) = mapItem.journalLocation
    name = mapItem.name ?? "Restaurant"
    latitude = coordinate.latitude
    longitude = coordinate.longitude
    let position = String(
      format: "%.6f-%.6f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude,
      coordinate.longitude)
    id = "mapkit-\(position)-\(name.lowercased().trimmingCharacters(in:.whitespacesAndNewlines))"
    address = street ?? ""
    phone = mapItem.phoneNumber ?? ""
    website = mapItem.url?.absoluteString ?? ""
    location = city ?? ""
    suggestedDistance = center.distance(from: mapLocation)
  }

  var lastVisitLabel: String? {
    guard let lastVisit else { return nil }
    let zone = JournalTimeZone.find(latitude: latitude, longitude: longitude) ?? .current
    return lastVisit.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: zone))
  }

  var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

  var mapLocation: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

  static func awardBadge(_ value: String) -> String? {
    let count = stars(value)
    if count > 0 { return String(repeating: "⭐", count: count) }
    if value.localizedCaseInsensitiveContains("bib gourmand") { return "🍽️ Bib" }
    if value.localizedCaseInsensitiveContains("green star") { return "🌿" }
    return nil
  }

  static func stars(_ value: String) -> Int {
    switch value {
    case "", "Selected", "Selected Restaurants", "Bib Gourmand", "Green Star": return 0
    case "1 Star": return 1
    case "2 Stars": return 2
    case "3 Stars": return 3
    default:
      for n in [3, 2, 1] where value.localizedCaseInsensitiveContains("\(n) Star") { return n }
      return 0
    }
  }
}
