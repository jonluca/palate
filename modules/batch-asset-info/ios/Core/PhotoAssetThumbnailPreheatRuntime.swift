import Photos

final class PhotoAssetThumbnailPreheatRuntime {
  private typealias State = PhotoAssetThumbnailPreheatStoreState<PHAsset>
  private let imageManager: PHCachingImageManager
  private var state = State()

  init(imageManager: PHCachingImageManager) {
    self.imageManager = imageManager
  }

  var cacheGeneration: UInt64 { state.cacheGeneration }
  var pendingAssetIdentifiers: [String] { state.pendingAssetIdentifiers }

  func update(
    ownerID: UUID, scopeID: String, candidates: [PhotoAssetThumbnailRequestKey],
    availableAssetsByIdentifier: [String: PHAsset]
  ) {
    let change: State.Change
    if let lease = state.activeLease, lease.ownerID == ownerID, lease.scopeID == scopeID {
      change = state.updateLease(
        lease, candidates: candidates, budget: .windowed, availableAssetsByIdentifier: availableAssetsByIdentifier)
    } else {
      change = state.beginLease(
        ownerID: ownerID, scopeID: scopeID, candidates: candidates, budget: .windowed,
        availableAssetsByIdentifier: availableAssetsByIdentifier)
    }
    apply(change)
  }

  func end(ownerID: UUID) {
    guard let lease = state.activeLease, lease.ownerID == ownerID else { return }
    apply(state.endLease(lease))
  }

  func resolveAssetFetch(identifiers: [String], assetsByIdentifier: [String: PHAsset], cacheGeneration: UInt64) {
    guard let lease = state.activeLease else { return }
    apply(state.resolveAssetFetch(
      identifiers: identifiers, assetsByIdentifier: assetsByIdentifier,
      cacheGeneration: cacheGeneration, lease: lease))
  }

  func invalidateCache() {
    _ = state.invalidateCache()
    imageManager.stopCachingImagesForAllAssets()
  }

  private func apply(_ change: State.Change) {
    var starts: [PhotoAssetThumbnailRenderDescriptor: [PHAsset]] = [:]
    var stops: [PhotoAssetThumbnailRenderDescriptor: [PHAsset]] = [:]
    for operation in change.operations {
      switch operation {
      case .start(let key, let asset): starts[key.renderDescriptor, default: []].append(asset)
      case .stop(let key, let asset): stops[key.renderDescriptor, default: []].append(asset)
      }
    }
    for (descriptor, assets) in stops {
      imageManager.stopCachingImages(
        for: assets, targetSize: descriptor.target.size, contentMode: descriptor.contentMode.photoKitValue,
        options: descriptor.makePhotoKitOptions())
    }
    for (descriptor, assets) in starts {
      imageManager.startCachingImages(
        for: assets, targetSize: descriptor.target.size, contentMode: descriptor.contentMode.photoKitValue,
        options: descriptor.makePhotoKitOptions())
    }
  }
}
