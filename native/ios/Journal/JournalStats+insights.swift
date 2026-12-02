import Foundation

extension JournalStats {
  func averagePerMonth(year: Int) -> String {
    guard let start else { return "—" }
    let calendar = Calendar.current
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
    if !cuisines.isEmpty { return ("Cuisines", min(cuisines.count, 5).formatted(), "fork.knife") }
    if streak > 1 { return ("Day Streak", streak.formatted(), "flame.fill") }
    return ("Per Month", averagePerMonth(year: year), "calendar")
  }
  var topCountries: ArraySlice<Ranked> {
    var totals = [String: Int]()
    for city in Self.ranking(cities).prefix(10) {
      let fields = city.label.components(separatedBy: ", ")
      if fields.count > 1, let country = fields.last { totals[country, default: 0] += city.count }
    }
    return Self.ranking(totals).prefix(5)
  }

  var seasonTotals: [Ranked] {
    let names = ["Winter", "Spring", "Summer", "Fall"]
    var totals = [Int](repeating: 0, count: 4)
    for (date, n) in months {
      totals[(Calendar.current.component(.month, from: date) % 12) / 3] += n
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
      return percent
        ? n.formatted(.percent.precision(.fractionLength(0)))
        : n.formatted(.number.precision(.fractionLength(0...1)))
    }
    let spots = restaurants.count
    let returning = restaurants.values.reduce(0) { $0 + ($1.count > 1 ? $1.count : 0) }
    let starred = ["1 Star", "2 Stars", "3 Stars"].reduce(0) {
      $0 + (awards[$1]?.values.reduce(0, +) ?? 0)
    }
    var cards = [Insight]()
    if spots > 0 {
      cards.append(
        .init("Avg visits per spot", ratio(count, spots), "\(spots) restaurants", "fork.knife"))
    }
    cards.append(
      .init(
        "Revisit rate", ratio(returning, count, percent: true), "\(returning) visits to favorites",
        "arrow.triangle.2.circlepath"))
    if spots > 0 {
      cards.append(
        .init(
          "Discovery rate", ratio(spots, count, percent: true), "\(spots) new spots", "safari.fill")
      )
    }
    cards.append(
      .init(
        "Michelin Guide share", ratio(guideVisits, count, percent: true),
        "\(guideVisits) guide visits", "star.fill"))
    if starred > 0 {
      cards.append(
        .init("Avg star rating", ratio(stars, starred), "\(starred) starred visits", "sparkles"))
    }
    cards.append(.init("Photos per visit", ratio(photos, count), "\(photos) photos", "camera.fill"))
    if let top = restaurants.values.sorted(by: {
      $0.count == $1.count ? $0.id < $1.id : $0.count > $1.count
    }).first, top.count > 1 {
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
          "Restaurants per city", ratio(spots, cities.count), "\(cities.count) cities",
          "building.2.fill"))
    }
    if !cards.count.isMultiple(of: 2) {
      cards.append(
        .init(
          "Visits per active month", ratio(count, months.count),
          "\(months.count) active months" + period, "calendar"))
    }
    return cards
  }
}
