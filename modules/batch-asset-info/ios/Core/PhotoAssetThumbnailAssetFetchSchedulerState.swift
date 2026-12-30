public struct PhotoAssetThumbnailAssetFetchSchedulerState: Sendable {
  public static let defaultMaximumQueuedPreheatIdentifierCount =
    PhotoAssetThumbnailPreheatRequest.maximumPayloadSize

  public private(set) var cacheGeneration: UInt64
  public private(set) var activeBatch: PhotoAssetThumbnailAssetFetchBatch?
  public private(set) var queuedVisibleIdentifiers: [String] = []
  public private(set) var queuedPreheatIdentifiers: [String] = []
  public let maximumQueuedPreheatIdentifierCount: Int

  private var nextBatchSequence: UInt64 = 0
  private var queuedVisibleIdentifierSet: Set<String> = []
  private var queuedPreheatIdentifierSet: Set<String> = []
  private var activeIdentifiers: Set<String> = []
  private var counters = PhotoAssetThumbnailAssetFetchSchedulerMetrics.zero

  public init(
    cacheGeneration: UInt64 = 0,
    maximumQueuedPreheatIdentifierCount: Int = Self.defaultMaximumQueuedPreheatIdentifierCount
  ) {
    self.cacheGeneration = cacheGeneration
    self.maximumQueuedPreheatIdentifierCount = max(0, maximumQueuedPreheatIdentifierCount)
  }

  public var metrics: PhotoAssetThumbnailAssetFetchSchedulerMetrics {
    var snapshot = counters
    snapshot.activeBatchPriority = activeBatch?.priority
    snapshot.queuedPreheatIdentifierCount = queuedPreheatIdentifiers.count
    snapshot.queuedVisibleIdentifierCount = queuedVisibleIdentifiers.count
    return snapshot
  }

  /// Replaces all queued speculative demand with the latest ordered preheat window. An in-flight
  /// fetch remains shared when its identifier is still desired, but obsolete queued windows are
  /// discarded instead of accumulating behind it.
  public mutating func replacePreheatDemand(
    with identifiers: [String],
    cacheGeneration requestedGeneration: UInt64
  ) -> PhotoAssetThumbnailAssetFetchBatch? {
    guard requestedGeneration == cacheGeneration else {
      return nil
    }

    let activeIdentifiers = currentGenerationActiveIdentifiers
    var seen = Set<String>(minimumCapacity: min(identifiers.count, maximumQueuedPreheatIdentifierCount))
    var replacement: [String] = []
    replacement.reserveCapacity(min(identifiers.count, maximumQueuedPreheatIdentifierCount))
    for identifier in identifiers {
      guard replacement.count < maximumQueuedPreheatIdentifierCount else {
        break
      }
      guard !identifier.isEmpty, !activeIdentifiers.contains(identifier),
        !queuedVisibleIdentifierSet.contains(identifier), seen.insert(identifier).inserted
      else {
        continue
      }
      replacement.append(identifier)
    }

    let supersededIdentifierCount = queuedPreheatIdentifierSet.lazy.filter { !seen.contains($0) }.count
    if supersededIdentifierCount > 0 {
      counters.supersededPreheatBatchCount += 1
      counters.supersededPreheatIdentifierCount += supersededIdentifierCount
    }

    queuedPreheatIdentifiers = replacement
    queuedPreheatIdentifierSet = seen
    counters.maximumQueuedPreheatIdentifierCount = max(
      counters.maximumQueuedPreheatIdentifierCount,
      replacement.count
    )
    return startNextBatchIfIdle()
  }

  /// Adds visible demand in stable order. Identifiers already in flight share that fetch; queued
  /// speculative identifiers are promoted so the visible request is never behind preheat backlog.
  public mutating func enqueueVisibleDemand(
    _ identifiers: [String],
    cacheGeneration requestedGeneration: UInt64
  ) -> PhotoAssetThumbnailAssetFetchBatch? {
    guard requestedGeneration == cacheGeneration else {
      return nil
    }

    let activeIdentifiers = currentGenerationActiveIdentifiers
    var promotedIdentifierCount = 0
    for identifier in identifiers {
      guard !identifier.isEmpty, !activeIdentifiers.contains(identifier),
        queuedVisibleIdentifierSet.insert(identifier).inserted
      else {
        continue
      }
      queuedVisibleIdentifiers.append(identifier)
      if queuedPreheatIdentifierSet.remove(identifier) != nil {
        promotedIdentifierCount += 1
      }
    }
    counters.visiblePromotionIdentifierCount += promotedIdentifierCount
    counters.maximumQueuedVisibleIdentifierCount = max(
      counters.maximumQueuedVisibleIdentifierCount,
      queuedVisibleIdentifiers.count
    )

    if promotedIdentifierCount > 0 {
      queuedPreheatIdentifiers.removeAll { queuedVisibleIdentifierSet.contains($0) }
    }
    return startNextBatchIfIdle()
  }

  /// Removes identifiers whose final visible waiter was canceled before fetching started. Active
  /// work cannot be canceled, and callers can subsequently replace preheat demand to restore any
  /// identifier that remains speculatively desired.
  @discardableResult
  public mutating func removeVisibleDemand(
    _ identifiers: [String],
    cacheGeneration requestedGeneration: UInt64
  ) -> Int {
    guard requestedGeneration == cacheGeneration, !queuedVisibleIdentifiers.isEmpty else {
      return 0
    }

    let before = queuedVisibleIdentifierSet.count
    queuedVisibleIdentifierSet.subtract(identifiers)
    let removedCount = before - queuedVisibleIdentifierSet.count
    guard removedCount > 0 else { return 0 }
    queuedVisibleIdentifiers.removeAll { !queuedVisibleIdentifierSet.contains($0) }
    counters.removedQueuedVisibleIdentifierCount += removedCount
    return removedCount
  }

  /// Completes only the exact active batch. A stale or generation-invalidated callback cannot
  /// release or replace newer work.
  public mutating func finish(
    _ batch: PhotoAssetThumbnailAssetFetchBatch
  ) -> PhotoAssetThumbnailAssetFetchCompletion {
    guard batch == activeBatch else {
      return PhotoAssetThumbnailAssetFetchCompletion(accepted: false, nextBatch: nil)
    }

    activeBatch = nil
    activeIdentifiers = []
    return PhotoAssetThumbnailAssetFetchCompletion(
      accepted: batch.cacheGeneration == cacheGeneration,
      nextBatch: startNextBatchIfIdle()
    )
  }

  /// Invalidates queued demand while retaining the active batch as a physical-worker token. The
  /// underlying synchronous PhotoKit call cannot be canceled, so current-generation work stays
  /// queued in this state instead of accumulating behind stale closures on the serial worker.
  public mutating func invalidateCache(to generation: UInt64) {
    if generation != cacheGeneration, let activeBatch,
      activeBatch.cacheGeneration == cacheGeneration
    {
      counters.invalidatedInFlightBatchCount += 1
      counters.invalidatedInFlightIdentifierCount += activeBatch.identifiers.count
    }
    cacheGeneration = generation
    queuedVisibleIdentifiers = []
    queuedPreheatIdentifiers = []
    queuedVisibleIdentifierSet = []
    queuedPreheatIdentifierSet = []
  }

  private var currentGenerationActiveIdentifiers: Set<String> {
    activeBatch?.cacheGeneration == cacheGeneration ? activeIdentifiers : []
  }

  private mutating func startNextBatchIfIdle() -> PhotoAssetThumbnailAssetFetchBatch? {
    guard activeBatch == nil else {
      return nil
    }

    let priority: PhotoAssetThumbnailAssetFetchPriority
    let identifiers: [String]
    if !queuedVisibleIdentifiers.isEmpty {
      priority = .visible
      identifiers = queuedVisibleIdentifiers
      activeIdentifiers = queuedVisibleIdentifierSet
      queuedVisibleIdentifiers = []
      queuedVisibleIdentifierSet = []
      counters.visibleBatchCount += 1
      counters.visibleBatchIdentifierCount += identifiers.count
    } else if !queuedPreheatIdentifiers.isEmpty {
      priority = .preheat
      identifiers = queuedPreheatIdentifiers
      activeIdentifiers = queuedPreheatIdentifierSet
      queuedPreheatIdentifiers = []
      queuedPreheatIdentifierSet = []
      counters.preheatBatchCount += 1
      counters.preheatBatchIdentifierCount += identifiers.count
    } else {
      return nil
    }

    nextBatchSequence &+= 1
    let batch = PhotoAssetThumbnailAssetFetchBatch(
      sequence: nextBatchSequence,
      cacheGeneration: cacheGeneration,
      priority: priority,
      identifiers: identifiers
    )
    activeBatch = batch
    return batch
  }
}
