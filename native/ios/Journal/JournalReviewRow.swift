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
