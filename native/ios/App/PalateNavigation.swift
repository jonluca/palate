import Observation

@MainActor @Observable
final class PalateNavigation {
  enum Tab: String { case restaurants, review, stats, settings }
  var tab: Tab = .restaurants
}
