import Foundation

internal enum CalendarRestaurantNameMatcher {
  private static let insignificantWords: Set<String> = [
    "the", "restaurant", "cafe", "café", "bar", "bistro", "kitchen", "grill", "house",
    "room", "place", "a", "an", "and", "&", "eatery", "dining", "tavern", "pub", "inn",
    "lounge", "spot", "joint", "diner", "at", "of", "in", "on", "for",
  ]

  internal static func isExactMatch(calendarTitle: String, restaurantName: String) -> Bool {
    guard !calendarTitle.isEmpty, !restaurantName.isEmpty else {
      return false
    }

    let cleanedCalendar = CalendarTitleCleaner.stripComparisonAffixes(
      CalendarTitleCleaner.cleanEventTitle(calendarTitle)
    )
    let cleanedRestaurant = CalendarTitleCleaner.stripComparisonAffixes(restaurantName)
    let normalizedCalendar = CalendarNameNormalizer.normalize(cleanedCalendar)
    let normalizedRestaurant = CalendarNameNormalizer.normalize(cleanedRestaurant)

    return isExactMatch(
      normalizedCalendar: normalizedCalendar,
      cleanedRestaurant: cleanedRestaurant,
      normalizedRestaurant: normalizedRestaurant
    )
  }

  internal static func isExactMatch(
    normalizedCalendar: String,
    cleanedRestaurant: String,
    normalizedRestaurant: String
  ) -> Bool {

    guard normalizedCalendar.utf16.count >= 3, normalizedRestaurant.utf16.count >= 3 else {
      return false
    }
    if normalizedCalendar == normalizedRestaurant {
      return true
    }

    return cleanedRestaurant.utf16.count >= 8
      && normalizedCalendar.split(separator: " ").contains { $0 == normalizedRestaurant }
  }

  internal static func isFuzzyMatch(
    _ first: String,
    _ second: String,
    threshold: Int = 3
  ) -> Bool {
    let normalizedFirst = CalendarNameNormalizer.normalize(first)
    let normalizedSecond = CalendarNameNormalizer.normalize(second)

    return isFuzzyMatch(
      normalizedFirst: normalizedFirst,
      normalizedSecond: normalizedSecond,
      threshold: threshold
    )
  }

  internal static func isFuzzyMatch(
    normalizedFirst: String,
    normalizedSecond: String,
    threshold: Int = 3
  ) -> Bool {

    guard normalizedFirst.utf16.count >= threshold, normalizedSecond.utf16.count >= threshold else {
      return false
    }
    if normalizedFirst == normalizedSecond || normalizedFirst.contains(normalizedSecond)
      || normalizedSecond.contains(normalizedFirst)
    {
      return true
    }

    return containsSignificantWords(of: normalizedFirst, in: normalizedSecond)
      || containsSignificantWords(of: normalizedSecond, in: normalizedFirst)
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
