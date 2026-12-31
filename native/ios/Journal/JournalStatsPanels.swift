import SwiftUI

/// Reuse the same chart, rankings and totals in the archive and the exported stories.
@MainActor struct JournalStatsPanels {
  let stats: JournalStats
  let year: Int?

  static let amber = Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
  typealias Highlight = JournalStats.Highlight

  init?(stats: JournalStats, year: Int?) {
    guard stats.count > 0 else { return nil }
    self.stats = stats
    self.year = year
  }

  var highlights: (visits: Highlight, restaurants: Highlight, cities: Highlight, fourth: Highlight) {
    (("Visits", stats.count.formatted(), "mappin"),
     ("Restaurants", stats.uniqueRestaurants.formatted(), "fork.knife"),
     ("Cities", stats.cities.isEmpty ? "—" : stats.cities.count.formatted(), "building.2.fill"),
     stats.fourthHighlight(year: year))
  }

  @ViewBuilder var places: some View {
    if !stats.cities.isEmpty { locations }
    if !stats.cuisines.isEmpty { cuisines }
  }

  @ViewBuilder var habits: some View {
    if !stats.meals.isEmpty { diningTimes }
    weekdays
    if stats.photos > 0 { photography }
  }

  static func caption(_ text: String, color: Color = .secondary) -> some View {
    Text(text.uppercased()).font(.caption2.weight(.semibold)).tracking(1.1).foregroundStyle(color)
      .fixedSize(horizontal: true, vertical: false).padding(.vertical, 1.5)
  }

