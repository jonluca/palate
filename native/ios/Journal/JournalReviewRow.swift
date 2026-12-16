import Foundation

/// Prepared alongside the page so scrolling, selection and swipe updates do not
/// repeat calendar matching, distance sorting or title cleanup on the main actor.
final class JournalReviewRow: Identifiable, Sendable {
  let visit: JournalVisit
  let guide: [JournalPlace]
  let exact: JournalPlace?
  let event: String
  let options: JournalNearby.Options
  var id: String { visit.id }
  var preview: [String] { visit.preview }

  func choice(in options: JournalNearby.Options, selectedID: String?) -> JournalPlace? {
    if let exact { return exact }
    if let selectedID, let selected = options.places.first(where: { $0.id == selectedID }) {
      return selected
    }
    if let savedID = visit.restaurantID { return options.places.first { $0.id == savedID } }
    return options.recommended ?? options.places.first
  }

  @concurrent func includingNearby(_ places: [JournalPlace]) async -> JournalNearby.Options {
    JournalNearby.options(guide: guide, maps: places, visit: visit)
  }

  init(visit: JournalVisit, guide: [JournalPlace], exact: JournalPlace?) {
    self.visit = visit
    self.guide = guide
    self.exact = exact
    event = visit.event.map { PreparedReviewName.event($0).display } ?? ""
    options =
      exact == nil
      ? JournalNearby.options(guide: guide, maps: [], visit: visit)
      : JournalNearby.Options(places: [], recommended: nil)
  }
}
