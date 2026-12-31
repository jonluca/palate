import SwiftUI

struct JournalStatsMap: View {
  let points: [JournalStats.Destination]
  let open: (String) -> Void

  private struct Cluster: Identifiable {
    let places: [JournalStats.Destination]
    var id: [String] { places.map(\.id) }
  }
  @State private var cluster: Cluster?
  @State private var loaded = false

  var body: some View {
    // Defer MapKit until the first visible layout, retaining the map as it scrolls offscreen.
    Color.clear.overlay {
      if loaded { JournalStatsPins(points: points, open: open) { cluster = Cluster(places: $0) } }
    }
    .onGeometryChange(for: Bool.self) { geometry in
      guard let viewport = geometry.bounds(of: .named("Stats viewport")) else { return true }
      return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
    } action: { if $0 { loaded = true } }
    .sheet(item: $cluster) { selection in
      NavigationStack {
        List(selection.places) { place in
          Button {
            cluster = nil
            open(place.id)
          } label: {
            LabeledContent(place.name, value: place.count.formatted())
          }
        }
        .navigationTitle("Restaurants here")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("Done") { cluster = nil } }
      }.presentationDetents([.medium, .large])
    }
  }
}
