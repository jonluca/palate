import SwiftUI

struct ExpandedJournalStatsMap: View {
  let points: [JournalStats.Destination]
  @State private var restaurant: String?

  @Environment(\.dismiss) private var dismiss
  var body: some View {
    NavigationStack {
      JournalStatsMap(points: points) { restaurant = $0 }.ignoresSafeArea()
        .overlay(alignment: .topTrailing) {
          Button("Done") { dismiss() }.buttonStyle(.borderedProminent).padding()
        }
        .toolbar(.hidden, for: .navigationBar)
        .navigationDestination(item: $restaurant) { JournalRestaurantView(id: $0) }
    }
  }
}

struct JournalStatsMap: View {
  let points: [JournalStats.Destination]
  let open: (String) -> Void
  @State private var cluster: [JournalStats.Destination] = []

  var body: some View {
    JournalStatsPins(points: points, open: open, choose: { cluster = $0 })
      .sheet(isPresented: .init(get: { !cluster.isEmpty }, set: { if !$0 { cluster = [] } })) {
        NavigationStack {
          List(cluster) { place in
            Button {
              cluster = []
              open(place.id)
            } label: {
              LabeledContent(place.name, value: place.count.formatted())
            }
          }
          .navigationTitle("Restaurants here")
          .navigationBarTitleDisplayMode(.inline)
          .toolbar { Button("Done") { cluster = [] } }
        }.presentationDetents([.medium, .large])
      }
  }
}

// List lays out rows outside the visible viewport. Reserve the final size, then construct
// MapKit and Charts on a display refresh after the highlights have been laid out.
struct JournalStatsGraphic<Content: View>: View {
  @ViewBuilder let content: () -> Content
  @State private var visible = false
  @State private var loaded = false

  var body: some View {
    Color.clear.overlay {
      if loaded {
        content()
      } else if visible {
        NextStatsFrame { loaded = true }
      }
    }
    .onGeometryChange(for: Bool.self) { geometry in
      guard let viewport = geometry.bounds(of: .named("Stats viewport")) else { return true }
      return viewport.intersects(CGRect(origin: .zero, size: geometry.size))
    } action: {
      if !loaded { visible = $0 }
    }
  }
}

private struct NextStatsFrame: UIViewRepresentable {
  let display: () -> Void

  final class Coordinator: NSObject {
    let display: () -> Void
    var link: CADisplayLink?

    init(display: @escaping () -> Void) { self.display = display }

    @objc func nextFrame(_ link: CADisplayLink) {
      link.invalidate()
      self.link = nil
      display()
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(display: display) }

  func makeUIView(context: Context) -> UIView {
    let coordinator = context.coordinator
    let link = CADisplayLink(target: coordinator, selector: #selector(Coordinator.nextFrame(_:)))
    coordinator.link = link
    link.add(to: .main, forMode: .common)
    return UIView(frame: .zero)
  }

  func updateUIView(_ view: UIView, context: Context) {}

  static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
    coordinator.link?.invalidate()
    coordinator.link = nil
  }
}
