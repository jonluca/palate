import Charts
import SwiftUI

struct JournalStoryPoster: View {
  let story: JournalStoriesView.Story
  let stats: JournalStats
  let year: Int
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      HStack {
        Label("Palate", systemImage: "fork.knife")
        Spacer()
        Image(systemName: story.icon)
      }
      .font(.headline).foregroundStyle(story.color)
      Text(story.title).font(.largeTitle.weight(.bold))
      Divider()
      switch story.kind {
      case .overview:
        Grid(horizontalSpacing: 20, verticalSpacing: 14) {
          GridRow {
            metric("Visits", stats.count)
            metric("Restaurants", stats.restaurants.count)
          }
          GridRow {
            metric("Cities", stats.cities.count)
            let fourth = stats.fourthHighlight(year: year)
            metric(fourth.label, fourth.value)
          }
        }
        if !stats.months.isEmpty {
          Text("Dining activity").font(.headline)
          Chart(stats.months.keys.sorted(), id: \.self) { date in
            BarMark(
              x: .value("Month", date, unit: .month), y: .value("Visits", stats.months[date] ?? 0)
            ).foregroundStyle(story.color.gradient)
          }.frame(height: 132)
          Text("Seasonal rhythm").font(.headline)
          ForEach(stats.seasonTotals) { item in
            LabeledContent(item.label, value: item.count.formatted())
          }
        }
      case .michelin:
        metric("Accumulated stars", stats.stars)
        metric("Distinct starred restaurants", stats.starredRestaurants)
        ForEach(["3 Stars", "2 Stars", "1 Star", "Bib Gourmand", "Selected"], id: \.self) { award in
          if let visits = stats.awards[award] {
            LabeledContent(award, value: "\(visits.values.reduce(0,+)) visits")
          }
        }
        if stats.green > 0 {
          Label("\(stats.green) Green Star visits", systemImage: "leaf.fill").foregroundStyle(
            .green)
        }
      case .places:
        rankings("Your dining world", JournalStats.ranking(stats.cities).prefix(5))
        rankings("Top countries", stats.topCountries)
        rankings("Favorite cuisines", JournalStats.ranking(stats.cuisines).prefix(5))
      case .habits:
        rankings("When you dine", JournalStats.ranking(stats.meals)[...])
        HStack {
          metric("Weekend visits", stats.weekends)
          metric("Weekday visits", stats.count - stats.weekends)
        }
        if stats.photos > 0 {
          metric("Photos", stats.photos)
          Text("Most photographed · \(stats.mostPhotographed) (\(stats.maxPhotos))")
        }
      case .deepDive:
        ForEach(stats.insights, id: \.self) { Text($0).font(.body.weight(.medium)) }
      }
    }
    .padding(26).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(uiColor: .secondarySystemGroupedBackground))
    .backgroundStyle(.background)
    .overlay(alignment: .top) { story.color.frame(height: 5) }
    .clipShape(.rect(cornerRadius: 22))
  }
  @ViewBuilder private func rankings(_ title: String, _ records: ArraySlice<JournalStats.Ranked>)
    -> some View
  {
    if !records.isEmpty {
      Text(title).font(.headline)
      ForEach(records) { LabeledContent($0.label, value: $0.count.formatted()) }
    }
  }
  private func metric(_ label: String, _ n: Int) -> some View {
    metric(label, n.formatted())
  }
  private func metric(_ label: String, _ value: String) -> some View {
    VStack(alignment: .leading) {
      Text(label).font(.caption).foregroundStyle(.secondary)
      Text(value).font(.title.bold().monospacedDigit())
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}
