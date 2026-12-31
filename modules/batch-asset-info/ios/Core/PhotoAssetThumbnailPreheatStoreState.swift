import Foundation

struct PhotoAssetThumbnailPreheatStoreState<Asset> {
  typealias Key = PhotoAssetThumbnailRequestKey

  struct Lease: Equatable {
    let ownerID: UUID
    let scopeID: String
    let sequence: UInt64
  }

  enum Operation {
    case start(Key, Asset)
    case stop(Key, Asset)
  }

  struct Change {
    let accepted: Bool
    let cacheGeneration: UInt64
    let activeLease: Lease?
    var operations: [Operation] = []
    var identifiersToFetch: [String] = []
  }

  private enum Load {
    case pending, missing, active(Asset)
  }

  private var window: [(key: Key, load: Load)] = []
  private var sequence: UInt64 = 0
  private(set) var cacheGeneration: UInt64
  private(set) var activeLease: Lease?

  init(cacheGeneration: UInt64 = 0) {
    self.cacheGeneration = cacheGeneration
  }

  var desiredKeys: [Key] { window.map(\.key) }
  var pendingKeys: [Key] {
    window.compactMap { key, load in if case .pending = load { key } else { nil } }
  }
  var activeKeys: [Key] {
    window.compactMap { key, load in if case .active = load { key } else { nil } }
  }
  var pendingAssetIdentifiers: [String] { pendingKeys.map(\.assetIdentifier) }

  mutating func beginLease(
    ownerID: UUID, scopeID: String, candidates: [Key], budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: Asset] = [:]
  ) -> Change {
    sequence &+= 1
    activeLease = Lease(ownerID: ownerID, scopeID: scopeID, sequence: sequence)
    return apply(budget.select(candidates), availableAssetsByIdentifier, replacingLease: true)
  }

  mutating func updateLease(
    _ lease: Lease, candidates: [Key], budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: Asset] = [:]
  ) -> Change {
    guard lease == activeLease else { return change(accepted: false) }
    return apply(budget.select(candidates), availableAssetsByIdentifier, replacingLease: false)
  }

  mutating func endLease(_ lease: Lease) -> Change {
    lease == activeLease ? clear() : change(accepted: false)
  }

  mutating func resolveAssetFetch(
    identifiers: [String], assetsByIdentifier: [String: Asset], cacheGeneration: UInt64, lease: Lease
  ) -> Change {
    guard cacheGeneration == self.cacheGeneration, lease == activeLease else { return change(accepted: false) }
    var result = change()
    let resolved = Set(identifiers)
    for index in window.indices {
      let (key, load) = window[index]
      guard case .pending = load, resolved.contains(key.assetIdentifier) else { continue }
      if let asset = assetsByIdentifier[key.assetIdentifier] {
        window[index].load = .active(asset)
        result.operations.append(.start(key, asset))
      } else {
        window[index].load = .missing
      }
    }
    return result
  }

  mutating func clear() -> Change {
    activeLease = nil
    return apply([], [:], replacingLease: true)
  }

  mutating func invalidateCache() -> Change {
    cacheGeneration &+= 1
    return clear()
  }

  private mutating func apply(_ keys: [Key], _ cached: [String: Asset], replacingLease: Bool) -> Change {
    var result = change()
    var available = cached
    var retained: [Key: Asset] = [:]
    let desired = Set(keys)
    let pending = replacingLease ? [] : Set(pendingAssetIdentifiers)

    // Stop old renderings before starting new ones, reusing already fetched assets.
    for (key, load) in window {
      guard case .active(let asset) = load else { continue }
      if !replacingLease, desired.contains(key) {
        retained[key] = asset
      } else {
        result.operations.append(.stop(key, asset))
        if available[key.assetIdentifier] == nil { available[key.assetIdentifier] = asset }
      }
    }
    window = keys.map { key in
      if let asset = retained[key] { return (key, .active(asset)) }
      if let asset = available[key.assetIdentifier] {
        result.operations.append(.start(key, asset))
        return (key, .active(asset))
      }
      if !pending.contains(key.assetIdentifier) { result.identifiersToFetch.append(key.assetIdentifier) }
      return (key, .pending)
    }
    return result
  }

  private func change(accepted: Bool = true) -> Change {
    .init(accepted: accepted, cacheGeneration: cacheGeneration, activeLease: activeLease)
  }
}