  static func panel<Content: View>(
    _ title: String, _ icon: String, _ color: Color, @ViewBuilder content: () -> Content
  ) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 12) {
        Circle().fill(color).frame(width: 8, height: 8)
        Text(title.uppercased()).font(.caption.weight(.semibold)).padding(.vertical, 1)
          .tracking(1.2).fixedSize(horizontal: true, vertical: false)
        Rectangle().fill(.white.opacity(0.15)).frame(height: 1)
        Image(systemName: icon).font(.system(size: 13)).foregroundStyle(.secondary)
      }
      content()
    }
  }

  var overview: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(alignment: .bottom) {
        VStack(alignment: .leading, spacing: 4) {
          Self.caption("Palate Index", color: Self.amber)
          Text("Your dining record, distilled.").font(.title3.weight(.semibold))
        }
        Spacer()
        Self.caption("04 signals")
      }
      Divider()
      let items = highlights
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          stat("01", items.visits, Self.amber)
          Rectangle().fill(.white.opacity(0.12)).frame(width: 1)
          stat("02", items.restaurants, .mint)
        }
        Divider()
        HStack(spacing: 16) {
          stat("03", items.cities, .cyan)
          Rectangle().fill(.white.opacity(0.12)).frame(width: 1)
          stat("04", items.fourth, .pink)
        }
      }
      Divider()
    }
  }

  private func stat(_ index: String, _ item: Highlight, _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Self.caption(index, color: tint).padding(.bottom, 8)
      Text(item.value).font(.title.weight(.semibold).monospacedDigit())
      Self.caption(item.label)
    }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
  }

  var monthly: some View {
    // Stats stores Gregorian months and the chart has exactly twelve columns.
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = .current
    let months = calendar.shortMonthSymbols
    let totals = stats.monthlyVisits
    let maximum = max(1, totals.max() ?? 1)
    return Self.panel("Monthly Visits", "chart.bar.fill", Self.amber) {
      VStack(spacing: 12) {
        Divider()
        HStack(alignment: .bottom, spacing: 4) {
          ForEach(totals.indices, id: \.self) { i in
            let count = totals[i]
            let fraction = Double(count) / Double(maximum)
            VStack(spacing: 5) {
              Text(count == 0 ? " " : String(count)).foregroundStyle(.secondary)
              UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                .fill(count > 0 ? Self.amber.opacity(0.4 + fraction * 0.6) : .white.opacity(0.1))
                .frame(height: count > 0 ? max(8, 100 * fraction) : 2)
                .frame(height: 100, alignment: .bottom)
              Text(months[i]).padding(.vertical, 1.5).foregroundStyle(.secondary.opacity(0.75))
            }.font(.caption2).minimumScaleFactor(0.65).lineLimit(1).frame(maxWidth: .infinity)
              .accessibilityElement(children: .ignore)
              .accessibilityLabel("\(months[i]), \(JournalStats.visitCount(count))")
          }
        }.padding(.vertical, 4)
        Divider()
      }
    }
  }

  @ViewBuilder func michelin(interactive: Bool) -> some View {
    if stats.guideVisits > 0 {
      Self.panel("Michelin Index", "star.fill", Self.amber) {
        HStack(alignment: .bottom) {
          VStack(alignment: .leading) {
            Self.caption("Michelin stars", color: Self.amber)
            Text(stats.stars.formatted()).font(.system(size: 56, weight: .semibold))
              .monospacedDigit().foregroundStyle(Self.amber).lineLimit(1).minimumScaleFactor(0.6)
            Text("Includes repeat visits").font(.caption).foregroundStyle(.secondary)
          }
          Spacer()
          VStack(alignment: .trailing, spacing: 3) {
            Text(stats.guideVisits.formatted()).font(.title2.bold())
            Self.caption(stats.guideVisits == 1 ? "guide visit" : "guide visits")
            Text(stats.guideRestaurants.formatted()).font(.title3.bold())
            Self.caption(stats.guideRestaurants == 1 ? "restaurant" : "restaurants")
          }
        }.padding(16).background(
          LinearGradient(
            colors: [Self.amber.opacity(0.20), Self.amber.opacity(0.04), .clear],
            startPoint: .topLeading, endPoint: .bottomTrailing))
        VStack(spacing: 0) {
          ForEach(JournalStats.Distinction.allCases, id: \.self) { award in
            if let places = stats.awards[award.rawValue] {
              JournalStatsAwardRow(award: award, places: places, interactive: interactive)
              Divider()
            }
          }
        }.id(year)
      }
    }
  }

  var green: some View {
    HStack(spacing: 14) {
      Image(systemName: "leaf.fill").font(.title).foregroundStyle(.green)
      VStack(alignment: .leading) {
        Text("Eco-Conscious Diner").font(.headline)
        Text(
          "You visited \(stats.green) Michelin Green Star \(stats.green == 1 ? "restaurant" : "restaurants")"
        )
        Text("Supporting sustainable gastronomy").font(.caption).foregroundStyle(.secondary)
      }
    }.frame(maxWidth: .infinity, alignment: .leading).padding().background(.green.opacity(0.10))
  }
  private var locations: some View {
    Self.panel("Your Dining World", "globe.americas.fill", .mint) {
      PalateWrapLayout {
        ForEach(stats.topCountries) { item in
          HStack(spacing: 5) {
            Text(item.label)
            Text(item.count.formatted()).font(.caption2.bold()).padding(.horizontal, 5).background(
              .mint.opacity(0.2), in: .capsule)
          }
          .font(.footnote.weight(.medium)).foregroundStyle(.mint).padding(.horizontal, 9).padding(
            .vertical, 6
          ).background(.mint.opacity(0.12), in: .capsule)
        }
      }
      ForEach(stats.topCities) { item in
        VStack(spacing: 5) {
          LabeledContent(item.label, value: JournalStats.visitCount(item.count)).font(.subheadline)
          ProgressView(value: Double(item.count), total: Double(stats.topCities.first?.count ?? 1))
            .tint(.mint)
        }
      }
    }
  }
  private var cuisines: some View {
    Self.panel("Favorite Cuisines", "fork.knife", .pink) {
      PalateWrapLayout {
        ForEach(stats.topCuisines) { item in
          Text("\(item.label)  \(item.count)").font(.subheadline.weight(.medium))
            .padding(.horizontal, 9).padding(.vertical, 7).background(.pink.opacity(0.12), in: .capsule)
        }
      }
    }
  }

  private struct Segment: Identifiable {
    let label: String
    let count: Int
    let icon: String
    let color: Color
    var id: String { label }
  }

  private var diningTimes: some View {
    let total = stats.meals.values.reduce(0, +)
    func meal(_ meal: JournalStats.Meal, _ icon: String, _ color: Color) -> Segment {
      Segment(label: meal.rawValue.capitalized, count: stats.meals[meal.rawValue] ?? 0, icon: icon, color: color)
    }
    let meals = [
      meal(.breakfast, "sunrise.fill", .orange), meal(.lunch, "sun.max.fill", .yellow),
      meal(.dinner, "moon.fill", .indigo), meal(.lateNight, "moon.stars.fill", .purple),
    ]
    return Self.panel("When You Dine", "clock.fill", .indigo) {
      if total < stats.count {
        Text("Based on " + JournalStats.visitCount(total) + " with a recorded time")
          .font(.caption).foregroundStyle(.secondary)
      }
      GeometryReader { geometry in
        HStack(spacing: 0) {
          ForEach(meals) { item in
            item.color.frame(width: geometry.size.width * CGFloat(item.count) / CGFloat(total))
          }
        }
      }.frame(height: 16).clipShape(.capsule)
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
        ForEach(meals) { item in
          HStack {
            Image(systemName: item.icon).foregroundStyle(item.color)
            VStack(alignment: .leading) {
              Text(item.label).font(.subheadline)
              Text("\(percent(item.count, of: total)) (\(item.count))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
          }.padding(8)
        }
      }
    }
  }

  private func percent(_ value: Int, of total: Int) -> String {
    (Double(value) / Double(total)).formatted(.percent.precision(.fractionLength(0)))
  }

  private var weekdays: some View {
    Self.panel("Weekend vs Weekday", "calendar", .blue) {
      HStack {
        day("Weekday", stats.count - stats.weekends, .blue, "briefcase.fill")
        Divider().frame(height: 80)
        day("Weekend", stats.weekends, .pink, "sun.max.fill")
      }
    }
  }
  private func day(_ label: String, _ n: Int, _ color: Color, _ icon: String) -> some View {
    VStack(spacing: 4) {
      VStack {
        Image(systemName: icon)
        Text(percent(n, of: stats.count)).font(.title3.weight(.semibold))
      }
      .frame(width: 84, height: 84).foregroundStyle(color).background(
        color.opacity(0.15), in: .circle)
      Text(label).font(.subheadline.weight(.semibold))
      Text(JournalStats.visitCount(n)).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
  private var photography: some View {
    Self.panel("Your Food Photography", "camera.fill", .cyan) {
      HStack {
        summary("Total Photos", stats.photos.formatted())
        Divider()
        let average = Double(stats.photos) / Double(stats.count)
        summary("Avg Per Visit", average.formatted(.number.precision(.fractionLength(0...1))))
      }
      if let top = stats.photoLeader {
        Label("Most Photographed", systemImage: "camera.fill").font(.caption).foregroundStyle(.secondary)
        LabeledContent(top.label, value: JournalStats.countLabel(top.count, "photo", "photos"))
      }
    }
  }

  private func summary(_ label: String, _ value: String) -> some View {
    VStack(spacing: 5) {
      Text(value).font(.title.bold().monospacedDigit()).foregroundStyle(.cyan)
      Self.caption(label)
    }.frame(maxWidth: .infinity)
  }

  var seasonal: some View {
    let months = stats.monthlyVisits
    let seasons = [
      Segment(label: "Winter", count: months[11] + months[0] + months[1], icon: "snowflake", color: .cyan),
      Segment(label: "Spring", count: months[2...4].reduce(0, +), icon: "camera.macro", color: .mint),
      Segment(label: "Summer", count: months[5...7].reduce(0, +), icon: "sun.max.fill", color: Self.amber),
      Segment(label: "Fall", count: months[8...10].reduce(0, +), icon: "leaf.fill", color: .orange),
    ]
    return Self.panel("Seasonal Rhythm", "leaf.fill", .orange) {
      Divider()
      if let peak = seasons.max(by: { $0.count < $1.count }) {
        HStack {
          Text("Peak season").font(.footnote).foregroundStyle(.secondary)
          Spacer()
          Text("\(peak.label) · \(percent(peak.count, of: stats.count))")
            .font(.subheadline.weight(.semibold)).foregroundStyle(peak.color)
        }
        ForEach(seasons) { item in
          VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
              Image(systemName: item.icon).font(.system(size: 14))
                .frame(width: 32, height: 32).background(item.color.opacity(0.20), in: .circle)
              Text(item.label).font(.subheadline.weight(.medium))
              Spacer()
              Text("\(percent(item.count, of: stats.count)) · \(item.count.formatted())")
                .font(.footnote).foregroundStyle(item.color)
            }
            GeometryReader { geometry in
              Capsule().fill(.secondary.opacity(0.18)).overlay(alignment: .leading) {
                Capsule().fill(item.color).frame(width: geometry.size.width * CGFloat(item.count) / CGFloat(peak.count))
              }
            }.frame(height: 8)
          }
        }
      }
      Divider()
    }
  }

  var deepDive: some View {
    Self.panel("Deep Dive", "magnifyingglass", Self.amber) {
      // Render every pair eagerly so exported posters contain all tiles.
      Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 10) {
        let values = stats.insightCards(year: year)
        ForEach(0..<(values.count / 2), id: \.self) { row in
          GridRow {
            insight(values[row * 2], row * 2)
            insight(values[row * 2 + 1], row * 2 + 1)
          }
        }
      }
    }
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
