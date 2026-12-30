import Foundation

/// Accessed only on the classification session's state queue, including the deadline callback.
final class PhotoAssetClassificationImageRequestDeadline: @unchecked Sendable {
  static let timeout: DispatchTimeInterval = .seconds(30)

  private var workItem: DispatchWorkItem?
  private let onTimeout: () -> Void

  init(
    schedule: (DispatchTimeInterval, DispatchWorkItem) -> Void,
    onTimeout: @escaping () -> Void
  ) {
    self.onTimeout = onTimeout
    let item = DispatchWorkItem { [weak self] in
      guard let self, finish() else {
        return
      }
      self.onTimeout()
    }
    workItem = item
    schedule(Self.timeout, item)
  }

  deinit {
    workItem?.cancel()
  }

  /// A degraded preview is not a completed high-quality image request.
  func receive(_ result: PhotoAssetImageResult) -> Bool {
    result.isTerminal && finish()
  }

  func cancel() {
    _ = finish()
  }

  private func finish() -> Bool {
    guard let workItem else { return false }
    workItem.cancel()
    self.workItem = nil
    return true
  }
}
