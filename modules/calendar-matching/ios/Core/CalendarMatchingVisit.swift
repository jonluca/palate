struct CalendarMatchingVisit: Equatable, Sendable {
  let id: String
  let startTimeMs: Double
  let endTimeMs: Double
  var suggestedRestaurants: [CalendarMatchingRestaurant] = []
}
