import Foundation

// Only cache immutable, input-derived normalizations. A renamed restaurant or edited event
// gets a different key, while new generations can reuse the expensive affix/Unicode work.
final class PreparedReviewName: Sendable {
  let display, stripped, exact, fuzzy: String
  private init(_ value: String) {
    display = value
    stripped = CalendarTitleCleaner.stripComparisonAffixes(value)
    fuzzy = CalendarNameNormalizer.normalize(value)
    exact = value == stripped ? fuzzy : CalendarNameNormalizer.normalize(stripped)
  }

  private final class Cache: @unchecked Sendable {
    // NSCache synchronizes access and can discard these entries under memory pressure.
    let events = NSCache<NSString, PreparedReviewName>()
    let restaurants = NSCache<NSString, PreparedReviewName>()
    init() {
      events.countLimit = 1024
      restaurants.countLimit = 2048
      events.totalCostLimit = 512 * 1024
      restaurants.totalCostLimit = 512 * 1024
    }
  }
  private static let cache = Cache()

  static func restaurant(_ name: String) -> PreparedReviewName {
    let key = name as NSString
    if let value = cache.restaurants.object(forKey: key) { return value }
    let value = PreparedReviewName(name)
    cache.restaurants.setObject(value, forKey: key, cost: name.utf8.count + value.cost)
    return value
  }
  static func event(_ title: String) -> PreparedReviewName {
    let key = title as NSString
    if let value = cache.events.object(forKey: key) { return value }
    let value = restaurant(CalendarTitleCleaner.cleanEventTitle(title))
    cache.events.setObject(value, forKey: key, cost: title.utf8.count + value.cost)
    return value
  }
  private var cost: Int {
    display.utf8.count + stripped.utf8.count + exact.utf8.count + fuzzy.utf8.count
  }
}
