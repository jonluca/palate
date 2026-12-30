enum CalendarLibraryFetchStrategy: Equatable, Sendable {
  case production
  case reference(windowDays: Int)
}
