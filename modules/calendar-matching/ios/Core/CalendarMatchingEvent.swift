struct CalendarMatchingEvent: Equatable, Sendable {
  let id: String
  var title: String
  let notes: String?
  let location: String?
  let startDateMs: Double
  let endDateMs: Double
  let isAllDay: Bool
  let calendarTitle: String?
}
