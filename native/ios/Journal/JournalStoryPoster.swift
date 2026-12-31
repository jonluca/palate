import SwiftUI

struct JournalStoryPoster: View {
  let story: JournalStoriesView.Story
  let panels: JournalStatsPanels

  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      switch story {
      case .overview:
        let highlights = panels.highlights
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
          GridRow {
            metric(highlights.visits, JournalStatsPanels.amber)
            metric(highlights.restaurants, .mint)
          }
          GridRow {
            metric(highlights.cities, .purple)
            metric(highlights.fourth, .pink)
          }
        }
        if !panels.stats.months.isEmpty {
          panels.monthly
          panels.seasonal
        }
      case .michelin:
        if panels.stats.green > 0 { panels.green }
        panels.michelin(interactive: false)
      case .places: panels.places
      case .habits: panels.habits
      case .deepDive: panels.deepDive
      }
    }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
      .background(Color(uiColor: .systemBackground), in: .rect(cornerRadius: 22))
      .overlay { RoundedRectangle(cornerRadius: 22).stroke(.secondary.opacity(0.18), lineWidth: 1) }
  }

  private func metric(_ item: JournalStats.Highlight, _ color: Color) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Image(systemName: item.icon).foregroundStyle(color)
      Text(item.value).font(.title.bold().monospacedDigit())
      Text(item.label).font(.caption).foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading).padding(13)
    .background(color.opacity(0.10), in: .rect(cornerRadius: 15))
  }
}
