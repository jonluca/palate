import Foundation

extension JournalStats {
  // Use the same coordinates as JournalVisit. A trip can cross midnight or New Year
  // at a different instant from the device, or even visit local dates out of order.
  struct VisitCalendar {
    private var calendar = Calendar(identifier: .gregorian)
    private var latitude = Double.nan
    private var longitude = Double.nan

    mutating func components(_ row: SQLRow) -> DateComponents {
      let lat = row.double("centerLat") ?? 0
      let lon = row.double("centerLon") ?? 0
      if lat != latitude || lon != longitude {
        calendar = JournalTimeZone.calendar(latitude: lat, longitude: lon)
        latitude = lat
        longitude = lon
      }
      let date = Date(timeIntervalSince1970: (row.double("startTime") ?? 0) / 1_000)
      return calendar.dateComponents([.year, .month, .day, .hour], from: date)
    }
  }

  // Keep the indexed timestamp range broad enough for every time zone. The exact
  // year is checked with the visit's calendar, including in the boundary windows.
  static func periodFilter(_ year: Int?) -> (String, [SQLValue]) {
    var utc = Calendar(identifier: .gregorian)
    utc.timeZone = .gmt
    guard let year, let start = utc.date(from: DateComponents(year: year, month: 1, day: 1)),
      let end = utc.date(byAdding: .year, value: 1, to: start)
    else { return ("", []) }
    return (
      "AND v.startTime >= ? AND v.startTime < ?",
      [
        .real((start.timeIntervalSince1970 - 86_400) * 1_000),
        .real((end.timeIntervalSince1970 + 86_400) * 1_000),
      ]
    )
  }

  // Only needed after a journal change while a single year is selected.
  static func availableYears(_ db: SQLiteConnection) throws -> [Int] {
    var years = Set<Int>()
    var calendar = VisitCalendar()
    try db.forEach("SELECT startTime,centerLat,centerLon FROM visits WHERE status='confirmed'") {
      row in
      try Task.checkCancellation()
      if let year = calendar.components(row).year { years.insert(year) }
    }
    return years.sorted(by: >)
  }

  mutating func recordHour(_ hour: Int) {
    hours[hour, default: 0] += 1
    let meal: String
    switch hour {
    case 6...10: meal = "Breakfast"
    case 11...16: meal = "Lunch"
    case 17...20: meal = "Dinner"
    default: meal = "Late night"
    }
    meals[meal, default: 0] += 1
  }

  mutating func summarizeDays(_ visits: [DateComponents: Int]) {
    // Reconstruct the civil dates in one calendar for display and streak arithmetic.
    let calendar = Calendar(identifier: .gregorian)
    var dates = [Date]()
    for (parts, count) in visits {
      guard let day = calendar.date(from: parts) else { continue }
      dates.append(day)
      let weekday = calendar.component(.weekday, from: day)
      days[weekday, default: 0] += count
      if weekday == 1 || weekday == 7 { weekends += count }
      if let month = calendar.dateInterval(of: .month, for: day)?.start {
        months[month, default: 0] += count
      }
    }
    dates.sort()
    start = dates.first
    var first = 0
    for (index, day) in dates.enumerated() {
      if index > 0 && calendar.dateComponents([.day], from: dates[index - 1], to: day).day != 1 {
        first = index
      }
      let length = index - first + 1
      if length > streak {
        streak = length
        streakStart = dates[first]
        streakEnd = day
      }
    }
  }
}
