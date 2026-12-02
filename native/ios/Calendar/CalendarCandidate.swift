import Foundation

struct CalendarCandidate: Identifiable, Sendable {
  struct Restaurant: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let location: String
    let address: String
    let award, cuisine: String
  }
  let event: CalendarMatchingEvent
  let restaurants: [Restaurant]
  var id: String { event.id }
}
