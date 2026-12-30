// Immutable normalizations shared by calendar matching and journal review.
final class CalendarMatchName: Sendable {
  let display, stripped, exact, fuzzy: String

  init(_ value: String) {
    display = value
    stripped = CalendarTitleCleaner.stripComparisonAffixes(value)
    fuzzy = CalendarNameNormalizer.normalize(value)
    exact = value.utf8.elementsEqual(stripped.utf8) ? fuzzy : CalendarNameNormalizer.normalize(stripped)
  }

  convenience init(eventTitle: String) {
    self.init(CalendarTitleCleaner.cleanEventTitle(eventTitle))
  }

  func matchesExactly(_ restaurant: CalendarMatchName) -> Bool {
    CalendarRestaurantNameMatcher.isExactMatch(
      normalizedCalendar: exact, cleanedRestaurant: restaurant.stripped,
      normalizedRestaurant: restaurant.exact)
  }

  func matchesFuzzily(_ restaurant: CalendarMatchName) -> Bool {
    CalendarRestaurantNameMatcher.isFuzzyMatch(normalizedFirst: fuzzy, normalizedSecond: restaurant.fuzzy)
  }
}
