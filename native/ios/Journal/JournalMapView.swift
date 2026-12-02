import MapKit
import SwiftUI

struct JournalMapView: View {
  struct Bounds: Hashable {
    let south, north, west, east, latitude, longitude: Double
    init(_ region: MKCoordinateRegion) {
      latitude = region.center.latitude
      longitude = region.center.longitude
      south = max(-90, latitude - region.span.latitudeDelta / 2)
      north = min(90, latitude + region.span.latitudeDelta / 2)
      func wrap(_ n: Double) -> Double { (n + 540).truncatingRemainder(dividingBy: 360) - 180 }
      west =
        region.span.longitudeDelta >= 360 ? -180 : wrap(longitude - region.span.longitudeDelta / 2)
      east =
        region.span.longitudeDelta >= 360 ? 180 : wrap(longitude + region.span.longitudeDelta / 2)
    }
  }
  struct Request: Hashable {
    let bounds: Bounds?
    let status, award: String
    let revision: Int
  }
  @Environment(PalateStore.self) private var store
  @State private var camera = MapCameraPosition.region(
    MKCoordinateRegion(
      center: .init(latitude: 20, longitude: 0), span: .init(latitudeDelta: 78, longitudeDelta: 100)
    ))
  @State private var bounds: Bounds?
  @State private var selected: String?
  @State private var pin: JournalPlace?
  @State private var results: [JournalPlace] = []
  @State private var total = 0
  @State private var status = "Visited"
  @State private var award = "All Awards"
  @State private var filters = false
  @State private var list = false
  @State private var positioned = false
  @State private var error: String?
  private var request: Request {
    Request(bounds: bounds, status: status, award: award, revision: store.revision)
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Picker("View", selection: $list) {
          Text("Map").tag(false)
          Text("List").tag(true)
        }.pickerStyle(.segmented)
        Button {
          filters.toggle()
        } label: {
          Label("Filters", systemImage: "line.3.horizontal.decrease.circle").labelStyle(.iconOnly)
        }
      }.padding(.horizontal).padding(.bottom, 6)
      if filters {
        Picker("Visit status", selection: $status) {
          ForEach(["Visited", "Not Visited", "All"], id: \.self) { Text($0) }
        }.pickerStyle(.segmented).padding(.horizontal)
        Picker("Michelin awards", selection: $award) {
          ForEach(
            ["All Awards", "1 Star", "2 Stars", "3 Stars", "Bib", "Selected", "Green"], id: \.self
          ) { Text($0) }
        }
      }
      if list {
        List(results) { p in
          NavigationLink {
            JournalRestaurantView(id: p.id)
          } label: {
            JournalPlaceRow(place: p)
          }
        }
        .overlay {
          if results.isEmpty {
            ContentUnavailableView("No restaurants in view", systemImage: "map")
          }
        }
      } else {
        Map(position: $camera, selection: $selected) {
          ForEach(results) { p in
            Marker(
              p.name, systemImage: p.visitCount > 0 ? "fork.knife" : "star.fill",
              coordinate: p.coordinate
            ).tint(p.visitCount > 0 ? .blue : .orange).tag(p.id)
          }
        }
        .mapControls {
          MapCompass()
          MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { change in bounds = Bounds(change.region) }
        .onChange(of: selected) { _, id in pin = results.first { $0.id == id } }
        .safeAreaInset(edge: .bottom) {
          if let pin {
            NavigationLink {
              JournalRestaurantView(id: pin.id)
            } label: {
              HStack {
                JournalPlaceRow(place: pin)
                Spacer()
                Image(systemName: "chevron.right")
              }.padding().background(.regularMaterial, in: .rect(cornerRadius: 14))
            }.buttonStyle(.plain).padding(.horizontal)
          }
        }
      }
      Text(
        total > results.count
          ? "\(results.count) of \(total) restaurants in view" : "\(total) restaurants in view"
      ).font(.caption).foregroundStyle(.secondary).padding(5)
    }
    .navigationTitle("Restaurant map").navigationBarTitleDisplayMode(.inline).toolbar(
      .visible, for: .navigationBar
    )
    .task { await position() }.task(id: request) { await load() }.modifier(
      JournalErrorModifier(message: $error))
  }
  private func position() async {
    guard !positioned else { return }
    positioned = true
    do {
      let p = try await store.database.read { db in
        try db.rows(
          "SELECT r.* FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE v.status='confirmed' ORDER BY coalesce(v.updatedAt,v.startTime) DESC LIMIT 1"
        ).first.map(JournalPlace.init)
      }
      if let p {
        camera = .region(
          .init(center: p.coordinate, latitudinalMeters: 90_000, longitudinalMeters: 90_000))
      }
    } catch { self.error = error.localizedDescription }
  }
  private func load() async {
    let key = request
    guard let b = key.bounds else { return }
    do {
      let (points, count) = try await store.database.read { db in
        try JournalMapQuery.results(
          db, south: b.south, north: b.north, west: b.west, east: b.east, latitude: b.latitude,
          longitude: b.longitude, status: key.status, award: key.award)
      }
      try Task.checkCancellation()
      guard key == request else { return }
      results = points
      total = count
      if let selected { pin = points.first { $0.id == selected } }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
