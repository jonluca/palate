import Foundation
@preconcurrency import Photos

final class InitialImageBaselineRequestToken: @unchecked Sendable {
  private let lock = NSLock()
  private let imageManager: PHImageManager
  private var requestID: PHImageRequestID?
  private var cancelled = false

  init(imageManager: PHImageManager) {
    self.imageManager = imageManager
  }

  var isCancelled: Bool { lock.withLock { cancelled } }

  func assign(_ id: PHImageRequestID) {
    let cancel = lock.withLock {
      if !cancelled { requestID = id }
      return cancelled
    }
    if cancel { imageManager.cancelImageRequest(id) }
  }

  func cancel() {
    let id = lock.withLock {
      cancelled = true
      defer { requestID = nil }
      return requestID
    }
    if let id { imageManager.cancelImageRequest(id) }
  }
}
