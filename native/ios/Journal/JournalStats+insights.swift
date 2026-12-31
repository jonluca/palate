import Foundation

extension JournalStats {
  static func countLabel(_ value: Int, _ singular: String, _ plural: String) -> String {
    "\(value.formatted()) \(value == 1 ? singular : plural)"
  }

  static func visitCount(_ value: Int) -> String { countLabel(value, "visit", "visits") }

  private func averagePerMonth(year: Int?) -> String {
    guard let start else { return "—" }
    let calendar = Calendar(identifier: .gregorian)
    func month(_ date: Date) -> Int {
      calendar.component(.year, from: date) * 12 + calendar.component(.month, from: date)
    }
    let end = min(month(.now), year.map { $0 * 12 + 12 } ?? .max)
    return (Double(count) / Double(max(1, end - month(start) + 1)))
      .formatted(.number.precision(.fractionLength(0...1)))
  }

  typealias Highlight = (label: String, value: String, icon: String)

  func fourthHighlight(year: Int?) -> Highlight {
    if countries.count > 1 { return ("Countries", countries.count.formatted(), "globe") }
    if stars > 0 { return ("Michelin Stars", stars.formatted(), "star.fill") }
    if photos > 0 { return ("Photos", photos.formatted(), "camera.fill") }
    if !cuisines.isEmpty { return ("Cuisines", cuisines.count.formatted(), "fork.knife") }
    if streak > 1 { return ("Day Streak", streak.formatted(), "flame.fill") }
    return ("Per Month", averagePerMonth(year: year), "calendar")
  }

  struct Insight {
    let label, value, detail, symbol: String
  }

  func insightCards(year: Int?) -> [Insight] {
    guard count > 0 else { return [] }
    var cards = [Insight]()
    func add(_ label: String, _ value: String, _ detail: String, _ symbol: String) {
      cards.append(Insight(label: label, value: value, detail: detail, symbol: symbol))
    }
    func percent(_ n: Int, _ total: Int) -> String {
      "\(Int((Double(n) / Double(total) * 100).rounded()))%"
    }
    func ratio(_ numerator: Int, _ denominator: Int) -> String {
      // Preserve toFixed(1), including binary values just below a half.
      let n = Double(numerator) / Double(max(1, denominator))
      let scaled = n * 10
      let lower = scaled.rounded(.down)
      let residual = (-scaled).addingProduct(n, 10)
      let rounded = scaled - lower == 0.5 ? lower + (residual < 0 ? 0 : 1) : scaled.rounded()
      return (rounded / 10).formatted(.number.precision(.fractionLength(0...1)))
    }
    let spots = uniqueRestaurants
    if spots > 0 {
      add("Avg visits per spot", ratio(visitsWithRestaurant, spots),
          Self.countLabel(spots, "restaurant", "restaurants"), "fork.knife")
      add("Revisit rate", percent(returningVisits, visitsWithRestaurant),
          Self.visitCount(returningVisits) + " to favorites", "arrow.triangle.2.circlepath")
      add("Discovery rate", percent(spots, visitsWithRestaurant),
          Self.countLabel(spots, "new spot", "new spots"), "safari.fill")
    }
    add("Michelin Guide share", percent(guideVisits, count),
        Self.countLabel(guideVisits, "guide visit", "guide visits"), "star.fill")
    if starredVisits > 0 {
      add("Avg star rating", ratio(stars, starredVisits),
          Self.countLabel(starredVisits, "starred visit", "starred visits"), "sparkles")
    }
    add("Photos per visit", ratio(photos, count), Self.countLabel(photos, "photo", "photos"), "camera.fill")
    if let top = favorite { add("Top spot share", percent(top.count, count), top.name, "heart.fill") }
    let period = year.map { " in \($0)" } ?? ""
    if !months.isEmpty {
      add("Active months", months.count.formatted(), "months with dining" + period, "calendar")
    }
    if !cities.isEmpty {
      add("Restaurants per city", ratio(restaurantsWithCity, cities.count),
          Self.countLabel(cities.count, "city", "cities"), "building.2.fill")
    }
    if !cards.count.isMultiple(of: 2) {
      add("Visits per active month", ratio(count, months.count),
          Self.countLabel(months.count, "active month", "active months") + period, "calendar")
    }
    return cards
  }
}
