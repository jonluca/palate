import Foundation
import Observation

@MainActor @Observable
final class PalateNavigation {
  enum Tab: String { case restaurants, review, stats, settings }
  enum Route: Hashable {
    case visit(String, photo: Int?), restaurant(String), provider(ReservationProvider)
    case visits, map, calendar, scan, imports, advanced, quickActions
  }

  private static let pages: [String: Route] = [
    "visits": .visits, "restaurants-map": .map, "calendar-import": .calendar,
    "rescan": .scan, "scan": .scan, "settings-imports": .imports,
    "settings-advanced": .advanced, "quick-actions": .quickActions,
    "resy-import": .provider(.resy), "opentable-import": .provider(.openTable), "tock-import": .provider(.tock),
  ]

  var tab: Tab = .restaurants
  var path: [Route] = []

  func open(_ url: URL) {
    guard let scheme = url.scheme?.lowercased(),
      ["palate", "com.jonluca.photo-restaurant-matcher"].contains(scheme)
    else { return }
    let parts = [url.host ?? ""].filter { !$0.isEmpty } + url.pathComponents.filter { $0 != "/" }
    let route = parts.joined(separator: "/")
    if let target = Tab(rawValue: route) {
      tab = target
      return
    }

    let id = parts.dropFirst().joined(separator: "/")
    switch parts.first {
    case nil: path = []
    case "visit" where !id.isEmpty:
      let photo = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "photo" }?.value.flatMap(Int.init)
      path = [.visit(id, photo: photo)]
    case "restaurant" where !id.isEmpty: path = [.restaurant(id)]
    default:
      guard let page = Self.pages[route] else { return }
      path = [page]
    }
    tab = .restaurants
  }
}
