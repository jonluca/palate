public struct PhotoAssetThumbnailPreheatRuntimeMetrics: Encodable, Equatable, Sendable {
  public static let zero = Self()

  public internal(set) var updateCount = 0
  public internal(set) var startedKeyCount = 0
  public internal(set) var stoppedKeyCount = 0
  public internal(set) var retainedKeyCount = 0
  public internal(set) var fetchIdentifierCount = 0
  public internal(set) var cacheStartCallCount = 0
  public internal(set) var cacheStopCallCount = 0
  public internal(set) var cacheStopAllCount = 0
  public internal(set) var activeKeyCount = 0
  public internal(set) var pendingKeyCount = 0
}
