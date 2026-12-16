import Foundation

extension JournalStats {
  static func countLabel(_ value: Int, _ singular: String, _ plural: String) -> String {
    "\(value.formatted()) \(value == 1 ? singular : plural)"
  }

  static func visitCount(_ value: Int) -> String {
    countLabel(value, "visit", "visits")
  }

  func averagePerMonth(year: Int) -> String {
    guard let start else { return "—" }
    let calendar = Calendar(identifier: .gregorian)
    let end =
      year > 0 && year < calendar.component(.year, from: .now)
      ? calendar.date(from: .init(year: year, month: 12, day: 31)) ?? .now : .now
    let months =
      (calendar.component(.year, from: end) - calendar.component(.year, from: start)) * 12
      + calendar.component(.month, from: end) - calendar.component(.month, from: start) + 1
    return (Double(count) / Double(max(1, months))).formatted(
      .number.precision(.fractionLength(0...1)))
  }
  func fourthHighlight(year: Int) -> (label: String, value: String, icon: String) {
    if countries.count > 1 { return ("Countries", countries.count.formatted(), "globe") }
    if stars > 0 { return ("Michelin Stars", stars.formatted(), "star.fill") }
    if photos > 0 { return ("Photos", photos.formatted(), "camera.fill") }
    if !cuisines.isEmpty { return ("Cuisines", cuisines.count.formatted(), "fork.knife") }
    if streak > 1 { return ("Day Streak", streak.formatted(), "flame.fill") }
    return ("Per Month", averagePerMonth(year: year), "calendar")
  }
  var topCountries: ArraySlice<Ranked> {
    Self.ranking(countries).prefix(5)
  }

  var seasonTotals: [Ranked] {
    let calendar = Calendar(identifier: .gregorian)
    let names = ["Winter", "Spring", "Summer", "Fall"]
    var totals = [Int](repeating: 0, count: 4)
    for (date, n) in months {
      totals[(calendar.component(.month, from: date) % 12) / 3] += n
    }
    return zip(names, totals).map { Ranked(label: $0.0, count: $0.1) }
  }

  struct Insight {
    let label: String, value: String, detail: String, symbol: String
    init(_ label: String, _ value: String, _ detail: String, _ symbol: String) {
      self.label = label
      self.value = value
      self.detail = detail
      self.symbol = symbol
    }
  }

  func insightCards(year: Int) -> [Insight] {
    guard count > 0 else { return [] }
    func ratio(_ numerator: Int, _ denominator: Int, percent: Bool = false) -> String {
      let n = Double(numerator) / Double(max(1, denominator))
      if percent { return "\(Int((n * 100).rounded()))%" }
      // Preserve toFixed(1) on the actual binary ratio, including exact half and just-below-half values.
      let scaled = n * 10
      let lower = scaled.rounded(.down)
      let residual = (-scaled).addingProduct(n, 10)
      let rounded = scaled - lower == 0.5 ? lower + (residual < 0 ? 0 : 1) : scaled.rounded()
      return (rounded / 10).formatted(.number.precision(.fractionLength(0...1)))
    }
    let spots = uniqueRestaurants
    let returning = returningVisits
    let starred = ["1 Star", "2 Stars", "3 Stars"].reduce(0) {
      $0 + (awards[$1]?.values.reduce(0, +) ?? 0)
    }
    var cards = [Insight]()
    if spots > 0 {
      cards.append(
        .init(
          "Avg visits per spot", ratio(count, spots), Self.countLabel(spots, "restaurant", "restaurants"),
          "fork.knife"))
    }
    cards.append(
      .init(
        "Revisit rate", ratio(returning, count, percent: true),
        Self.visitCount(returning) + " to favorites",
        "arrow.triangle.2.circlepath"))
    if spots > 0 {
      cards.append(
        .init(
          "Discovery rate", ratio(spots, count, percent: true), Self.countLabel(spots, "new spot", "new spots"),
          "safari.fill")
      )
    }
    cards.append(
      .init(
        "Michelin Guide share", ratio(guideVisits, count, percent: true),
        Self.countLabel(guideVisits, "guide visit", "guide visits"), "star.fill"))
    if starred > 0 {
      cards.append(
        .init(
          "Avg star rating", ratio(stars, starred), Self.countLabel(starred, "starred visit", "starred visits"),
          "sparkles"))
    }
    cards.append(
      .init("Photos per visit", ratio(photos, count), Self.countLabel(photos, "photo", "photos"), "camera.fill")
    )
    if let top = favorite {
      cards.append(
        .init("Top spot share", ratio(top.count, count, percent: true), top.name, "heart.fill"))
    }
    let period = year > 0 ? " in \(year)" : ""
    if !months.isEmpty {
      cards.append(
        .init("Active months", months.count.formatted(), "months with dining" + period, "calendar"))
    }
    if !cities.isEmpty && spots > 0 {
      cards.append(
        .init(
          "Restaurants per city", ratio(spots, cities.count), Self.countLabel(cities.count, "city", "cities"),
          "building.2.fill"))
    }
    if !cards.count.isMultiple(of: 2) {
      cards.append(
        .init(
          "Visits per active month", ratio(count, months.count),
          Self.countLabel(months.count, "active month", "active months") + period, "calendar"))
    }
    return cards
  }
}
