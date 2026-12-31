import SwiftUI
import os

struct JournalStatsView: View {
  private typealias Panels = JournalStatsPanels
  private enum Period: Hashable {
    case all, year(Int)
    var year: Int? { if case let .year(value) = self { value } else { nil } }
  }
  private struct Query: Equatable {
    let period: Period
    let revision: Int
  }
  private enum Cover: Identifiable {
    case stories(JournalStatsPanels), map([JournalStats.Destination])
    var id: String { switch self { case .stories: "stories"; case .map: "map" } }
  }

  @Environment(PalateStore.self) private var store
  @Environment(PalateNavigation.self) private var navigation
  @State private var period = Period.all
  @State private var years = [Int]()
  @State private var cache = [Period: JournalStats]()
  @State private var revision = -1
  @State private var restaurant: String?
  @State private var cover: Cover?
  @State private var mapSelection: String?
  @State private var error: String?
  private var year: Int? { period.year }
  private var panels: Panels? { cache[period].flatMap { Panels(stats: $0, year: year) } }
  private var query: Query { Query(period: period, revision: store.revision) }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 24) {
        header
        if !years.isEmpty { picker }
        if let panels {
          archive(panels)
        } else if cache[period] != nil {
          empty
        } else {
          ProgressView("Loading your stats...").frame(maxWidth: .infinity)
        }
      }.padding(.horizontal, 16).padding(.vertical, 8).padding(.bottom, 22)
    }.coordinateSpace(name: "Stats viewport")
      .navigationTitle("Stats").toolbar(.hidden, for: .navigationBar)
      .navigationDestination(item: $restaurant) { JournalRestaurantView(id: $0) }
      .fullScreenCover(item: $cover, onDismiss: openSelection) { item in
        switch item {
        case .stories(let panels): JournalStoriesView(panels: panels)
        case .map(let points):
          JournalStatsMap(points: points) { id in
            mapSelection = id
            cover = nil
          }.ignoresSafeArea().overlay(alignment: .topTrailing) {
            Button("Done") { cover = nil }.buttonStyle(.borderedProminent).padding()
          }
        }
      }
      .sensoryFeedback(.selection, trigger: period)
      .onChange(of: panels.map { _ in period }, initial: true) { _, selected in
        if let selected {
          let year = selected.year ?? Calendar.current.component(.year, from: .now)
          PalateReporting.event(.wrappedViewed(year: year))
        }
      }
      .task(id: query) { await load() }
      .refreshable {
        cache.removeAll()
        await load()
      }.modifier(JournalErrorModifier(message: $error))
  }

  private func openSelection() {
    if let mapSelection {
      restaurant = mapSelection
      self.mapSelection = nil
    }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Panels.caption("Palate / Dining Archive", color: Panels.amber)
        Rectangle().fill(.secondary.opacity(0.22)).frame(height: 1)
        Panels.caption(year.map(String.init) ?? "All Time")
      }
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Stats").font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
          Text(year.map { "Your \($0) culinary journey" } ?? "A look back at your culinary adventures")
            .font(.footnote).foregroundStyle(.secondary)
        }
        Spacer()
        if let panels {
          Button("Stories", systemImage: "rectangle.stack.badge.plus") { cover = .stories(panels) }
            .buttonStyle(.borderedProminent).tint(Panels.amber).controlSize(.small)
        }
      }
    }.padding(.bottom, -4)
  }

  @ViewBuilder private var picker: some View {
    let options = Picker("Archive period", selection: $period) {
      Text("All Time").tag(Period.all)
      ForEach(years, id: \.self) { Text(String($0)).tag(Period.year($0)) }
    }
    if years.count <= 3 {
      options.pickerStyle(.segmented)
    } else {
      HStack {
        Image(systemName: "calendar").foregroundStyle(Panels.amber)
        VStack(alignment: .leading) {
          Panels.caption("Archive period", color: Panels.amber)
          Text("\(years.count) years available").font(.caption2).foregroundStyle(.secondary)
        }
        Spacer()
        options.labelsHidden()
      }.padding(.vertical, 8)
    }
  }

  private var empty: some View {
    VStack(spacing: 18) {
      Image(systemName: "fork.knife").font(.largeTitle).foregroundStyle(Panels.amber)
        .frame(width: 96, height: 96).background(.secondary.opacity(0.12), in: .circle)
      Text("No Dining Data Yet").font(.title2.weight(.semibold))
      Text("Start confirming restaurant visits to see your personalized dining stats!")
        .foregroundStyle(.secondary).multilineTextAlignment(.center)
      Button("Go to Restaurants") { navigation.tab = .restaurants }.buttonStyle(.borderedProminent)
    }.padding(.horizontal, 20).frame(maxWidth: .infinity).padding(.top, 14)
  }

  @ViewBuilder private func archive(_ panels: Panels) -> some View {
    let stats = panels.stats
    panels.michelin(interactive: true)
    if stats.green > 0 { panels.green }
    panels.overview
    if !stats.months.isEmpty { panels.monthly }
    if !stats.pins.isEmpty { map(stats) }
    panels.places
    panels.habits
    if !stats.months.isEmpty { panels.seasonal }
    if period == .all && !stats.years.isEmpty { yearly(stats) }
    if stats.visitsWithRestaurant > 0 { diningStyle(stats) }
    facts(stats)
    panels.deepDive
  }

  private func map(_ stats: JournalStats) -> some View {
    Panels.panel("Dining Map", "map.fill", .mint) {
      HStack {
        let span = year.map { "in \($0)" } ?? "across your confirmed visits"
        Text("Top visited restaurants \(span)").font(.footnote).foregroundStyle(.secondary)
        Spacer()
        Text(JournalStats.countLabel(stats.pinCount, "pin", "pins")).font(.caption2.bold())
          .padding(6).background(.mint.opacity(0.15), in: .capsule)
      }
      JournalStatsMap(points: stats.pins) { restaurant = $0 }
        .frame(height: 220).clipShape(.rect(cornerRadius: 16))
        .overlay(alignment: .topTrailing) {
          Button("Expand map", systemImage: "arrow.up.left.and.arrow.down.right") { cover = .map(stats.pins) }
            .labelStyle(.iconOnly).buttonStyle(.bordered).background(.regularMaterial, in: .capsule).padding(8)
        }
    }
  }

  private func yearly(_ stats: JournalStats) -> some View {
    Panels.panel("Yearly Highlights", "calendar", .blue) {
      ForEach(stats.years.sorted { $0.key > $1.key }, id: \.key) { year, summary in
        HStack {
          VStack(alignment: .leading) {
            Text(String(year)).font(.headline)
            if let top = summary.top {
              Text("Top spot: \(top.name) · \(JournalStats.visitCount(top.visits))")
                .font(.caption).foregroundStyle(.secondary)
            }
          }
          Spacer()
          VStack(alignment: .trailing) {
            Text(summary.visits.formatted()).foregroundStyle(Panels.amber)
            Text(JournalStats.countLabel(summary.restaurantCount, "restaurant", "restaurants"))
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
  }

  private func diningStyle(_ s: JournalStats) -> some View {
    let ratio = Double(s.uniqueRestaurants) / Double(s.visitsWithRestaurant)
    let style: (title: String, icon: String, detail: String) = switch (ratio * 100).rounded() {
    case 60...: ("Adventurous Explorer", "safari.fill", "You love discovering new restaurants!")
    case ...40: ("Loyal Regular", "heart.fill", "You have your favorite spots and stick with them")
    default: ("Balanced Foodie", "scale.3d", "You enjoy both discovering new places and returning to favorites")
    }
    return Panels.panel("Your Dining Style", "scope", .purple) {
      Label(style.title, systemImage: style.icon).font(.headline).foregroundStyle(.purple)
      Text(style.detail).font(.subheadline).foregroundStyle(.secondary)
      LabeledContent("New Places", value: "Return Visits").font(.caption)
      ProgressView(value: ratio).tint(.purple)
      LabeledContent("\(s.uniqueRestaurants) unique", value: JournalStats.countLabel(s.returningVisits, "revisit", "revisits"))
        .font(.caption).foregroundStyle(.secondary)
    }
  }

  private func facts(_ s: JournalStats) -> some View {
    Panels.panel("Fun Facts", "sparkles", Panels.amber) {
      if let hour = s.hours.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }),
        let date = Calendar.current.date(from: .init(hour: hour.key)) {
        fact("Peak Dining Hour", date.formatted(.dateTime.hour()), JournalStats.visitCount(hour.value) + " at this time",
             "clock.fill", .cyan)
      }
      if let month = s.months.min(by: { (-$0.value, $0.key) < (-$1.value, $1.key) }) {
        fact("Busiest Month", month.key.formatted(.dateTime.month(.wide).year()),
             JournalStats.visitCount(month.value), "calendar", .pink)
      }
      if let day = s.days.max(by: { ($0.value, $0.key) < ($1.value, $1.key) }) {
        fact("Favorite Day", Calendar.current.weekdaySymbols[day.key - 1],
             JournalStats.visitCount(day.value), "sun.max.fill", .blue)
      }
      if let c = s.topCuisines.first {
        fact("Signature Cuisine", c.label, JournalStats.visitCount(c.count), "fork.knife", .pink)
      }
      if let c = s.topCities.first {
        fact("Top Dining City", c.label, JournalStats.visitCount(c.count), "building.2.fill", .mint)
      }
      if let top = s.favorite {
        fact("Your Favorite Spot", top.name, JournalStats.visitCount(top.count), "heart.fill", .purple)
      }
      if let run = s.longestRun, run.length > 1 {
        let dates = [run.first, run.last].map { $0.formatted(date: .abbreviated, time: .omitted) }
        fact("Longest Streak", "\(run.length) consecutive days", dates.joined(separator: " – "), "flame.fill", .green)
      }
      if let start = s.start {
        fact(year.map { "First Visit in \($0)" } ?? "Foodie Journey Started",
             start.formatted(date: .long, time: .omitted), nil, "star.fill", Panels.amber)
      }
    }
  }

  private func fact(_ name: String, _ value: String, _ detail: String?, _ icon: String, _ tint: Color) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon).foregroundStyle(tint).frame(width: 36, height: 36)
        .background(tint.opacity(0.14), in: .circle)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.caption).foregroundStyle(.secondary)
        Text(value).font(.headline)
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      }
      Spacer()
    }.padding(.vertical, 3)
  }

  private func load() async {
    let request = query
    if request.revision != revision {
      cache.removeAll()
      revision = request.revision
    }
    guard cache[request.period] == nil else { return }
    do {
      let state = store.signposter.beginInterval("Dining statistics", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Dining statistics", state) }
      let needsYears = request.period != .all && cache.isEmpty
      let (stats, availableYears) = try await store.database.read { db in
        let stats = try JournalStats.load(db, year: request.period.year)
        return (stats, needsYears ? try JournalStats.availableYears(db) : nil)
      }
      try Task.checkCancellation()
      guard request == query else { return }
      if let availableYears {
        years = availableYears
        if let year, !availableYears.contains(year) {
          period = .all
          return
        }
      }
      if cache.count >= 5 { cache = cache.filter { $0.key == .all } }
      cache[period] = stats
      if period == .all { years = stats.years.keys.sorted(by: >) }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
