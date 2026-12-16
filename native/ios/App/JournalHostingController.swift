import SwiftUI

/// A perpetual animation in the opening view can keep a Core Animation
/// transaction pending. Start foreground work once the journal itself appears.
final class JournalHostingController<Content: View>: UIHostingController<Content> {
  weak var session: JournalSession?

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard let session, !session.presented else { return }
    session.presented = true
    PalateReporting.startAnalytics()
  }
}
