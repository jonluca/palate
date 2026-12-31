public struct PhotoAssetThumbnailRetryPolicy: Sendable {
  private var retried = false

  public init() {}

  public mutating func consumeRetry(for error: PhotoAssetThumbnailError) -> Bool {
    guard !retried else { return false }
    switch error {
    case .requestCancelled, .imageUnavailable, .photoKitFailure:
      retried = true
      return true
    default: return false
    }
  }

  public mutating func reset() { retried = false }
}
