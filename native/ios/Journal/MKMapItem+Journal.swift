import MapKit

extension MKMapItem {
  var journalLocation: (coordinate: CLLocationCoordinate2D, address: String?, city: String?) {
    if #available(iOS 26, macOS 26, *) {
      return (location.coordinate, address?.fullAddress, addressRepresentations?.cityName)
    } else {
      return (placemark.coordinate, placemark.title, placemark.locality)
    }
  }
}
