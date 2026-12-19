import SwiftUI

struct JournalStatsAwardRow: View {
  let name: String
  let places: [JournalStats.AwardRestaurant]
  @State private var expanded = false
  @ScaledMetric private var rowHeight: CGFloat = 64

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation { expanded.toggle() }
      } label: {
        Self.label(name, places, true, expanded)
      }.buttonStyle(.plain)
      if expanded {
        ScrollView {
          LazyVStack(spacing: 8) {
            ForEach(places) { place in
              NavigationLink {
                JournalRestaurantView(id: place.id)
              } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    if !place.subtitle.isEmpty {
                      Text(place.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                  }
                  Spacer(minLength: 4)
                  VStack(alignment: .trailing, spacing: 2) {
                    Text(JournalStats.visitCount(place.visitCount)).font(
                      .subheadline.weight(.medium))
                    if place.visitsAtAward != place.visitCount {
                      Text("\(place.visitsAtAward) at this rating")
                        .font(.caption).foregroundStyle(.secondary)
                    }
                  }.fixedSize(horizontal: true, vertical: false)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(
                  .secondary.opacity(0.08), in: .rect(cornerRadius: 10))
              }.buttonStyle(.plain)
            }
          }
        }.frame(height: min(260, CGFloat(places.count) * rowHeight))
      }
    }.padding(.vertical, 8)
  }

  static func label(
    _ name: String, _ places: [JournalStats.AwardRestaurant], _ interactive: Bool, _ expanded: Bool?
  )
    -> some View
  {
    let visits = places.reduce(0) { $0 + $1.visitsAtAward }
    let unique = places.count
    return HStack {
      Image(
        systemName: name.contains("Star")
          ? "star.fill" : name == "Selected" ? "checkmark.seal.fill" : "fork.knife"
      ).foregroundStyle(JournalStatsPanels.amber)
      VStack(alignment: .leading) {
        Text(name).font(.headline)
        if interactive {
          Text(expanded == true ? "Hide restaurants" : "Show restaurants").font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      Spacer()
      VStack(alignment: .trailing) {
        Text(unique.formatted())
        Text(unique == 1 ? "restaurant" : "restaurants").font(.caption2).foregroundStyle(
          .secondary)
      }
      Divider().frame(height: 32)
      VStack(alignment: .trailing) {
        Text(visits.formatted())
        Text(visits == 1 ? "visit" : "visits").font(.caption2).foregroundStyle(.secondary)
      }
      if let expanded {
        Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(
          .secondary)
      }
    }.contentShape(Rectangle())
  }
}
