import SwiftUI

@MainActor @Observable final class JournalSession {
  struct OpenRequest: Equatable {
    let id = UUID()
    let url: URL
  }

  let store = PalateStore()
  var active = false
  var request: OpenRequest?
  var presented = false
  @ObservationIgnored private(set) var initialPage: [JournalPlace]?
  private(set) var error: String?
  private(set) var ready = false
  @ObservationIgnored private var preparing = false

  init(url: URL?) {
    if let url { receive(url) }
  }

  func receive(_ url: URL) { request = OpenRequest(url: url) }

  func prepare() async {
    guard !ready, !preparing else { return }
    preparing = true
    defer { preparing = false }
    do {
      try await store.prepare()
      if UserDefaults.standard.bool(forKey: "hasCompletedInitialScan") {
        initialPage = try await store.database.read {
          try JournalRead.home($0, query: "", sort: "Recent", stars: "All", offset: 0)
        }
      }
      error = nil
      ready = true
    } catch {
      self.error = error.localizedDescription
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
