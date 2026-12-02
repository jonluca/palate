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
    if stars > 0 { return ("Michelin stars", stars.formatted(), "star.fill") }
    if photos > 0 { return ("Photos", photos.formatted(), "camera.fill") }
    if !cuisines.isEmpty { return ("Cuisines", min(cuisines.count, 5).formatted(), "fork.knife") }
    if streak > 1 { return ("Day streak", streak.formatted(), "flame.fill") }
    return ("Per month", averagePerMonth(year: year), "calendar")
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

  var insights: [String] {
    guard count > 0 else { return [] }
    func ratio(_ a: Int, _ b: Int, _ percent: Bool = false) -> String {
      let n = Double(a) / Double(max(1, b))
      return percent
        ? n.formatted(.percent.precision(.fractionLength(0)))
        : n.formatted(.number.precision(.fractionLength(1)))
    }
    let returning = restaurants.values.reduce(0) { $0 + ($1.count > 1 ? $1.count : 0) }
    let guideVisits = awards.values.reduce(0) { $0 + $1.values.reduce(0, +) }
    let starred = ["1 Star", "2 Stars", "3 Stars"].reduce(0) {
      $0 + (awards[$1]?.values.reduce(0, +) ?? 0)
    }
    var values = [
      "Revisit rate · " + ratio(returning, count, true),
      "Michelin Guide share · " + ratio(guideVisits, count, true),
      "Photos per visit · " + ratio(photos, count),
    ]
    if !restaurants.isEmpty {
      values.append("Average visits per spot · " + ratio(count, restaurants.count))
      values.append("Discovery rate · " + ratio(restaurants.count, count, true))
    }
    if starred > 0 { values.append("Average star rating · " + ratio(stars, starred)) }
    if let top = restaurants.values.max(by: { $0.count < $1.count }) {
      values.append("Top spot share · " + ratio(top.count, count, true))
    }
    if !months.isEmpty {
      values.append("Active months · \(months.count)")
      values.append("Visits per active month · " + ratio(count, months.count))
    }
    if !cities.isEmpty {
      values.append("Restaurants per city · " + ratio(restaurants.count, cities.count))
    }
    return values
  }
}
