import Foundation

/// Prepared alongside the page so scrolling, selection and swipe updates do not
/// repeat calendar matching, distance sorting or title cleanup on the main actor.
final class JournalReviewRow: Identifiable, Sendable {
  enum Decision: Sendable {
    case skip, confirm(JournalPlace)

    var status: JournalVisit.Status {
      switch self {
      case .skip: .rejected
      case .confirm: .confirmed
      }
    }

    var message: String {
      switch self {
      case .skip: "Visit skipped"
      case .confirm(let place): "Confirmed \(place.name)"
      }
    }

    // Read the stamp in the same transaction so Undo never overwrites a later edit.
    func save(_ db: SQLiteConnection, visit: JournalVisit) throws -> Int? {
      switch self {
      case .skip: try JournalWrite.reject(db, id: visit.id)
      case .confirm(let place):
        try JournalWrite.confirm(db, visitID: visit.id, date: visit.start, place: place)
      }
      return try db.first("SELECT updatedAt FROM visits WHERE id=?", [.text(visit.id)])?.int("updatedAt")
    }
  }

  let visit: JournalVisit
  let guide: [JournalPlace]
  let exact: JournalPlace?
  let options: JournalNearby.Options
  var id: String { visit.id }
  var preview: [String] { visit.preview }

  func choice(in options: JournalNearby.Options, selectedID: String?) -> JournalPlace? {
    if let exact { return exact }
    if let selected = options.places.first(where: { $0.id == selectedID }) { return selected }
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
    options =
      exact == nil
      ? JournalNearby.options(guide: guide, maps: [], visit: visit)
      : JournalNearby.Options(places: [], recommended: nil)
  }
}
