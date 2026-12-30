import Foundation

public final class PhotoAssetThumbnailRequestToken: @unchecked Sendable {
  private let lock = NSLock()
  private var cancellationHandler: (@Sendable () -> Void)?

  init(cancellationHandler: @escaping @Sendable () -> Void) {
    self.cancellationHandler = cancellationHandler
  }

  public var isCancelled: Bool {
    lock.withLock { cancellationHandler == nil }
  }

  public func cancel() {
    let handler = lock.withLock {
      defer { cancellationHandler = nil }
      return cancellationHandler
    }
    handler?()
  }
}
