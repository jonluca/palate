import Foundation
@preconcurrency import Photos

public final class PhotoAssetThumbnailStore: NSObject, PHPhotoLibraryChangeObserver,
  @unchecked Sendable
{
  public static let cacheInvalidatedNotification = Notification.Name(
    "com.jonluca.palate.photo-thumbnails.cache-invalidated"
  )

  public static let shared = PhotoAssetThumbnailStore(batchDelay: 0.002, observeChanges: true)

  private let imageManager: PHCachingImageManager
  private let preheatRuntime: PhotoAssetThumbnailPreheatRuntime
  private let stateQueue: DispatchQueue
  private let assetFetchQueue: DispatchQueue
  private let batchDelay: TimeInterval
  private let finalImageCache = NSCache<PhotoAssetThumbnailCacheKey, PhotoAssetThumbnailImage>()
  private let assetCache = NSCache<NSString, PHAsset>()

  private var entries: [PhotoAssetThumbnailRequestKey: PhotoAssetThumbnailRequestEntry] = [:]
  private var pendingBatch = PhotoAssetThumbnailBatchAccumulator()
  private var waitingKeysByAssetIdentifier: [String: Set<PhotoAssetThumbnailRequestKey>] = [:]
  private var assetFetchScheduler = PhotoAssetThumbnailAssetFetchSchedulerState()
  private var cacheGeneration: UInt64 { preheatRuntime.cacheGeneration }
  // Only the process-wide store observes changes. Registering before permission is
  // granted can prompt on launch. This flag is consumed on the serial fetch queue.
  private var registerOnFirstFetch: Bool

  init(batchDelay: TimeInterval, observeChanges: Bool = false) {
    self.batchDelay = batchDelay
    registerOnFirstFetch = observeChanges
    let imageManager = PHCachingImageManager()
    self.imageManager = imageManager
    preheatRuntime = PhotoAssetThumbnailPreheatRuntime(imageManager: imageManager)
    stateQueue = DispatchQueue(
      label: "com.jonluca.palate.photo-thumbnails.state", qos: .userInitiated)
    assetFetchQueue = DispatchQueue(
      label: "com.jonluca.palate.photo-thumbnails.assets", qos: .userInitiated)
    super.init()
    finalImageCache.totalCostLimit = 32 * 1_024 * 1_024
    finalImageCache.countLimit = 64
    assetCache.countLimit = 256
  }

  public func photoLibraryDidChange(_: PHChange) {
    clearCaches()
  }

  /// Send directly to the main queue, checking cancellation at the point of delivery.
  @discardableResult
  public func requestThumbnailOnMainActor(
    for key: PhotoAssetThumbnailRequestKey,
    completion: @escaping @MainActor @Sendable (PhotoAssetThumbnailEvent) -> Void
  ) -> PhotoAssetThumbnailRequestToken {
    let id = UUID()
    let token = PhotoAssetThumbnailRequestToken { [weak self] in
      self?.cancelSubscriber(id: id, for: key)
    }
    let subscriber = PhotoAssetThumbnailSubscriber(id: id, token: token) { event in
      DispatchQueue.main.async {
        if !token.isCancelled { completion(event) }
      }
    }
    stateQueue.async { [weak self] in self?.enqueue(subscriber: subscriber, for: key) }
    return token
  }

  public func clearCaches(completion: (@MainActor @Sendable () -> Void)? = nil) {
    stateQueue.async { [self] in
      preheatRuntime.invalidateCache()
      finalImageCache.removeAllObjects()
      assetCache.removeAllObjects()
      pendingBatch = PhotoAssetThumbnailBatchAccumulator()
      waitingKeysByAssetIdentifier.removeAll(keepingCapacity: false)
      assetFetchScheduler.invalidateCache(to: cacheGeneration)

      for entry in entries.values {
        if case .requesting(let id) = entry.phase { imageManager.cancelImageRequest(id) }
        entry.deliver(.failure(.cacheCleared))
      }
      entries.removeAll()

      DispatchQueue.main.async {
        NotificationCenter.default.post(
          name: Self.cacheInvalidatedNotification,
          object: self
        )
        completion?()
      }
    }
  }

  public func updatePreheat(ownerID: UUID, scopeID: String, candidates: [PhotoAssetThumbnailRequestKey]) {
    stateQueue.async { [self] in
      let keys = candidates.prefix(assetFetchScheduler.maximumQueuedPreheatIdentifierCount)
      var cached: [String: PHAsset] = [:]
      for key in keys {
        cached[key.assetIdentifier] = assetCache.object(forKey: key.assetIdentifier as NSString)
      }
      preheatRuntime.update(
        ownerID: ownerID, scopeID: scopeID, candidates: Array(keys), availableAssetsByIdentifier: cached)
      schedulePreheat()
    }
  }

  public func endPreheat(ownerID: UUID) {
    stateQueue.async { [self] in
      preheatRuntime.end(ownerID: ownerID)
      schedulePreheat()
    }
  }

  private func enqueue(
    subscriber: PhotoAssetThumbnailSubscriber,
    for key: PhotoAssetThumbnailRequestKey
  ) {
    guard !subscriber.token.isCancelled else { return }

    if let cached = finalImageCache.object(forKey: PhotoAssetThumbnailCacheKey(key)) {
      subscriber.deliver(.image(cached, isDegraded: false))
      return
    }

    if let entry = entries[key] {
      entry.subscribers[subscriber.id] = subscriber
      if let image = entry.latestDegradedImage { subscriber.deliver(.image(image, isDegraded: true)) }
      return
    }

    let entry = PhotoAssetThumbnailRequestEntry()
    entry.subscribers[subscriber.id] = subscriber
    entries[key] = entry
    let schedule = pendingBatch.isEmpty
    pendingBatch.enqueue(key)
    guard schedule else { return }
    let generation = cacheGeneration
    stateQueue.asyncAfter(deadline: .now() + batchDelay) { [weak self] in
      guard let self, generation == cacheGeneration else { return }
      flushPendingBatch()
    }
  }

  private func flushPendingBatch() {
    var identifiers: [String] = []
    for key in pendingBatch.drain() {
      guard let entry = entries[key], case .pending = entry.phase else { continue }
      let id = key.assetIdentifier
      if let asset = assetCache.object(forKey: id as NSString) {
        startImageRequest(for: key, asset: asset)
        continue
      }
      entry.phase = .waitingForAsset
      if waitingKeysByAssetIdentifier[id] == nil { identifiers.append(id) }
      waitingKeysByAssetIdentifier[id, default: []].insert(key)
    }
    guard !identifiers.isEmpty else { return }
    dispatchAssetFetch(assetFetchScheduler.enqueueVisibleDemand(identifiers, cacheGeneration: cacheGeneration))
  }

  private func schedulePreheat() {
    dispatchAssetFetch(assetFetchScheduler.replacePreheatDemand(
      with: preheatRuntime.pendingAssetIdentifiers, cacheGeneration: cacheGeneration))
  }

  private func dispatchAssetFetch(_ batch: PhotoAssetThumbnailAssetFetchBatch?) {
    guard let batch else { return }

    assetFetchQueue.async { [weak self] in
      guard let self else { return }
      let result = fetchAssets(withIdentifiers: batch.identifiers)
      stateQueue.async { [weak self] in self?.finishAssetFetch(batch: batch, result: result) }
    }
  }

  private func fetchAssets(withIdentifiers identifiers: [String])
    -> PhotoAssetThumbnailAssetFetchResult
  {
    let authorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard authorizationStatus == .authorized || authorizationStatus == .limited else {
      return .failure(.photoLibraryAccessRequired(status: authorizationStatus.rawValue))
    }

    if registerOnFirstFetch {
      registerOnFirstFetch = false
      PHPhotoLibrary.shared().register(self)
    }
    let fetchResult = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
    var assetsByIdentifier: [String: PHAsset] = [:]
    assetsByIdentifier.reserveCapacity(fetchResult.count)
    fetchResult.enumerateObjects { asset, _, _ in
      assetsByIdentifier[asset.localIdentifier] = asset
    }
    return .success(assetsByIdentifier)
  }

  private func finishAssetFetch(
    batch: PhotoAssetThumbnailAssetFetchBatch,
    result: PhotoAssetThumbnailAssetFetchResult
  ) {
    let completion = assetFetchScheduler.finish(batch)
    defer { dispatchAssetFetch(completion.nextBatch) }
    guard completion.accepted else { return }

    let assets: [String: PHAsset]
    let failure: PhotoAssetThumbnailError?
    switch result {
    case .success(let fetched):
      assets = fetched
      failure = nil
      for (id, asset) in fetched { assetCache.setObject(asset, forKey: id as NSString) }
    case .failure(let error):
      assets = [:]
      failure = error
    }
    preheatRuntime.resolveAssetFetch(
      identifiers: batch.identifiers, assetsByIdentifier: assets, cacheGeneration: batch.cacheGeneration)
    for id in batch.identifiers {
      guard let keys = waitingKeysByAssetIdentifier.removeValue(forKey: id) else { continue }
      for key in keys {
        if let asset = assets[id] {
          startImageRequest(for: key, asset: asset)
        } else {
          entries.removeValue(forKey: key)?.deliver(.failure(failure ?? .assetNotFound(id)))
        }
      }
    }
  }

  private func startImageRequest(for key: PhotoAssetThumbnailRequestKey, asset: PHAsset) {
    guard let entry = entries[key] else { return }
    if case .requesting = entry.phase { return }
    let entryId = entry.id
    let descriptor = key.renderDescriptor

    let requestId = imageManager.requestImage(
      for: asset,
      targetSize: descriptor.target.size,
      contentMode: descriptor.contentMode.photoKitValue,
      options: descriptor.makePhotoKitOptions()
    ) { [weak self] image, info in
      let result = PhotoAssetImageResult(image: image, info: info)
      self?.stateQueue.async { [weak self] in
        self?.handleImageResult(result, for: key, entryId: entryId)
      }
    }

    // PhotoKit may call back inline. Results always re-enter through this serial queue.
    entry.phase = .requesting(requestId)
  }

  private func handleImageResult(
    _ result: PhotoAssetImageResult, for key: PhotoAssetThumbnailRequestKey, entryId: UUID
  ) {
    guard let entry = entries[key], entry.acceptsImageResult(from: entryId),
      let event = result.thumbnailEvent(for: key.assetIdentifier) else { return }
    if result.isTerminal { entries.removeValue(forKey: key) }
    if case .image(let image, let degraded) = event {
      if degraded {
        entry.latestDegradedImage = image
      } else {
        let cost = photoAssetThumbnailImageCost(image)
        if cost <= finalImageCache.totalCostLimit {
          finalImageCache.setObject(image, forKey: PhotoAssetThumbnailCacheKey(key), cost: cost)
        }
      }
    }
    entry.deliver(event)
  }

  private func cancelSubscriber(id: UUID, for key: PhotoAssetThumbnailRequestKey) {
    stateQueue.async { [weak self] in
      guard let self, let entry = entries[key],
        entry.subscribers.removeValue(forKey: id) != nil, entry.subscribers.isEmpty
      else { return }

      entries.removeValue(forKey: key)
      waitingKeysByAssetIdentifier[key.assetIdentifier]?.remove(key)
      if waitingKeysByAssetIdentifier[key.assetIdentifier]?.isEmpty == true {
        waitingKeysByAssetIdentifier.removeValue(forKey: key.assetIdentifier)
        let removedVisibleDemand = assetFetchScheduler.removeVisibleDemand(
          [key.assetIdentifier],
          cacheGeneration: cacheGeneration
        )
        if removedVisibleDemand > 0 {
          schedulePreheat()
        }
      }
      if case .requesting(let id) = entry.phase { imageManager.cancelImageRequest(id) }
    }
  }
}
