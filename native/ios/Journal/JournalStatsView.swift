import Charts
import SwiftUI
import os

struct JournalStatsView: View {
  @Environment(PalateStore.self) private var store
  @State private var year = 0
  @State private var years: [Int] = []
  @State private var stats: JournalStats?
  @State private var cache: [Int: JournalStats] = [:]
  @State private var revision = -1
  @State private var restaurant: String?
  @State private var stories = false
  @State private var error: String?
  private var key: [Int] { [year, store.revision] }

  var body: some View {
    List {
      if !years.isEmpty {
        Picker("Period", selection: $year) {
          Text("All time").tag(0)
          ForEach(years, id: \.self) { Text(String($0)).tag($0) }
        }
      }
      if let stats, stats.count > 0 {
        Section("Dining highlights") {
          Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 16) {
            GridRow {
              metric("Visits", stats.count, "fork.knife", .orange)
              metric("Restaurants", stats.restaurants.count, "building.2", .purple)
            }
            GridRow {
              metric("Cities", stats.cities.count, "mappin.and.ellipse", .green)
              let fourth = stats.fourthHighlight(year: year)
              metric(fourth.label, fourth.value, fourth.icon, .pink)
            }
          }.padding(.vertical, 6)
        }
        awardSection(stats)
        if !stats.months.isEmpty {
          Section("Dining activity") {
            JournalStatsGraphic {
              Chart(stats.months.keys.sorted(), id: \.self) { date in
                BarMark(
                  x: .value("Month", date, unit: .month),
                  y: .value("Visits", stats.months[date] ?? 0)
                ).foregroundStyle(.orange.gradient)
              }
            }.frame(height: 170)
          }
        }
        if !stats.restaurants.isEmpty {
          let points = Array(
            stats.restaurants.values.sorted {
              $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count
            })
          Section("Dining map") {
            JournalStatsGraphic {
              JournalStatsMap(points: points) { restaurant = $0 }
            }.frame(height: 175).clipShape(.rect(cornerRadius: 12))
            NavigationLink("Expand map") {
              ExpandedJournalStatsMap(points: points)
            }
          }
        }
        breakdown("Your dining world", values: JournalStats.ranking(stats.cities).prefix(10))
        breakdown("Top countries", values: stats.topCountries)
        breakdown("Favorite cuisines", values: JournalStats.ranking(stats.cuisines).prefix(5))
        breakdown("When you dine", values: JournalStats.ranking(stats.meals)[...])
        Section("Weekend vs weekday") {
          LabeledContent("Weekend", value: "\(stats.weekends)")
          LabeledContent("Weekday", value: "\(stats.count-stats.weekends)")
        }
        if stats.photos > 0 {
          Section("Your food photography") {
            LabeledContent("Photos", value: stats.photos.formatted())
            LabeledContent(
              "Average per visit",
              value: (Double(stats.photos) / Double(stats.count)).formatted(
                .number.precision(.fractionLength(1))))
            LabeledContent(stats.mostPhotographed, value: "\(stats.maxPhotos) photos")
          }
        }
        Section("Your dining style") {
          let single = stats.restaurants.values.filter { $0.count == 1 }.count
          LabeledContent("New restaurants", value: "\(single)")
          LabeledContent(
            "Returning visits",
            value: "\(stats.restaurants.values.filter { $0.count>1 }.reduce(0){ $0+$1.count })")
          LabeledContent(
            "Explorer ratio",
            value: (Double(stats.restaurants.count) / Double(stats.count)).formatted(
              .percent.precision(.fractionLength(0))))
        }
        if !stats.months.isEmpty {
          Section("Seasonal rhythm") {
            ForEach(stats.seasonTotals) { season in
              LabeledContent(
                season.label,
                value: "\(season.count) · "
                  + (Double(season.count) / Double(stats.count)).formatted(
                    .percent.precision(.fractionLength(0))))
            }
          }
        }
        facts(stats)
        Section("Deep dive") { ForEach(stats.insights, id: \.self) { Text($0) } }
        if year == 0 {
          Section("Yearly highlights") {
            ForEach(years, id: \.self) { year in
              let places = stats.yearlyPlaces[year] ?? [:]
              VStack(alignment: .leading) {
                Text(String(year)).font(.headline)
                Text("\(stats.yearlyCounts[year] ?? 0) visits · \(places.count) restaurants")
                if let id = places.max(by: { $0.value < $1.value })?.key,
                  let favorite = stats.restaurants[id]
                {
                  Text(favorite.name).foregroundStyle(.secondary)
                }
              }
            }
          }
        }
      } else if stats != nil {
        ContentUnavailableView(
          "Your dining story starts here", systemImage: "chart.bar",
          description: Text("Confirm restaurant visits to see your stats."))
      } else {
        ProgressView()
      }
    }
    .coordinateSpace(name: "Stats viewport")
    .navigationDestination(item: $restaurant) { JournalRestaurantView(id: $0) }
    .navigationTitle("Stats").navigationBarTitleDisplayMode(.large)
    .toolbar {
      if let stats, stats.count > 0 {
        Button {
          stories = true
        } label: {
          Label("Stories", systemImage: "rectangle.stack")
        }
      }
    }
    .sheet(isPresented: $stories) { if let stats { JournalStoriesView(stats: stats, year: year) } }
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

