import Foundation
import MapKit

struct JournalPlace: Identifiable, Sendable {
  let id: String
  var name: String
  var latitude: Double
  var longitude: Double
  var address: String
  var cuisine: String
  var phone: String
  var website: String
  var notes: String
  var price: Int
  let location: String
  let award: String
  let previousAward: String
  let visitCount: Int
  var suggestedDistance: Double? = nil
  var matchCount = 0
  let lastVisit: Date?
  let preview: [String]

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
    price = row.int("priceLevel") ?? 0
    location = row.string("location") ?? ""
    award = row.string("award") ?? ""
    previousAward = row.string("previousAward") ?? award
    visitCount = row.int("visitCount") ?? 0
    lastVisit = row.double("lastVisit").map { Date(timeIntervalSince1970: $0 / 1000) }
    suggestedDistance = row.double("suggestedDistance")
    matchCount = row.int("matchCount") ?? 0
    preview = JournalVisit.photoIDs(row)
  }

  init(mapItem: MKMapItem) {
    let coordinate = mapItem.placemark.coordinate
    name = mapItem.name ?? "Restaurant"
    latitude = coordinate.latitude
    longitude = coordinate.longitude
    let position = String(
      format: "%.6f-%.6f", locale: Locale(identifier: "en_US_POSIX"), coordinate.latitude,
      coordinate.longitude)
    id = "mapkit-\(position)-\(name.lowercased().trimmingCharacters(in:.whitespacesAndNewlines))"
    address = mapItem.placemark.title ?? ""
    cuisine = ""
    phone = mapItem.phoneNumber ?? ""
    website = mapItem.url?.absoluteString ?? ""
    notes = ""
    price = 0
    location = mapItem.placemark.locality ?? ""
    award = ""
    previousAward = ""
    visitCount = 0
    lastVisit = nil
    preview = []
  }

  var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }

  var mapLocation: CLLocation { CLLocation(latitude: latitude, longitude: longitude) }

  static func stars(_ value: String) -> Int {
    for n in [3, 2, 1] where value.localizedCaseInsensitiveContains("\(n) Star") { return n }
    return 0
  }
}
