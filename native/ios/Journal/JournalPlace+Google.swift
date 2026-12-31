import Foundation

extension JournalPlace {
  init(google: JournalGooglePlaces.Place) {
    id = google.placeID
    name = google.name
    latitude = google.geometry.location.lat
    longitude = google.geometry.location.lng
    address = google.formattedAddress ?? google.vicinity ?? ""
    phone = google.internationalPhoneNumber ?? google.formattedPhoneNumber ?? ""
    website = google.website ?? ""
    price = google.priceLevel
  }
}
