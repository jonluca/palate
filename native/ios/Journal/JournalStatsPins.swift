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
    if pins.count == 1, let pin = pins.first {
      map.setRegion(
        .init(center: pin.coordinate, latitudinalMeters: 5_000, longitudinalMeters: 5_000),
        animated: false)
    } else {
      map.showAnnotations(pins, animated: false)
    }
  }
}