  private func metric(_ name: String, _ value: Int, _ icon: String, _ color: Color) -> some View {
    metric(name, value.formatted(), icon, color)
  }
  private func metric(_ name: String, _ value: String, _ icon: String, _ color: Color) -> some View
  {
    VStack(alignment: .leading, spacing: 4) {
      Label(name, systemImage: icon).font(.caption).foregroundStyle(color)
      Text(value).font(.title.bold().monospacedDigit())
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func awardSection(_ s: JournalStats) -> some View {
    if !s.awards.isEmpty || s.green > 0 {
      Section("Michelin Index") {
        LabeledContent("Accumulated stars", value: "\(s.stars)")
        LabeledContent("Distinct stars", value: "\(s.accumulatedDistinctStars)")
        LabeledContent("Starred restaurants", value: "\(s.starredRestaurants)")
        ForEach(["3 Stars", "2 Stars", "1 Star", "Bib Gourmand", "Selected"], id: \.self) { award in
          if let places = s.awards[award] {
            DisclosureGroup("\(award) · \(places.values.reduce(0,+)) visits") {
              ForEach(
                places.keys.sorted {
                  (s.restaurants[$0]?.name ?? "") < (s.restaurants[$1]?.name ?? "")
                }, id: \.self
              ) { id in
                if let p = s.restaurants[id] {
                  NavigationLink {
                    JournalRestaurantView(id: id)
                  } label: {
                    LabeledContent(p.name, value: "\(places[id] ?? 0)")
                  }
                }
              }
            }
          }
        }
        if s.green > 0 {
          Label("\(s.green) Green Star visits", systemImage: "leaf.fill").foregroundStyle(.green)
        }
      }
    }
  }
  @ViewBuilder private func breakdown(_ title: String, values: ArraySlice<JournalStats.Ranked>)
    -> some View
  {
    if !values.isEmpty {
      Section(title) { ForEach(values) { LabeledContent($0.label, value: $0.count.formatted()) } }
    }
  }

  private func facts(_ s: JournalStats) -> some View {
    Section("Fun facts") {
      if let start = s.start {
        LabeledContent(
          year > 0 ? "First visit this year" : "First visit",
          value: start.formatted(date: .abbreviated, time: .omitted))
        LabeledContent("Visits per month", value: s.averagePerMonth(year: year))
      }
      LabeledContent("Longest streak", value: "\(s.streak) days")
      if let month = s.months.max(by: { $0.value < $1.value }) {
        LabeledContent("Busiest month", value: month.key.formatted(.dateTime.month(.wide).year()))
      }
      if let hour = s.hours.max(by: { $0.value < $1.value })?.key,
        let d = Calendar.current.date(from: .init(hour: hour))
      {
        LabeledContent("Peak dining hour", value: d.formatted(.dateTime.hour()))
      }
      if let day = s.days.max(by: { $0.value < $1.value })?.key, (1...7).contains(day) {
        LabeledContent("Favorite day", value: Calendar.current.weekdaySymbols[day - 1])
      }
      if let favorite = s.restaurants.values.max(by: { $0.count < $1.count }), favorite.count > 1 {
        LabeledContent("Favorite spot", value: favorite.name)
      }
    }
  }
  private func load() async {
    let (y, r) = (year, store.revision)
    if r != revision {
      cache = [:]
      revision = r
    }
    if let cached = cache[y] {
      stats = cached
      return
    }
    do {
      let state = store.signposter.beginInterval(
        "Dining statistics", id: store.signposter.makeSignpostID())
      defer { store.signposter.endInterval("Dining statistics", state) }
      let result = try await store.database.read {
        try JournalStats.load($0, year: y == 0 ? nil : y)
      }
      try Task.checkCancellation()
      guard y == year && r == store.revision else { return }
      if cache.count > 5 { cache = cache[0].map { [0: $0] } ?? [:] }
      cache[y] = result
      stats = result
      if y == 0 { years = result.yearlyCounts.keys.sorted(by: >) }
    } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
  }
}
