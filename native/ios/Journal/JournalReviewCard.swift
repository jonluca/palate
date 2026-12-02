import SwiftUI

struct JournalReviewCard: View {
  let visit: JournalVisit
  let guide: [JournalPlace]
  let exact: JournalPlace?
  let searchMaps: Bool
  let busy: Bool
  var visible: ((CGSize) -> Void)? = nil
  let apply: (Bool, JournalPlace?) -> Void
  @State private var nearby: [JournalPlace] = []
  @State private var selected: JournalPlace?
  @State private var find = false
  var body: some View {
    let options = JournalNearby.options(guide: guide, maps: nearby, visit: visit)
    let candidates = options.places
    let place = exact ?? selected ?? options.recommended ?? candidates.first
    VStack(alignment: .leading, spacing: 9) {
      JournalPhotoStrip(ids: visit.preview, height: 152, visitID: visit.id, visible: visible)
      if exact != nil {
        Label("Exact calendar match", systemImage: "checkmark.seal.fill").font(.caption.bold())
          .foregroundStyle(.green)
      }
      NavigationLink {
        JournalVisitView(id: visit.id)
      } label: {
        VStack(alignment: .leading, spacing: 6) {
          HStack {
            Text(JournalTimeZone.date(visit)).font(.subheadline.weight(.medium))
            Spacer()
            if visit.food {
              Image(systemName: "fork.knife").foregroundStyle(.orange).accessibilityLabel(
                "Food detected")
            }
            Label("\(visit.photoCount)", systemImage: "photo").font(.caption).foregroundStyle(
              .secondary)
          }
          if let event = visit.event {
            Label(CalendarTitleCleaner.cleanEventTitle(event), systemImage: "calendar").font(
              .caption
            ).foregroundStyle(.blue)
          }
          if let exact { Text(exact.name).font(.headline) }
        }
      }
      if exact != nil {
        Button("Not this restaurant?") { find = true }.font(.footnote).buttonStyle(.borderless)
      }
      if exact == nil {
        Menu {
          ForEach(candidates) { p in Button(p.name) { selected = p } }
          Button("Find restaurant") { find = true }
        } label: {
          Label(place?.name ?? "Find restaurant", systemImage: "fork.knife.circle")
        }
        .buttonStyle(.borderless)
      }
      HStack {
        Button("Skip", role: .destructive) { apply(false, nil) }.buttonStyle(.bordered)
        Spacer()
        if let place {
          Button("Confirm") { apply(true, place) }.buttonStyle(.borderedProminent)
        } else {
          Button("Find restaurant") { find = true }.buttonStyle(.borderedProminent)
        }
      }.disabled(busy)
    }
    .swipeActions(edge: .leading) {
      if let place { Button("Confirm") { apply(true, place) }.tint(.green) }
    }
    .swipeActions(edge: .trailing) { Button("Skip", role: .destructive) { apply(false, nil) } }
    .sheet(isPresented: $find) {
      JournalPlacePicker(latitude: visit.latitude, longitude: visit.longitude) {
        find = false
        apply(true, $0)
      }
    }
    .task(id: searchMaps) {
      guard searchMaps, exact == nil else { return }
      if let values = try? await JournalNearby.shared.places(
        latitude: visit.latitude, longitude: visit.longitude), !Task.isCancelled
      {
        nearby = values
      }
    }
  }
}
