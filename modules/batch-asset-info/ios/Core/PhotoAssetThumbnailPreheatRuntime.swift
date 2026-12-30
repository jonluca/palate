import Foundation
@preconcurrency import Photos

final class PhotoAssetThumbnailPreheatRuntime {
  typealias State = PhotoAssetThumbnailPreheatStoreState<UUID, String, PHAsset>
  typealias Change = PhotoAssetThumbnailPreheatStoreChange<UUID, String, PHAsset>

  private let imageManager: PHCachingImageManager
  private var state = State()
  private var counters = PhotoAssetThumbnailPreheatRuntimeMetrics.zero

  init(imageManager: PHCachingImageManager) {
    self.imageManager = imageManager
  }

  var cacheGeneration: UInt64 {
    state.cacheGeneration
  }

  var pendingAssetIdentifiers: [String] {
    state.pendingAssetIdentifiers
  }

  var metrics: PhotoAssetThumbnailPreheatRuntimeMetrics {
    var snapshot = counters
    snapshot.activeKeyCount = state.activeKeys.count
    snapshot.pendingKeyCount = state.pendingKeys.count
    return snapshot
  }

  func update(
    ownerID: UUID,
    scopeID: String,
    candidates: [PhotoAssetThumbnailRequestKey],
    budget: PhotoAssetThumbnailPreheatBudget,
    availableAssetsByIdentifier: [String: PHAsset]
  ) -> [String] {
    let activeCount = state.activeKeys.count
    let change: Change
    if let lease = state.activeLease,
      lease.ownerID == ownerID,
      lease.scopeID == scopeID
    {
      change = state.updateLease(
        lease,
        candidates: candidates,
        budget: budget,
        availableAssetsByIdentifier: availableAssetsByIdentifier
      )
    } else {
      change = state.beginLease(
        ownerID: ownerID,
        scopeID: scopeID,
        candidates: candidates,
        budget: budget,
        availableAssetsByIdentifier: availableAssetsByIdentifier
      )
    }

    counters.updateCount += 1
    counters.fetchIdentifierCount += change.identifiersToFetch.count
    let previousStops = counters.stoppedKeyCount
    apply(change.operations)
    counters.retainedKeyCount += activeCount - (counters.stoppedKeyCount - previousStops)
    return state.pendingAssetIdentifiers
  }

  func end(ownerID: UUID, scopeID: String? = nil) {
    guard let lease = state.activeLease, lease.ownerID == ownerID else {
      return
    }
    if let scopeID, lease.scopeID != scopeID {
      return
    }

    let change = state.endLease(lease)
    apply(change.operations)
  }

  func resolveAssetFetch(
    identifiers: [String],
    assetsByIdentifier: [String: PHAsset],
    cacheGeneration: UInt64
  ) {
    // A physical fetch can serve several render sizes and visible subscribers. The
    // store accepts only identifiers still pending in this generation and lease.
    guard let lease = state.activeLease, !state.pendingKeys.isEmpty else { return }
    let change = state.resolveAssetFetch(
      identifiers: identifiers, assetsByIdentifier: assetsByIdentifier,
      cacheGeneration: cacheGeneration, lease: lease)
    apply(change.operations)
  }

  func invalidateCache() {
    _ = state.invalidateCache()
    counters.cacheStopAllCount += 1
  }

  private func apply(_ operations: [PhotoAssetThumbnailPreheatStoreOperation<PHAsset>]) {
    guard !operations.isEmpty else { return }
    var stops: [PhotoAssetThumbnailPreheatAssetBinding<PHAsset>] = []
    var starts: [PhotoAssetThumbnailPreheatAssetBinding<PHAsset>] = []
    stops.reserveCapacity(operations.count)
    starts.reserveCapacity(operations.count)
    for operation in operations {
      switch operation {
      case .stop(let binding):
        stops.append(binding)
      case .start(let binding):
        starts.append(binding)
      }
    }

    counters.stoppedKeyCount += stops.count
    counters.startedKeyCount += starts.count

    apply(stops, start: false)
    apply(starts, start: true)
  }

  private func apply(
    _ bindings: [PhotoAssetThumbnailPreheatAssetBinding<PHAsset>],
    start: Bool
  ) {
    var descriptorOrder: [PhotoAssetThumbnailRenderDescriptor] = []
    var assetsByDescriptor: [PhotoAssetThumbnailRenderDescriptor: [PHAsset]] = [:]
    for binding in bindings {
      let descriptor = binding.key.renderDescriptor
      if assetsByDescriptor[descriptor] == nil {
        descriptorOrder.append(descriptor)
      }
      assetsByDescriptor[descriptor, default: []].append(binding.asset)
    }

    if start {
      counters.cacheStartCallCount += descriptorOrder.count
    } else {
      counters.cacheStopCallCount += descriptorOrder.count
    }
    let cache = start ? imageManager.startCachingImages : imageManager.stopCachingImages
    for descriptor in descriptorOrder {
      guard let assets = assetsByDescriptor[descriptor] else { continue }
      cache(assets, descriptor.target.size, descriptor.contentMode.photoKitValue, descriptor.makePhotoKitOptions())
    }
  }
}
