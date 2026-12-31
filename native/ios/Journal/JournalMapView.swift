import MapKit
import SwiftUI

struct JournalMapView: View {
  private enum Mode: String, CaseIterable { case map = "Map", list = "List" }
  @Environment(PalateStore.self) private var store
  @State private var camera = MapCameraPosition.region(
    MKCoordinateRegion(
      center: .init(latitude: 20, longitude: 0),
      span: .init(latitudeDelta: 360 / pow(2, 2.5), longitudeDelta: 360 / pow(2, 2.5))
    ))
  @State private var lastRegion: MKCoordinateRegion?
  @State private var selected: String?
  @State private var destination: String?
  @State private var loaded: (query: JournalMapQuery, places: [JournalPlace])?
  @State private var status = JournalMapQuery.Status.visited
  @State private var award = JournalMapQuery.Award.all
  @State private var filters = false
  @State private var mode = Mode.map
  @State private var positioned = false
  @State private var error: String?
  private var request: JournalMapQuery? {
    lastRegion.map { .init($0, status: status, award: award, revision: store.revision) }
  }

  var body: some View {
    let results = loaded?.places ?? []
    VStack(spacing: 12) {
      VStack(alignment: .leading, spacing: 8) {
        HStack {
          PalateFilterPills(options: Mode.allCases, selection: $mode) { $0.rawValue }
          Button(filters ? "Hide" : "Filters") { filters.toggle() }
            .font(.caption.weight(.semibold)).padding(.horizontal, 12).frame(height: 32)
            .background(PalateStyle.surface.opacity(0.7), in: .capsule)
            .overlay { Capsule().strokeBorder(PalateStyle.border) }
        }
        if filters {
          Divider()
          Text("VISITED").font(.caption.weight(.semibold)).foregroundStyle(PalateStyle.muted)
          PalateFilterPills(options: JournalMapQuery.Status.allCases, selection: $status) { $0.rawValue }
          Text("AWARDS").font(.caption.weight(.semibold)).foregroundStyle(PalateStyle.muted)
          PalateFilterPills(options: JournalMapQuery.Award.allCases, selection: $award) {
            JournalPlace.awardBadge($0.rawValue) ?? $0.rawValue
          }
        }
      }.padding(.horizontal, 12).padding(.vertical, 8)
        .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(PalateStyle.border) }.padding(
          .horizontal, 12)
      if mode == .list {
        ScrollView {
          LazyVStack(spacing: 12) {
            if results.isEmpty, let loaded, loaded.query == request {
              Text("Move the map or change filters to see restaurants here.").font(.subheadline)
                .foregroundStyle(PalateStyle.muted).padding(.top, 24)
            }
            ForEach(results) { place in
              Button { destination = place.id } label: { JournalHomeCard(place: place, kind: .guide) }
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
        .onMapCameraChange(frequency: .onEnd) { lastRegion = $0.region }
        .onChange(of: selected) { _, id in
          if let id {
            destination = id
            selected = nil
          }
        }
      }
    }.buttonStyle(.plain)
      .onChange(of: mode) { _, value in
        if value == .map, let lastRegion { camera = .region(lastRegion) }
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
        try db.first(
          "SELECT r.* FROM visits v JOIN restaurants r ON r.id=v.restaurantId WHERE v.status='confirmed' GROUP BY r.id ORDER BY coalesce(max(v.updatedAt),max(v.startTime)) DESC,max(v.startTime) DESC,r.id LIMIT 1"
        ).map(JournalPlace.init)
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
    guard let key = request else { return }
    do {
      let points = try await store.database.read { try key.results($0) }
      try Task.checkCancellation()
      guard key == request else { return }
      loaded = (key, points)
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
