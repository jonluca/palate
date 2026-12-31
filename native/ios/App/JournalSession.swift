import SwiftUI

@MainActor @Observable final class JournalSession {
  enum Phase: Equatable { case idle, opening, ready, failed(String) }

  let store = PalateStore()
  var active = false
  var presented = false
  var request: URL?
  private(set) var phase = Phase.idle
  @ObservationIgnored private(set) var initialPage: [JournalPlace]?

  init(url: URL?) { request = url }

  func prepare() async {
    guard phase != .ready, phase != .opening else { return }
    phase = .opening
    do {
      try await store.prepare()
      if UserDefaults.standard.bool(forKey: "hasCompletedInitialScan") {
        initialPage = try await store.database.read {
          try JournalRead.home($0, query: "", sort: .recent, stars: .all, offset: 0)
        }
      }
      phase = .ready
    } catch {
      phase = .failed(error.localizedDescription)
      PalateReporting.failure("journal.open")
    }
  }

  func consumeInitialPage() -> Bool {
    defer { initialPage = nil }
    return initialPage != nil
  }

  func journalController() -> UIViewController {
    let controller = JournalHostingController(
      rootView: PalateRootView()
        .environment(self).environment(store).environment(PhotoScanCoordinator())
        .preferredColorScheme(.dark).tint(Color(uiColor: .systemBlue)))
    controller.session = self
    return controller
  }
}
