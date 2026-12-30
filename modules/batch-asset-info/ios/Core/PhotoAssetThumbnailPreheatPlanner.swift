public struct PhotoAssetThumbnailPreheatPlanner: Sendable {
  public private(set) var generation: UInt64
  public private(set) var activeKeys: [PhotoAssetThumbnailRequestKey] = []
  public private(set) var activePixelCount: UInt64 = 0
  public var activeEstimatedByteCount: UInt64 {
    activePixelCount * PhotoAssetThumbnailPreheatBudget.estimatedBytesPerPixel
  }

  private var activeKeySet: Set<PhotoAssetThumbnailRequestKey> = []

  public init(generation: UInt64 = 0) {
    self.generation = generation
  }

  /// Produces the minimal ordered start/stop delta for an ordered list of desired cache keys.
  ///
  /// Exact duplicate keys retain their first position. Candidates that would exceed either
  /// planning bound are omitted while later, smaller candidates may still be selected.
  /// Advancing `generation` discards prior planner state without emitting stale stops, because a
  /// generation change represents an external cache invalidation. Transitions from an older
  /// generation are ignored without mutating the current state. Serial-number ordering treats a
  /// direct `UInt64` wrap from `.max` to zero as one forward generation.
  public mutating func transition(
    to candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget,
    generation requestedGeneration: UInt64
  ) -> PhotoAssetThumbnailPreheatDelta {
    let generationDistance = requestedGeneration &- generation
    guard generationDistance <= UInt64.max / 2 else {
      return makeDelta(
        requestedGeneration: requestedGeneration,
        transition: .ignoredStaleGeneration,
        starts: [],
        stops: [],
        retained: activeKeys
      )
    }

    let selection = Self.boundedSelection(candidates, budget: budget)
    let reset = generationDistance != 0
    let stops = reset ? [] : activeKeys.filter { !selection.membership.contains($0) }
    var starts: [PhotoAssetThumbnailRequestKey] = []
    var retained: [PhotoAssetThumbnailRequestKey] = []
    if reset || activeKeys.isEmpty {
      starts = selection.keys
    } else {
      for key in selection.keys {
        if activeKeySet.contains(key) {
          retained.append(key)
        } else {
          starts.append(key)
        }
      }
    }

    generation = requestedGeneration
    activeKeys = selection.keys
    activeKeySet = selection.membership
    activePixelCount = selection.pixelCount
    return makeDelta(
      requestedGeneration: requestedGeneration,
      transition: reset ? .resetGeneration : .updated,
      starts: starts, stops: stops, retained: retained)
  }

  private func makeDelta(
    requestedGeneration: UInt64,
    transition: PhotoAssetThumbnailPreheatTransition,
    starts: [PhotoAssetThumbnailRequestKey],
    stops: [PhotoAssetThumbnailRequestKey],
    retained: [PhotoAssetThumbnailRequestKey]
  ) -> PhotoAssetThumbnailPreheatDelta {
    PhotoAssetThumbnailPreheatDelta(
      requestedGeneration: requestedGeneration,
      activeGeneration: generation,
      transition: transition,
      starts: starts,
      stops: stops,
      retained: retained,
      activeKeys: activeKeys,
      activePixelCount: activePixelCount,
      activeEstimatedByteCount: activeEstimatedByteCount
    )
  }

  static func boundedSelection(
    _ candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget
  ) -> (keys: [PhotoAssetThumbnailRequestKey], membership: Set<PhotoAssetThumbnailRequestKey>, pixelCount: UInt64) {
    let capacity = min(candidates.count, budget.maximumKeyCount)
    var keys: [PhotoAssetThumbnailRequestKey] = []
    keys.reserveCapacity(capacity)
    var selected = Set<PhotoAssetThumbnailRequestKey>(minimumCapacity: capacity)
    let limit = min(budget.maximumPixelCount,
      budget.maximumEstimatedByteCount / PhotoAssetThumbnailPreheatBudget.estimatedBytesPerPixel)
    var total: UInt64 = 0
    for candidate in candidates {
      guard keys.count < capacity, total < limit else { break }
      // Target construction bounds the product. The smaller of the two limits also
      // bounds the byte estimate, even for an unbounded budget.
      let pixels = UInt64(candidate.target.pixelWidth * candidate.target.pixelHeight)
      guard pixels <= limit - total, selected.insert(candidate).inserted else { continue }
      keys.append(candidate)
      total += pixels
    }
    return (keys, selected, total)
  }
}
