import Foundation

extension JournalPlace {
  init(google: JournalGooglePlaces.Place) {
    id = google.placeID
    name = google.name
    latitude = google.geometry.location.lat
    longitude = google.geometry.location.lng
    address = google.formattedAddress ?? google.vicinity ?? ""
    cuisine = ""
    phone = google.internationalPhoneNumber ?? google.formattedPhoneNumber ?? ""
    website = google.website ?? ""
    notes = ""
    price = google.priceLevel ?? 0
    location = ""
    award = ""
    previousAward = ""
    visitCount = 0
    lastVisit = nil
    preview = []
  }
}
