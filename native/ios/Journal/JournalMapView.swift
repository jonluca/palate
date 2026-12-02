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
      center: .init(latitude: 20, longitude: 0),
      span: .init(latitudeDelta: 360 / pow(2, 2.5), longitudeDelta: 360 / pow(2, 2.5))
    ))
  @State private var lastRegion: MKCoordinateRegion?
  @State private var bounds: Bounds?
  @State private var selected: String?
  @State private var destination: String?
  @State private var loaded: Request?
  @State private var results: [JournalPlace] = []
  @State private var status = "Visited"
  @State private var award = "All Awards"
  @State private var filters = false
  @State private var mode = "Map"
  @State private var positioned = false
  @State private var error: String?
  private var request: Request {
    Request(bounds: bounds, status: status, award: award, revision: store.revision)
  }

  var body: some View {
    VStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          PalateFilterPills(options: ["Map", "List"], selection: $mode)
          Button(filters ? "Hide" : "Filters") { filters.toggle() }
            .font(.caption.weight(.semibold)).padding(.horizontal, 12).frame(height: 32)
            .background(PalateStyle.surface.opacity(0.7), in: .capsule)
            .overlay { Capsule().strokeBorder(PalateStyle.border) }
        }
        if filters {
          Divider()
          Text("VISITED").font(.caption.weight(.semibold)).foregroundStyle(PalateStyle.muted)
          PalateFilterPills(options: ["Visited", "Not Visited", "All"], selection: $status)
          Text("AWARDS").font(.caption.weight(.semibold)).foregroundStyle(PalateStyle.muted)
          PalateFilterPills(
            options: ["All Awards", "1 Star", "2 Stars", "3 Stars", "Bib", "Selected", "Green"],
            selection: $award
          ) {
            ["1 Star": "⭐", "2 Stars": "⭐⭐", "3 Stars": "⭐⭐⭐"][$0] ?? $0
          }
        }
      }.padding(.horizontal, 12).padding(.vertical, 8)
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(PalateStyle.border) }.padding(
          .horizontal, 12)
      if mode == "List" {
        ScrollView {
          LazyVStack(spacing: 12) {
            if results.isEmpty && loaded == request {
              Text("Move the map or change filters to see restaurants here.").font(.subheadline)
                .foregroundStyle(PalateStyle.muted).padding(.top, 24)
            }
            ForEach(results) { place in
              Button {
                destination = place.id
              } label: {
                JournalHomeCard(place: place, guideResult: true)
              }
            }
          }.padding(12)
        }
      } else {
        Map(position: $camera, selection: $selected) {
          ForEach(results) { place in
            let visited = place.visitCount > 0
            let color: Color = visited ? .green : .orange
            MapCircle(center: place.coordinate, radius: 35).foregroundStyle(color.opacity(0.15))
              .stroke(color.opacity(0.65), lineWidth: 1)
            Marker(
              place.name, systemImage: visited ? "checkmark.circle.fill" : "fork.knife.circle.fill",
              coordinate: place.coordinate
            )
            .tint(color).tag(place.id)
          }
        }.mapControls {
          MapCompass()
          MapScaleView()
        }
        .onMapCameraChange(frequency: .onEnd) { change in
          lastRegion = change.region
          bounds = Bounds(change.region)
        }
        .onChange(of: selected) { _, id in
          if let id {
            destination = id
            selected = nil
          }
        }
      }
    }.buttonStyle(.plain)
      .onChange(of: mode) { _, value in
        if value == "Map", let lastRegion { camera = .region(lastRegion) }
      }
      .navigationDestination(item: $destination) { JournalRestaurantView(id: $0) }
      .navigationTitle("Michelin Map").navigationBarTitleDisplayMode(.inline)
      .toolbar(.visible, for: .navigationBar).toolbar(.hidden, for: .tabBar)
      .task { await position() }.task(id: request) { await load() }.modifier(
        JournalErrorModifier(message: $error))
  }
  private func position() async {
    guard !positioned else { return }
    positioned = true
    do {
      let p = try await store.database.read { db in
        try db.rows(
          "SELECT r.* FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE v.status='confirmed' GROUP BY r.id ORDER BY coalesce(max(v.updatedAt),max(v.startTime)) DESC,max(v.startTime) DESC,r.id LIMIT 1"
        ).first.map(JournalPlace.init)
      }
      if let p {
        camera = .region(
          .init(
            center: p.coordinate,
            span: .init(latitudeDelta: 360.0 / 256.0, longitudeDelta: 360.0 / 256.0)))
      }
    } catch { self.error = error.localizedDescription }
  }
  private func load() async {
    let key = request
    guard let b = key.bounds else { return }
    do {
      let (points, _) = try await store.database.read { db in
        try JournalMapQuery.results(
          db, south: b.south, north: b.north, west: b.west, east: b.east, latitude: b.latitude,
          longitude: b.longitude, status: key.status, award: key.award)
      }
      try Task.checkCancellation()
      guard key == request else { return }
      loaded = key
      results = points
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
