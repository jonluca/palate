struct CalendarVisitMatch: Equatable, Sendable {
  let visitId: String
  let event: CalendarMatchingEvent
  let suggestedRestaurantId: String?
}
