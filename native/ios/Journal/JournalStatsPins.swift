import MapKit
import SwiftUI

/// MapKit clusters and recycles native marker views while retaining every visited restaurant.
struct JournalStatsPins: UIViewRepresentable {
  let points: [JournalStats.Destination]
  let open: (String) -> Void
  let choose: ([JournalStats.Destination]) -> Void

  final class Pin: NSObject, MKAnnotation {
    let place: JournalStats.Destination
    let coordinate: CLLocationCoordinate2D
    var title: String? { place.name }
    init(_ place: JournalStats.Destination) {
      self.place = place
      coordinate = .init(latitude: place.latitude, longitude: place.longitude)
    }
  }
  final class Coordinator: NSObject, MKMapViewDelegate {
    var last: [JournalStats.Destination] = []
    var open: (String) -> Void
    var choose: ([JournalStats.Destination]) -> Void
    init(_ parent: JournalStatsPins) {
      open = parent.open
      choose = parent.choose
    }
    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
      guard let pin = annotation as? Pin else { return nil }
      let view =
        mapView.dequeueReusableAnnotationView(withIdentifier: "restaurant", for: pin)
        as? MKMarkerAnnotationView
      view?.clusteringIdentifier = "restaurants"
      view?.markerTintColor = pin.place.count > 2 ? .systemGreen : .systemOrange
      view?.glyphImage = UIImage(
        systemName: pin.place.count > 2 ? "fork.knife.circle.fill" : "fork.knife")
      return view
    }
    func mapView(_ map: MKMapView, didSelect view: MKAnnotationView) {
      guard let annotation = view.annotation else { return }
      map.deselectAnnotation(annotation, animated: false)
      if let pin = annotation as? Pin {
        open(pin.place.id)
      } else if let cluster = annotation as? MKClusterAnnotation {
        let members = cluster.memberAnnotations.compactMap { $0 as? Pin }
        let bounds = members.reduce(MKMapRect.null) {
          $0.union(.init(origin: .init($1.coordinate), size: .init(width: 1, height: 1)))
        }
        let insets = UIEdgeInsets(top: 36, left: 24, bottom: 20, right: 24)
        let fitted = map.mapRectThatFits(bounds, edgePadding: insets)
        if max(bounds.width, bounds.height) > 1,
          fitted.width < map.visibleMapRect.width * 0.9
        {
          map.setVisibleMapRect(bounds, edgePadding: insets, animated: true)
        } else {
          choose(
            members.map(\.place).sorted {
              $0.name.localizedStandardCompare($1.name) == .orderedAscending
            })
        }
      }
    }
  }
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeUIView(context: Context) -> MKMapView {
    let map = MKMapView()
    map.register(MKMarkerAnnotationView.self, forAnnotationViewWithReuseIdentifier: "restaurant")
    map.pointOfInterestFilter = .excludingAll
    map.delegate = context.coordinator
    map.showsCompass = false
    return map
  }
  func updateUIView(_ map: MKMapView, context: Context) {
    let coordinator = context.coordinator
    coordinator.open = open
    coordinator.choose = choose
    guard coordinator.last != points else { return }
    coordinator.last = points
    map.removeAnnotations(map.annotations)
    let pins = points.map(Pin.init)
    map.addAnnotations(pins)
    guard let first = points.first else { return }
    var minLat = first.latitude
    var maxLat = first.latitude
    var minLon = first.longitude
    var maxLon = first.longitude
    var total = 0.0
    var latitudeSum = 0.0
    var longitudeSum = 0.0
    for place in points {
      let weight = Double(max(1, place.count))
      total += weight
      latitudeSum += place.latitude * weight
      longitudeSum += place.longitude * weight
      minLat = min(minLat, place.latitude)
      maxLat = max(maxLat, place.latitude)
      minLon = min(minLon, place.longitude)
      maxLon = max(maxLon, place.longitude)
    }
    let center = CLLocationCoordinate2D(
      latitude: latitudeSum / total, longitude: longitudeSum / total)
    let extent = max(maxLat - minLat, maxLon - minLon)
    let levels: [(span: Double, zoom: Double)] = [
      (100, 1.5), (60, 2.2), (30, 3), (15, 4), (8, 5), (4, 6), (2, 7), (1, 8), (0.5, 9), (0.2, 10),
    ]
    let zoom = points.count == 1 ? 12 : levels.first(where: { extent > $0.span })?.zoom ?? 11.5
    let width = MKMapRect.world.width / pow(2, zoom) * max(1, map.bounds.width / 256)
    let height = width * max(1, map.bounds.height) / max(1, map.bounds.width)
    let point = MKMapPoint(center)
    map.setVisibleMapRect(
      .init(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height),
      animated: false)
  }
}
