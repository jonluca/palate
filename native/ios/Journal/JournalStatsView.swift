import SwiftUI
import os

struct JournalStatsView: View {
  @Environment(PalateStore.self) private var store
  @Environment(PalateNavigation.self) private var navigation
  @State private var year = 0
  @State private var years: [Int] = []
  private var stats: JournalStats? { cache[year] }
  @State private var cache: [Int: JournalStats] = [:]
  @State private var revision = -1
  @State private var restaurant: String?
  @State private var stories = false
  @State private var expandedMap = false
  @State private var expandedSelection: String?
  @State private var error: String?
  private var key: [Int] { [year, store.revision] }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 24) {
        VStack(alignment: .leading, spacing: 12) {
          HStack {
            JournalStatsPanels.caption("Palate / Dining Archive", color: JournalStatsPanels.amber)
            Rectangle().fill(.secondary.opacity(0.22)).frame(height: 1)
            JournalStatsPanels.caption(year == 0 ? "All Time" : String(year))
          }
          HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Stats").font(.largeTitle.weight(.semibold)).accessibilityAddTraits(.isHeader)
              Text(
                year == 0
                  ? "A look back at your culinary adventures"
                  : "Your \(String(year)) culinary journey"
              ).font(.footnote).foregroundStyle(.secondary)
            }
            Spacer()
            if (stats?.count ?? 0) > 0 {
              Button {
                stories = true
              } label: {
                Label("Stories", systemImage: "rectangle.stack.badge.plus")
              }.buttonStyle(.borderedProminent).tint(JournalStatsPanels.amber).controlSize(.small)
            }
          }
        }.padding(.bottom, -4)
        if !years.isEmpty {
          if years.count <= 3 {
            Picker("Archive period", selection: $year) { options }.pickerStyle(.segmented)
          } else {
            HStack {
              Image(systemName: "calendar").foregroundStyle(JournalStatsPanels.amber)
              VStack(alignment: .leading) {
                JournalStatsPanels.caption("Archive period", color: JournalStatsPanels.amber)
                Text("\(years.count) years available").font(.caption2).foregroundStyle(.secondary)
              }
              Spacer()
              Picker("Archive period", selection: $year) { options }.labelsHidden()
            }.padding(.vertical, 8)
          }
        }
        if let s = stats, s.count > 0 {
          let panels = JournalStatsPanels(stats: s, year: year)
          panels.michelin(interactive: true)
          if s.green > 0 { panels.green }
          panels.overview
          if !s.months.isEmpty { panels.monthly }
          if s.pinCount > 0 {
            JournalStatsPanels.panel("Dining Map", "map.fill", .mint) {
              HStack {
                Text(
                  year == 0
                    ? "Top visited restaurants across your confirmed visits"
                    : "Top visited restaurants in \(String(year))"
                ).font(.footnote).foregroundStyle(.secondary)
                Spacer()
                Text("\(s.pinCount) \(s.pinCount == 1 ? "pin" : "pins")").font(.caption2.bold())
                  .padding(6).background(
                    .mint.opacity(0.15), in: .capsule)
              }
              JournalStatsGraphic { JournalStatsMap(points: mapPoints(s)) { restaurant = $0 } }
                .frame(height: 220).clipShape(.rect(cornerRadius: 16))
                .overlay(alignment: .topTrailing) {
                  Button {
                    expandedMap = true
                  } label: {
                    Label("Expand map", systemImage: "arrow.up.left.and.arrow.down.right")
                      .labelStyle(.iconOnly)
                  }.buttonStyle(.bordered).background(.regularMaterial, in: .capsule).padding(8)
                }
            }
          }
          if !s.cities.isEmpty { panels.locations }
          if !s.cuisines.isEmpty { panels.cuisines }
          if !s.meals.isEmpty { panels.diningTimes }
          panels.weekdays
          if s.photos > 0 { panels.photography }
          if !s.months.isEmpty { panels.seasonal }
          if year == 0 && !s.years.isEmpty { yearly(s) }
          if s.visitsWithRestaurant > 0 { diningStyle(s) }
          facts(s)
          panels.deepDive
        } else if stats != nil {
          VStack(spacing: 18) {
            Image(systemName: "fork.knife").font(.largeTitle).foregroundStyle(
              JournalStatsPanels.amber
            ).frame(width: 96, height: 96).background(.secondary.opacity(0.12), in: .circle)
            Text("No Dining Data Yet").font(.title2.weight(.semibold))
            Text("Start confirming restaurant visits to see your personalized dining stats!")
              .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Go to Restaurants") { navigation.tab = .restaurants }.buttonStyle(
              .borderedProminent)
          }.padding(.horizontal, 20).frame(maxWidth: .infinity).padding(.top, 14)
        } else {
          ProgressView("Loading your stats...").frame(maxWidth: .infinity)
        }
      }.padding(.horizontal, 16).padding(.vertical, 8).padding(.bottom, 22)
    }.coordinateSpace(name: "Stats viewport")
      .navigationTitle("Stats").toolbar(.hidden, for: .navigationBar)
      .navigationDestination(item: $restaurant) { JournalRestaurantView(id: $0) }
      .fullScreenCover(
        isPresented: $expandedMap,
        onDismiss: {
          if let selected = expandedSelection {
            expandedSelection = nil
            restaurant = selected
          }
        }
      ) {
        if let stats {
          ExpandedJournalStatsMap(points: mapPoints(stats)) { id in
            expandedSelection = id
            expandedMap = false
          }
        }
      }
      .fullScreenCover(isPresented: $stories) {
        if let stats { JournalStoriesView(stats: stats, year: year) }
      }
      .sensoryFeedback(.selection, trigger: year)
      .onChange(of: stats == nil ? nil : year, initial: true) { _, period in
        if let period, (stats?.count ?? 0) > 0 {
          PalateReporting.event(
            "wrapped_viewed",
            fields: ["year": period == 0 ? Calendar.current.component(.year, from: .now) : period])
        }
      }
      .task(id: key) { await load() }.refreshable {
        cache = [:]
        await load()
      }.modifier(JournalErrorModifier(message: $error))
  }

  @ViewBuilder private var options: some View {
    Text("All Time").tag(0)
    ForEach(years, id: \.self) { Text(String($0)).tag($0) }
  }
  private func mapPoints(_ s: JournalStats) -> [JournalStats.Destination] {
    s.restaurants.values.filter(\.isMapPoint).sorted {
      $0.count == $1.count
        ? ($0.name == $1.name ? $0.id < $1.id : $0.name < $1.name) : $0.count > $1.count
    }
  }
  private func yearly(_ s: JournalStats) -> some View {
    JournalStatsPanels.panel("Yearly Highlights", "calendar", .blue) {
      ForEach(years, id: \.self) { year in
        let summary = s.years[year]
        let placeCount = summary?.restaurantCount ?? 0
        HStack {
          VStack(alignment: .leading) {
            Text(String(year)).font(.headline)
            if let summary, let id = summary.topRestaurantID, let name = s.restaurants[id]?.name {
              let visits = summary.topVisitCount
              Text("Top spot: \(name) · \(visits) \(visits == 1 ? "visit" : "visits")").font(
                .caption
              ).foregroundStyle(.secondary)
            }
          }
          Spacer()
          VStack(alignment: .trailing) {
            Text((summary?.visits ?? 0).formatted()).foregroundStyle(JournalStatsPanels.amber)
            Text("\(placeCount) \(placeCount == 1 ? "restaurant" : "restaurants")").font(
              .caption
            ).foregroundStyle(.secondary)
          }
        }
      }
    }
  }
  private func diningStyle(_ s: JournalStats) -> some View {
    let ratio = Double(s.uniqueRestaurants) / Double(max(1, s.visitsWithRestaurant))
    let percent = (ratio * 100).rounded()
    let title =
      percent >= 60 ? "Adventurous Explorer" : percent <= 40 ? "Loyal Regular" : "Balanced Foodie"
    return JournalStatsPanels.panel("Your Dining Style", "scope", .purple) {
      Label(
        title,
        systemImage: percent >= 60 ? "safari.fill" : percent <= 40 ? "heart.fill" : "scale.3d"
      ).font(.headline).foregroundStyle(.purple)
      Text(
        percent >= 60
          ? "You love discovering new restaurants!"
          : percent <= 40
            ? "You have your favorite spots and stick with them"
            : "You enjoy both discovering new places and returning to favorites"
      ).font(.subheadline).foregroundStyle(.secondary)
      HStack {
        Text("New Places")
        Spacer()
        Text("Return Visits")
      }.font(.caption)
      ProgressView(value: ratio).tint(.purple)
      HStack {
        Text("\(s.uniqueRestaurants) unique")
        Spacer()
        Text(JournalStats.countLabel(s.returningVisits, "revisit", "revisits"))
      }.font(.caption).foregroundStyle(.secondary)
    }
  }
  private func facts(_ s: JournalStats) -> some View {
    JournalStatsPanels.panel("Fun Facts", "sparkles", JournalStatsPanels.amber) {
      if let hour = s.hours.sorted(by: {
        $0.value == $1.value ? $0.key > $1.key : $0.value > $1.value
      }).first, let date = Calendar.current.date(from: .init(hour: hour.key)) {
        fact(
          "Peak Dining Hour", date.formatted(.dateTime.hour()), JournalStats.visitCount(hour.value) + " at this time",
          "clock.fill", .cyan)
      }
      if let month = s.months.sorted(by: {
        $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
      }).first {
        fact(
          "Busiest Month", month.key.formatted(.dateTime.month(.wide).year()),
          JournalStats.visitCount(month.value), "calendar", .pink)
      }
      if let day = s.days.sorted(by: {
        $0.value == $1.value ? $0.key > $1.key : $0.value > $1.value
      }).first, (1...7).contains(day.key) {
        fact(
          "Favorite Day", Calendar.current.weekdaySymbols[day.key - 1], JournalStats.visitCount(day.value),
          "sun.max.fill", .blue)
      }
      if let c = JournalStats.ranking(s.cuisines).first {
        fact("Signature Cuisine", c.label, JournalStats.visitCount(c.count), "fork.knife", .pink)
      }
      if let c = s.topCities.first {
        fact(
          "Top Dining City", c.label,
          JournalStats.visitCount(c.count), "building.2.fill", .mint)
      }
      if let top = s.favorite {
        fact("Your Favorite Spot", top.name, JournalStats.visitCount(top.count), "heart.fill", .purple)
      }
      if s.streak > 1, let first = s.streakStart, let last = s.streakEnd {
        fact(
          "Longest Streak", "\(s.streak) consecutive days",
          "\(first.formatted(date:.abbreviated,time:.omitted)) – \(last.formatted(date:.abbreviated,time:.omitted))",
          "flame.fill", .green)
      }
      if let start = s.start {
        fact(
          year > 0 ? "First Visit in \(year)" : "Foodie Journey Started",
          start.formatted(date: .long, time: .omitted),
          nil, "star.fill", JournalStatsPanels.amber)
      }
    }
  }
  private func fact(
    _ name: String, _ value: String, _ detail: String?, _ icon: String, _ tint: Color
  ) -> some View {
    HStack(spacing: 12) {
      Image(systemName: icon).foregroundStyle(tint).frame(width: 36, height: 36).background(
        tint.opacity(0.14), in: .circle)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.caption).foregroundStyle(.secondary)
        Text(value).font(.headline)
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      }
      Spacer()
    }.padding(.vertical, 3)
  }
  private func load() async {
    let (y, r) = (year, store.revision)
    if r != revision {
      cache = [:]
      revision = r
    }
    guard cache[y] == nil else { return }
    do {
      let state = store.signposter.beginInterval(
        "Dining statistics", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Dining statistics", state) }
      let needsYears = y != 0 && cache.isEmpty
      let (result, availableYears) = try await store.database.read { db in
        let result = try JournalStats.load(db, year: y == 0 ? nil : y)
        let availableYears = needsYears ? try JournalStats.availableYears(db) : nil
        return (result, availableYears)
      }
      try Task.checkCancellation()
      guard y == year && r == store.revision else { return }
      if cache.count > 5 { cache = cache[0].map { [0: $0] } ?? [:] }
      if let availableYears {
        years = availableYears
        if !years.contains(y) {
          year = 0
          return
        }
      }
      cache[y] = result
      if y == 0 { years = result.years.keys.sorted(by: >) }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
