import SwiftUI

struct JournalStoryPoster: View {
  let story: JournalStoriesView.Story
  let stats: JournalStats
  let year: Int
  var body: some View {
    let panels = JournalStatsPanels(stats: stats, year: year)
    VStack(alignment: .leading, spacing: 20) {
      switch story.kind {
      case .overview:
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
          GridRow {
            metric("Visits", stats.count.formatted(), "mappin", JournalStatsPanels.amber)
            metric("Restaurants", stats.restaurants.count.formatted(), "fork.knife", .mint)
          }
          GridRow {
            metric(
              "Cities", stats.cities.isEmpty ? "—" : stats.cities.count.formatted(),
              "building.2.fill", .purple)
            let fourth = stats.fourthHighlight(year: year)
            metric(fourth.label, fourth.value, fourth.icon, .pink)
          }
        }
        if !stats.months.isEmpty {
          panels.monthly
          panels.seasonal
        }
      case .michelin:
        if stats.green > 0 { panels.green }
        panels.michelin(interactive: false)
      case .places:
        if !stats.cities.isEmpty { panels.locations }
        if !stats.cuisines.isEmpty { panels.cuisines }
      case .habits:
        if !stats.meals.isEmpty { panels.diningTimes }
        panels.weekdays
        if stats.photos > 0 { panels.photography }
      case .deepDive:
        JournalStatsPanels.panel("Deep Dive", "magnifyingglass", JournalStatsPanels.amber) {

          // A non-lazy grid ensures every tile is included when ImageRenderer exports the full poster.
          Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
            let values = stats.insightCards(year: year)
            ForEach(Array(stride(from: 0, to: values.count, by: 2)), id: \.self) {
              start in
              GridRow {
                insight(values[start], start)
                if start + 1 < values.count {
                  insight(values[start + 1], start + 1)
                } else {
                  Color.clear.frame(height: 1)
                }
              }
            }
          }
        }
      }
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 22))
      .overlay { RoundedRectangle(cornerRadius: 22).stroke(.secondary.opacity(0.18), lineWidth: 1) }
  }
  private func metric(_ label: String, _ value: String, _ icon: String, _ color: Color) -> some View
  {
    VStack(alignment: .leading, spacing: 6) {
      Image(systemName: icon).foregroundStyle(color)
      Text(value).font(.title.bold().monospacedDigit())
      Text(label).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(13).background(
      color.opacity(0.10), in: .rect(cornerRadius: 15))
  }
  private func insight(_ item: JournalStats.Insight, _ index: Int) -> some View {
    let colors: [Color] = [.orange, .pink, .purple, .yellow, .cyan, .mint, .blue]
    let color = colors[index % colors.count]
    return VStack(alignment: .leading, spacing: 5) {
      Label(item.label, systemImage: item.symbol).font(.caption.weight(.semibold)).foregroundStyle(
        .secondary)
      Text(item.value).font(.title3.bold().monospacedDigit()).foregroundStyle(color)
      Text(item.detail).font(.caption2).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity, alignment: .leading).padding(10).background(
      color.opacity(0.09), in: .rect(cornerRadius: 12))
  }
}
