public struct PhotoAssetThumbnailPreheatStoreState<
  OwnerID: Hashable & Sendable, ScopeID: Hashable & Sendable, Asset
> {
  public private(set) var cacheGeneration: UInt64
  public private(set) var activeLease: PhotoAssetThumbnailPreheatLease<OwnerID, ScopeID>?
  public private(set) var desiredKeys: [PhotoAssetThumbnailRequestKey] = []
  public private(set) var pendingKeys: [PhotoAssetThumbnailRequestKey] = []
  public private(set) var activeKeys: [PhotoAssetThumbnailRequestKey] = []

  public var pendingAssetIdentifiers: [String] {
    pendingKeys.map(\.assetIdentifier)
  }

  private var nextLeaseSequence: UInt64 = 0
  private var pendingAssetIdentifierSet: Set<String> = []
  private var activeBindingsByKey:
    [PhotoAssetThumbnailRequestKey: PhotoAssetThumbnailPreheatAssetBinding<Asset>] = [:]

  public init(cacheGeneration: UInt64 = 0) {
    self.cacheGeneration = cacheGeneration
  }

  /// Replaces the one active lease. A fresh sequence makes callbacks and `endLease` calls from
  /// every previous lease harmless, including when the owner and scope values are reused.
  public mutating func beginLease(
    ownerID: OwnerID,
    scopeID: ScopeID,
    candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: Asset] = [:]
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    nextLeaseSequence &+= 1
    activeLease = PhotoAssetThumbnailPreheatLease(
      ownerID: ownerID,
      scopeID: scopeID,
      sequence: nextLeaseSequence
    )

    return apply(
      candidates: candidates, budget: budget,
      availableAssetsByIdentifier: availableAssetsByIdentifier, replacingLease: true)
  }

  /// Updates only the matching active lease. Stale lease tokens cannot replace current state.
  public mutating func updateLease(
    _ lease: PhotoAssetThumbnailPreheatLease<OwnerID, ScopeID>,
    candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: Asset] = [:]
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    guard lease == activeLease else {
      return makeChange(accepted: false)
    }

    return apply(
      candidates: candidates, budget: budget,
      availableAssetsByIdentifier: availableAssetsByIdentifier, replacingLease: false)
  }

  /// Ends only the matching active lease. An end arriving after replacement is a no-op.
  public mutating func endLease(
    _ lease: PhotoAssetThumbnailPreheatLease<OwnerID, ScopeID>
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    guard lease == activeLease else {
      return makeChange(accepted: false)
    }

    return clear()
  }

  /// Resolves one completed asset fetch. Results are accepted only for the exact generation and
  /// lease that initiated the fetch, and only while each identifier remains pending and desired.
  public mutating func resolveAssetFetch(
    identifiers: [String],
    assetsByIdentifier: [String: Asset],
    cacheGeneration requestedGeneration: UInt64,
    lease: PhotoAssetThumbnailPreheatLease<OwnerID, ScopeID>
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    guard requestedGeneration == cacheGeneration, lease == activeLease else {
      return makeChange(accepted: false)
    }

    let resolved = pendingAssetIdentifierSet.intersection(identifiers)
    guard !resolved.isEmpty else { return makeChange(accepted: true) }
    pendingAssetIdentifierSet.subtract(resolved)
    var operations: [PhotoAssetThumbnailPreheatStoreOperation<Asset>] = []
    for key in pendingKeys where resolved.contains(key.assetIdentifier) {
      guard let asset = assetsByIdentifier[key.assetIdentifier] else { continue }
      let binding = PhotoAssetThumbnailPreheatAssetBinding(key: key, asset: asset)
      activeBindingsByKey[key] = binding
      operations.append(.start(binding))
    }
    pendingKeys.removeAll { resolved.contains($0.assetIdentifier) }
    activeKeys = desiredKeys.filter { activeBindingsByKey[$0] != nil }
    return makeChange(accepted: true, operations: operations)
  }

  /// Clears lease state without changing the cache generation. The next lease still receives a
  /// new sequence, so callbacks from the cleared lease cannot attach to it.
  public mutating func clear() -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    let stops = activeKeys.compactMap { key in
      activeBindingsByKey[key].map(PhotoAssetThumbnailPreheatStoreOperation.stop)
    }
    activeLease = nil
    desiredKeys = []
    pendingKeys = []
    activeKeys = []
    pendingAssetIdentifierSet = []
    activeBindingsByKey = [:]
    return makeChange(accepted: true, operations: stops)
  }

  /// Invalidate both the current lease and any fetches started before this generation.
  public mutating func invalidateCache()
    -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset>
  {
    cacheGeneration &+= 1
    return clear()
  }

  private mutating func apply(
    candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: Asset],
    replacingLease: Bool
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    // The first rendering requested for each asset wins, before applying the budget.
    var seen = Set<String>(minimumCapacity: candidates.count)
    let selection = PhotoAssetThumbnailPreheatPlanner.boundedSelection(
      candidates.filter { seen.insert($0.assetIdentifier).inserted }, budget: budget)
    desiredKeys = selection.keys
    var operations: [PhotoAssetThumbnailPreheatStoreOperation<Asset>] = []
    var reusable = availableAssetsByIdentifier
    for key in activeKeys where replacingLease || !selection.membership.contains(key) {
      guard let binding = activeBindingsByKey.removeValue(forKey: key) else { continue }
      operations.append(.stop(binding))
      if reusable[key.assetIdentifier] == nil { reusable[key.assetIdentifier] = binding.asset }
    }

    let previouslyPending = replacingLease ? [] : pendingAssetIdentifierSet
    activeKeys.removeAll(keepingCapacity: true)
    pendingKeys.removeAll(keepingCapacity: true)
    pendingAssetIdentifierSet.removeAll(keepingCapacity: true)
    var fetch: [String] = []
    for key in desiredKeys {
      let id = key.assetIdentifier
      if activeBindingsByKey[key] == nil {
        guard let asset = reusable[id] else {
          pendingKeys.append(key)
          pendingAssetIdentifierSet.insert(id)
          if !previouslyPending.contains(id) { fetch.append(id) }
          continue
        }
        let binding = PhotoAssetThumbnailPreheatAssetBinding(key: key, asset: asset)
        activeBindingsByKey[key] = binding
        operations.append(.start(binding))
      }
      activeKeys.append(key)
    }
    return makeChange(accepted: true, operations: operations, identifiersToFetch: fetch)
  }

  private func makeChange(
    accepted: Bool,
    operations: [PhotoAssetThumbnailPreheatStoreOperation<Asset>] = [],
    identifiersToFetch: [String] = []
  ) -> PhotoAssetThumbnailPreheatStoreChange<OwnerID, ScopeID, Asset> {
    .init(accepted: accepted, cacheGeneration: cacheGeneration, activeLease: activeLease,
      operations: operations, identifiersToFetch: identifiersToFetch)
  }
}
