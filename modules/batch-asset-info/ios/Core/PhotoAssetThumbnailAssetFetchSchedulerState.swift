/// One physical PhotoKit fetch at a time. Visible requests take precedence over the
/// current preheat window. Both can share an identifier already in flight.
struct PhotoAssetThumbnailAssetFetchSchedulerState: Sendable {
  static let defaultMaximumQueuedPreheatIdentifierCount = 64
  private(set) var cacheGeneration: UInt64
  private(set) var activeBatch: PhotoAssetThumbnailAssetFetchBatch?
  private(set) var queuedVisibleIdentifiers: [String] = []
  private(set) var queuedPreheatIdentifiers: [String] = []
  let maximumQueuedPreheatIdentifierCount: Int
  private var nextBatchSequence: UInt64 = 0

  init(
    cacheGeneration: UInt64 = 0,
    maximumQueuedPreheatIdentifierCount: Int = Self.defaultMaximumQueuedPreheatIdentifierCount
  ) {
    self.cacheGeneration = cacheGeneration
    self.maximumQueuedPreheatIdentifierCount = max(0, maximumQueuedPreheatIdentifierCount)
  }

  private var claimed: Set<String> {
    var ids = Set(queuedVisibleIdentifiers)
    if let activeBatch, activeBatch.cacheGeneration == cacheGeneration {
      ids.formUnion(activeBatch.identifiers)
    }
    return ids
  }

  mutating func replacePreheatDemand(
    with identifiers: [String], cacheGeneration: UInt64
  ) -> PhotoAssetThumbnailAssetFetchBatch? {
    guard cacheGeneration == self.cacheGeneration else { return nil }
    var seen = claimed
    queuedPreheatIdentifiers = []
    for id in identifiers {
      guard queuedPreheatIdentifiers.count < maximumQueuedPreheatIdentifierCount else { break }
      if !id.isEmpty, seen.insert(id).inserted { queuedPreheatIdentifiers.append(id) }
    }
    return startNextBatchIfIdle()
  }

  mutating func enqueueVisibleDemand(
    _ identifiers: [String], cacheGeneration: UInt64
  ) -> PhotoAssetThumbnailAssetFetchBatch? {
    guard cacheGeneration == self.cacheGeneration else { return nil }
    var seen = claimed
    for id in identifiers where !id.isEmpty && seen.insert(id).inserted {
      queuedVisibleIdentifiers.append(id)
    }
    queuedPreheatIdentifiers.removeAll(where: seen.contains)
    return startNextBatchIfIdle()
  }

  mutating func removeVisibleDemand(_ identifiers: [String], cacheGeneration: UInt64) -> Int {
    guard cacheGeneration == self.cacheGeneration else { return 0 }
    let before = queuedVisibleIdentifiers.count
    queuedVisibleIdentifiers.removeAll(where: identifiers.contains)
    return before - queuedVisibleIdentifiers.count
  }

  mutating func finish(_ batch: PhotoAssetThumbnailAssetFetchBatch) -> PhotoAssetThumbnailAssetFetchCompletion {
    guard batch == activeBatch else { return .init(accepted: false, nextBatch: nil) }
    activeBatch = nil
    return .init(accepted: batch.cacheGeneration == cacheGeneration, nextBatch: startNextBatchIfIdle())
  }

  // Keep the worker until the uncancellable synchronous PhotoKit call returns.
  mutating func invalidateCache(to generation: UInt64) {
    cacheGeneration = generation
    queuedVisibleIdentifiers = []
    queuedPreheatIdentifiers = []
  }

  private mutating func startNextBatchIfIdle() -> PhotoAssetThumbnailAssetFetchBatch? {
    guard activeBatch == nil else { return nil }
    let visible = !queuedVisibleIdentifiers.isEmpty
    let ids = visible ? queuedVisibleIdentifiers : queuedPreheatIdentifiers
    guard !ids.isEmpty else { return nil }
    if visible { queuedVisibleIdentifiers = [] } else { queuedPreheatIdentifiers = [] }
    nextBatchSequence &+= 1
    activeBatch = .init(
      sequence: nextBatchSequence, cacheGeneration: cacheGeneration,
      priority: visible ? .visible : .preheat, identifiers: ids)
    return activeBatch
  }
}
