import Foundation

enum CalendarRestaurantNameMatcher {
  private static let insignificantWords: Set<String> = [
    "the", "restaurant", "cafe", "café", "bar", "bistro", "kitchen", "grill", "house",
    "room", "place", "a", "an", "and", "&", "eatery", "dining", "tavern", "pub", "inn",
    "lounge", "spot", "joint", "diner", "at", "of", "in", "on", "for",
  ]

  static func isExactMatch(calendarTitle: String, restaurantName: String) -> Bool {
    CalendarMatchName(eventTitle: calendarTitle).matchesExactly(CalendarMatchName(restaurantName))
  }

  static func isFuzzyMatch(_ first: String, _ second: String) -> Bool {
    isFuzzyMatch(
      normalizedFirst: CalendarNameNormalizer.normalize(first),
      normalizedSecond: CalendarNameNormalizer.normalize(second))
  }

  static func isFuzzyMatch(normalizedFirst first: String, normalizedSecond second: String) -> Bool {
    guard first.utf16.count >= 3, second.utf16.count >= 3 else { return false }
    return first.contains(second) || second.contains(first)
      || containsSignificantWords(of: first, in: second)
      || containsSignificantWords(of: second, in: first)
  }

  private static func containsSignificantWords(of name: String, in other: String) -> Bool {
    var count = 0
    for word in name.split(separator: " ") where word.utf16.count > 1 {
      guard !insignificantWords.contains(String(word)) else { continue }
      count += 1
      guard count <= 2, other.contains(word) else { return false }
    }
    return count > 0
  }
}
