import Foundation

/// The same offline CC0 tz-lookup 6.1.25 quadtree used by the existing journal.
enum JournalTimeZone {
  private static let index: (nodes: Data, zones: [String])? = {
    guard let url = Bundle.main.url(forResource: "DiningTimeZones", withExtension: "tzmap"),
      let data = try? Data(contentsOf: url, options: .mappedIfSafe),
      let split = data.firstIndex(of: 10)
    else { return nil }
    let zones = String(decoding: data[data.startIndex..<split], as: UTF8.self).split(separator: "|")
      .map(String.init)
    return (Data(data[(split + 1)...]), zones)
  }()

  static func find(latitude: Double, longitude: Double) -> TimeZone? {
    identifier(latitude: latitude, longitude: longitude).flatMap(TimeZone.init(identifier:))
  }

  static func identifier(latitude: Double, longitude: Double) -> String? {
    guard (-90...90).contains(latitude), (-180...180).contains(longitude), let index else {
      return nil
    }
    if latitude == 90 { return "GMT" }
    var x = (180 + longitude) * 48 / 360.0.nextUp
    var y = (90 - latitude) * 24 / 180.0.nextUp
    var offset = Int(y) * 96 + Int(x) * 2
    var parent = -1
    while offset >= 0 && offset + 1 < index.nodes.count {
      let child = Int(index.nodes[offset]) * 56 + Int(index.nodes[offset + 1]) - 1995
      let zone = child + index.zones.count - 3136
      if zone >= 0 {
        return zone < index.zones.count ? index.zones[zone] : nil
      }
      parent += child + 1
      x = (x - x.rounded(.down)) * 2
      y = (y - y.rounded(.down)) * 2
      offset = 2304 + parent * 8 + Int(y) * 4 + Int(x) * 2
    }
    return nil
  }

  static func calendar(latitude: Double, longitude: Double) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = find(latitude: latitude, longitude: longitude) ?? .current
    return calendar
  }

  // A date entered after a trip must still be the same day at the restaurant.
  static func visitDate(
    daysAgo: Int?, input: String, calendar: Calendar, now: Date = .now, deviceZone: TimeZone = .current
  ) -> Date? {
    if let daysAgo { return calendar.date(byAdding: .day, value: -daysAgo, to: now) }
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    let format: String
    if value.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}/) != nil {
      format = "yyyy-MM-dd"
    } else if value.wholeMatch(of: /[0-9]{1,2}\/[0-9]{1,2}\/[0-9]{4}/) != nil {
      format = "M/d/yyyy"
    } else {
      return nil
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = calendar
    formatter.timeZone = calendar.timeZone
    formatter.dateFormat = format
    formatter.isLenient = false
    guard let day = formatter.date(from: value), day <= now else { return nil }
    // Keep the existing device-midnight timestamp when it also falls
    // on the requested day at the venue, otherwise use the venue's midnight.
    var device = calendar
    device.timeZone = deviceZone
    let parts = calendar.dateComponents([.year, .month, .day], from: day)
    if let local = device.date(from: parts), local <= now, calendar.isDate(local, inSameDayAs: day) {
      return local
    }
    return day
  }

  static func date(_ visit: JournalVisit, long: Bool = false, range: Bool = false) -> String {
    var day = Date.FormatStyle(
      date: long ? .complete : .abbreviated, time: visit.allDay ? .omitted : .shortened)
    var hour = Date.FormatStyle(date: .omitted, time: .shortened)
    if let zone = visit.timeZone {
      day.timeZone = zone
      hour.timeZone = zone
    }
    let label = visit.start.formatted(day)
    return range && !visit.allDay && visit.end != visit.start
      ? "\(label) – \(visit.end.formatted(hour))" : label
  }
}
