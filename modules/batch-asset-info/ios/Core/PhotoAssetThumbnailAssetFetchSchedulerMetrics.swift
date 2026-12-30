public struct PhotoAssetThumbnailAssetFetchSchedulerMetrics: Equatable, Sendable {
  public static let zero = Self()

  public internal(set) var supersededPreheatBatchCount = 0
  public internal(set) var supersededPreheatIdentifierCount = 0
  public internal(set) var visiblePromotionIdentifierCount = 0
  public internal(set) var removedQueuedVisibleIdentifierCount = 0
  public internal(set) var invalidatedInFlightBatchCount = 0
  public internal(set) var invalidatedInFlightIdentifierCount = 0
  public internal(set) var maximumQueuedPreheatIdentifierCount = 0
  public internal(set) var maximumQueuedVisibleIdentifierCount = 0
  public internal(set) var preheatBatchCount = 0
  public internal(set) var preheatBatchIdentifierCount = 0
  public internal(set) var visibleBatchCount = 0
  public internal(set) var visibleBatchIdentifierCount = 0
  public internal(set) var activeBatchPriority: PhotoAssetThumbnailAssetFetchPriority?
  public internal(set) var queuedPreheatIdentifierCount = 0
  public internal(set) var queuedVisibleIdentifierCount = 0

  /// True only after the serialized physical fetch worker and both demand queues are empty.
  public var isQuiescent: Bool {
    activeBatchPriority == nil && queuedPreheatIdentifierCount == 0
      && queuedVisibleIdentifierCount == 0
  }
}
