import SwiftUI

@MainActor @Observable final class JournalSession {
  enum Phase: Equatable { case idle, opening, ready, failed(String) }

  let store: PalateStore
  let photos: PhotoScanCoordinator
  var active = false
  var presented = false
  var request: URL?
  private(set) var phase = Phase.idle
  @ObservationIgnored private(set) var initialPage: [JournalPlace]?

  init(url: URL?, store: PalateStore, photos: PhotoScanCoordinator) {
    request = url
    self.store = store
    self.photos = photos
  }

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
        .environment(self).environment(store).environment(photos)
        .preferredColorScheme(.dark).tint(Color(uiColor: .systemBlue)))
    controller.session = self
    return controller
  }
}
