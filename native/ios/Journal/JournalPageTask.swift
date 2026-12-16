import SwiftUI

/// Observe changes to the requested count without rebuilding the list until the new rows arrive.
struct JournalPageTask<Request: Equatable & Sendable>: ViewModifier {
  let request: () -> Request
  let load: (Request) async -> Void

  func body(content: Content) -> some View {
    let key = request()
    content.task(id: key) { await load(key) }
  }
}
