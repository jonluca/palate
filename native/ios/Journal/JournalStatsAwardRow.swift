import SwiftUI

struct JournalStatsAwardRow: View {
  let award: JournalStats.Distinction
  let places: [JournalStats.AwardRestaurant]
  let interactive: Bool
  @State private var expanded = false
  @ScaledMetric private var rowHeight: CGFloat = 64

  private var symbol: String {
    switch award {
    case .one, .two, .three: "star.fill"
    case .selected: "checkmark.seal.fill"
    case .bib: "fork.knife"
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation { expanded.toggle() }
      } label: {
        HStack {
          Image(systemName: symbol).foregroundStyle(JournalStatsPanels.amber)
          VStack(alignment: .leading) {
            Text(award.rawValue).font(.headline)
            if interactive {
              Text(expanded ? "Hide restaurants" : "Show restaurants").font(.caption2).foregroundStyle(.secondary)
            }
          }
          Spacer()
          total(places.count, "restaurant")
          Divider().frame(height: 32)
          total(places.reduce(0) { $0 + $1.visitsAtAward }, "visit")
          if interactive {
            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption).foregroundStyle(.secondary)
          }
        }.contentShape(Rectangle())
      }.buttonStyle(.plain)
      if expanded {
        ScrollView {
          LazyVStack(spacing: 8) {
            ForEach(places) { place in
              NavigationLink { JournalRestaurantView(id: place.id) } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).fontWeight(.semibold)
                    if !place.subtitle.isEmpty { Text(place.subtitle).font(.caption).foregroundStyle(.secondary) }
                  }.lineLimit(1)
                  Spacer(minLength: 4)
                  VStack(alignment: .trailing, spacing: 2) {
                    Text(JournalStats.visitCount(place.visitCount)).fontWeight(.medium)
                    if place.visitsAtAward != place.visitCount {
                      Text("\(place.visitsAtAward) at this rating").font(.caption).foregroundStyle(.secondary)
                    }
                  }.fixedSize(horizontal: true, vertical: false)
                }.font(.subheadline).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                  .background(.secondary.opacity(0.08), in: .rect(cornerRadius: 10))
              }.buttonStyle(.plain)
            }
          }
        }.frame(height: min(260, CGFloat(places.count) * rowHeight))
      }
    }.padding(.vertical, 8).allowsHitTesting(interactive)
  }

  private func total(_ count: Int, _ noun: String) -> some View {
    VStack(alignment: .trailing) {
      Text(count.formatted())
      Text(count == 1 ? noun : noun + "s").font(.caption2).foregroundStyle(.secondary)
    }
  }
}
