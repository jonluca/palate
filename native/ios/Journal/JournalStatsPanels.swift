import SwiftUI

/// Reuse the same chart, rankings and totals in the archive and the exported stories.
@MainActor struct JournalStatsPanels {
  let stats: JournalStats
  let year: Int

  static let amber = Color(red: 251 / 255, green: 191 / 255, blue: 36 / 255)
  static let awards = ["3 Stars", "2 Stars", "1 Star", "Bib Gourmand", "Selected"]
  static let meals = ["Breakfast", "Lunch", "Dinner", "Late night"]
  var totalGuide: Int { stats.guideVisits }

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
        Text(title.uppercased()).font(.caption.weight(.semibold)).padding(.vertical, 1).tracking(
          1.2
        ).fixedSize(
          horizontal: true, vertical: false)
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
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          stat("01", "Visits", stats.count.formatted(), Self.amber)
          Rectangle().fill(.white.opacity(0.12)).frame(width: 1)
          stat("02", "Restaurants", stats.uniqueRestaurants.formatted(), .mint)
        }
        Divider()
        HStack(spacing: 16) {
          stat("03", "Cities", stats.cities.isEmpty ? "—" : stats.cities.count.formatted(), .cyan)
          Rectangle().fill(.white.opacity(0.12)).frame(width: 1)
          let fourth = stats.fourthHighlight(year: year)
          stat("04", fourth.label, fourth.value, .pink)
        }
      }
      Divider()
    }
  }
  private func stat(_ index: String, _ label: String, _ value: String, _ tint: Color) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Self.caption(index, color: tint).padding(.bottom, 8)
      Text(value).font(.title.weight(.semibold).monospacedDigit())
      Self.caption(label)
    }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(
      children: .combine)
  }

  var monthly: some View {
    let months = Calendar.current.shortMonthSymbols
    let totals = stats.months.reduce(into: [Int](repeating: 0, count: 12)) { values, pair in
      values[Calendar.current.component(.month, from: pair.key) - 1] += pair.value
    }
    let maximum = max(1, totals.max() ?? 1)
    return Self.panel("Monthly Visits", "chart.bar.fill", Self.amber) {
      VStack(spacing: 12) {
        Divider()
        HStack(alignment: .bottom, spacing: 4) {
          ForEach(0..<12, id: \.self) { i in
            let fraction = CGFloat(totals[i]) / CGFloat(maximum)
            VStack(spacing: 5) {
              Text(totals[i] == 0 ? " " : String(totals[i])).font(.caption2).foregroundStyle(
                .secondary
              ).minimumScaleFactor(0.65).lineLimit(1)
              VStack(spacing: 0) {
                Spacer(minLength: 0)
                UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                  .fill(
                    totals[i] > 0
                      ? Self.amber.opacity(0.4 + Double(fraction) * 0.6) : .white.opacity(0.1)
                  )
                  .frame(height: totals[i] > 0 ? max(8, 100 * fraction) : 2)
              }.frame(height: 100)
              Text(months[i]).font(.caption2).padding(.vertical, 1.5).foregroundStyle(
                .secondary.opacity(0.75)
              ).lineLimit(1)
                .minimumScaleFactor(0.65)
            }.frame(maxWidth: .infinity).accessibilityElement(children: .ignore).accessibilityLabel(
              "\(months[i]), \(totals[i]) visits")
          }
        }.padding(.vertical, 4)
        Divider()
      }

    }
  }

  @ViewBuilder func michelin(interactive: Bool) -> some View {
    if !stats.awards.isEmpty {
      Self.panel("Michelin Index", "star.fill", Self.amber) {
        HStack(alignment: .bottom) {
          VStack(alignment: .leading) {
            Self.caption("Guide visits", color: Self.amber)
            Text(totalGuide.formatted()).font(.system(size: 56, weight: .semibold))
              .monospacedDigit().foregroundStyle(Self.amber)
          }
          Spacer()
          VStack(alignment: .trailing, spacing: 3) {
            if stats.stars > 0 {
              Text(stats.stars.formatted()).font(.title2.bold()).foregroundStyle(Self.amber)
              Self.caption("stars earned")
            }
            Text(stats.starredRestaurants.formatted()).font(.title3.bold())
            Self.caption("restaurants")
          }
        }.padding(16).background(
          LinearGradient(
            colors: [Self.amber.opacity(0.20), Self.amber.opacity(0.04), .clear],
            startPoint: .topLeading, endPoint: .bottomTrailing))
        VStack(spacing: 0) {
          ForEach(Self.awards, id: \.self) { name in
            if let places = stats.awards[name] {
              if interactive {
                JournalStatsAwardRow(
                  name: name, places: places, unique: stats.distinctAwards[name] ?? 0, year: year)
              } else {
                JournalStatsAwardRow.label(
                  name, places, stats.distinctAwards[name] ?? places.count, false, nil
                ).padding(.vertical, 8)
              }
              Divider()
            }
          }
        }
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
  var locations: some View {
    Self.panel("Your Dining World", "globe.americas.fill", .mint) {
      PalateWrapLayout(spacing: 8) {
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
      let cities = stats.topCities
      ForEach(cities) { item in
        VStack(spacing: 5) {
          LabeledContent(
            item.label.components(separatedBy: ", ").first ?? item.label,
            value: visitCount(item.count)
          ).font(.subheadline)
          ProgressView(value: Double(item.count), total: Double(max(1, cities.first?.count ?? 1)))
            .tint(.mint)
        }
      }
    }
  }
  var cuisines: some View {
    Self.panel("Favorite Cuisines", "fork.knife", .pink) {
      PalateWrapLayout(spacing: 8) {
        ForEach(JournalStats.ranking(stats.cuisines).prefix(5)) { tag($0) }
      }
    }
  }
  private func tag(_ item: JournalStats.Ranked) -> some View {
    Text("\(item.label)  \(item.count)").font(.subheadline.weight(.medium)).padding(.horizontal, 9)
      .padding(.vertical, 7).background(.pink.opacity(0.12), in: .capsule)
  }
  func visitCount(_ value: Int) -> String {
    "\(value.formatted()) \(value == 1 ? "visit" : "visits")"
  }
  var diningTimes: some View {
    let total = max(1, stats.meals.values.reduce(0, +))
    let colors: [Color] = [.orange, .yellow, .indigo, .purple]
    let icons = ["sunrise.fill", "sun.max.fill", "moon.fill", "moon.stars.fill"]
    return Self.panel("When You Dine", "clock.fill", .indigo) {
      GeometryReader { geometry in
        HStack(spacing: 0) {
          ForEach(Self.meals.indices, id: \.self) { i in
            colors[i].frame(
              width: geometry.size.width * CGFloat(stats.meals[Self.meals[i]] ?? 0) / CGFloat(total)
            )
          }
        }
      }.frame(height: 16).clipShape(.capsule)
      LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())]) {
        ForEach(Self.meals.indices, id: \.self) { i in
          let count = stats.meals[Self.meals[i]] ?? 0
          HStack {
            Image(systemName: icons[i]).foregroundStyle(colors[i])
            VStack(alignment: .leading) {
              Text(Self.meals[i].capitalized).font(.subheadline)
              Text(
                "\(Double(count)/Double(total),format:.percent.precision(.fractionLength(0))) (\(count))"
              ).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
          }.padding(8)
        }
      }
    }
  }
  var weekdays: some View {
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
        Text(
          Double(n) / Double(max(1, stats.count)), format: .percent.precision(.fractionLength(0))
        ).font(.title3.weight(.semibold))
      }
      .frame(width: 84, height: 84).foregroundStyle(color).background(
        color.opacity(0.15), in: .circle)
      Text(label).font(.subheadline.weight(.semibold))
      Text(visitCount(n)).font(.caption).foregroundStyle(.secondary)
    }.frame(maxWidth: .infinity)
  }
  var photography: some View {
    Self.panel("Your Food Photography", "camera.fill", .cyan) {
      HStack {
        summary("Total Photos", stats.photos.formatted(), .cyan)
        Divider()
        summary(
          "Avg Per Visit",
          (Double(stats.photos) / Double(max(1, stats.count))).formatted(
            .number.precision(.fractionLength(0...1))), .cyan)
      }
      if stats.maxPhotos > 0 {
        Label("Most Photographed", systemImage: "camera.fill").font(.caption).foregroundStyle(
          .secondary)
        LabeledContent(stats.mostPhotographed, value: "\(stats.maxPhotos) photos")
      }
    }
  }
  func summary(_ label: String, _ value: String, _ tint: Color) -> some View {
    VStack(spacing: 5) {
      Text(value).font(.title.bold().monospacedDigit()).foregroundStyle(tint)
      Self.caption(label)
    }.frame(maxWidth: .infinity)
  }
  var seasonal: some View {
    let seasons = stats.seasonTotals
    let maximum = max(1, seasons.map(\.count).max() ?? 0)
    let symbols = ["snowflake", "camera.macro", "sun.max.fill", "leaf.fill"]
    let colors: [Color] = [.cyan, .mint, Self.amber, .orange]
    func percent(_ count: Int) -> String {
      (Double(count) / Double(max(1, stats.count))).formatted(
        .percent.precision(.fractionLength(0)))
    }
    return Self.panel("Seasonal Rhythm", "leaf.fill", .orange) {
      Divider()
      if let peak = seasons.firstIndex(where: { $0.count == maximum }) {
        HStack {
          Text("Peak season").font(.footnote).foregroundStyle(.secondary)
          Spacer()
          Text("\(seasons[peak].label) · \(percent(maximum))")
            .font(.subheadline.weight(.semibold)).foregroundStyle(colors[peak])
        }
      }
      ForEach(seasons.indices, id: \.self) { index in
        let item = seasons[index]
        VStack(alignment: .leading, spacing: 8) {
          HStack(spacing: 8) {
            Image(systemName: symbols[index]).font(.system(size: 14))
              .frame(width: 32, height: 32).background(colors[index].opacity(0.20), in: .circle)
            Text(item.label).font(.subheadline.weight(.medium))
            Spacer()
            Text("\(percent(item.count)) · \(item.count.formatted())")
              .font(.footnote).foregroundStyle(colors[index])
          }
          GeometryReader { geometry in
            ZStack(alignment: .leading) {
              Capsule().fill(.secondary.opacity(0.18))
              Capsule().fill(colors[index]).frame(
                width: geometry.size.width * CGFloat(item.count) / CGFloat(maximum))
            }
          }.frame(height: 8)
        }
      }
      Divider()
    }
  }
  var deepDive: some View {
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

private struct JournalStatsAwardRow: View {
  @Environment(PalateStore.self) private var store
  let name: String, places: [String: Int], unique: Int, year: Int
  @State private var rows: [JournalPlace] = []
  @State private var error: String?
  @State private var expanded = false
  @ScaledMetric private var rowHeight: CGFloat = 58
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Button {
        withAnimation { expanded.toggle() }
      } label: {
        Self.label(name, places, unique, true, expanded)
      }.buttonStyle(.plain)
      if expanded {
        ScrollView {
          LazyVStack(spacing: 8) {
            ForEach(rows) { place in
              NavigationLink {
                JournalRestaurantView(id: place.id)
              } label: {
                HStack {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(place.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                    let secondary = [place.cuisine, place.location].filter {
                      !$0.isEmpty
                    }.joined(separator: " • ")
                    if !secondary.isEmpty {
                      Text(secondary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                  }
                  Spacer()
                  Text("\(place.visitCount) \(place.visitCount == 1 ? "visit" : "visits")").font(
                    .caption)
                }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(
                  .secondary.opacity(0.08), in: .rect(cornerRadius: 10))
              }.buttonStyle(.plain)
            }
          }
        }.frame(height: min(260, CGFloat(max(1, rows.count)) * rowHeight))
          .task(id: "\(name)/\(year)/\(store.revision)") {
            do {
              let (name, year) = (name, year)
              let results = try await store.database.read { db in
                try JournalStats.awardRestaurants(db, bucket: name, year: year == 0 ? nil : year)
              }
              try Task.checkCancellation()
              rows = results
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
          }

      }
    }.padding(.vertical, 8).modifier(JournalErrorModifier(message: $error))
  }
  static func label(
    _ name: String, _ places: [String: Int], _ unique: Int, _ interactive: Bool, _ expanded: Bool?
  )
    -> some View
  {
    let visits = places.values.reduce(0, +)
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
