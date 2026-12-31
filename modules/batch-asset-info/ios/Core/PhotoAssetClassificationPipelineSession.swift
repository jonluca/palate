import Foundation
@preconcurrency import Photos

final class PhotoAssetClassificationPipelineSession: @unchecked Sendable {
  typealias Outcome = PhotoAssetClassificationOutcome
  private enum Slot {
    case pending
    case requesting(PHImageRequestID, PhotoAssetClassificationImageRequestDeadline)
    case classifying(PhotoAssetClassificationPipelineVisionOperation)
    case finished(Outcome)
  }

  // PHImageRequestOptions is mutable, so keep both configurations private and
  // never modify either after construction. Initializing one can block admission
  // for longer than the actual inference. Reuse it across pages of the scan.
  private struct ImageOptions: @unchecked Sendable {
    let value: PHImageRequestOptions
    static let offline = Self(value: PhotoAssetClassifier.imageRequestOptions(localOnly: true))
    static let online = Self(value: PhotoAssetClassifier.imageRequestOptions(localOnly: false))
  }

  let id = UUID()
  private let assets: [PHAsset]
  private let options: PhotoAssetClassificationOptions
  private let imageManager: PHCachingImageManager
  private let lifecycleCompletion: @Sendable (UUID) -> Void
  private let stateQueue: DispatchQueue
  private let visionQueue: OperationQueue
  private let cancellationLock = NSLock()
  private var cancellationRequested = false
  private var isCancellationRequested: Bool { cancellationLock.withLock { cancellationRequested } }

  // Owned by stateQueue. Only the cancellation flag crosses queues synchronously.
  private var completion: (@Sendable ([Outcome]) -> Void)?
  private var slots: [Slot]
  private var scheduler: PhotoAssetClassificationPipelineScheduler
  private var didStart = false

  init(
    assets: [PHAsset], options: PhotoAssetClassificationOptions, imageManager: PHCachingImageManager,
    maximumInFlight: Int, visionQueue: OperationQueue,
    stateQueue: DispatchQueue = DispatchQueue(
      label: "com.jonluca.palate.photo-classification-pipeline.state", qos: .userInitiated),
    completion: @escaping @Sendable ([Outcome]) -> Void,
    lifecycleCompletion: @escaping @Sendable (UUID) -> Void
  ) {
    self.assets = assets
    self.options = options
    self.imageManager = imageManager
    self.completion = completion
    self.lifecycleCompletion = lifecycleCompletion
    self.visionQueue = visionQueue
    self.stateQueue = stateQueue
    slots = Array(repeating: .pending, count: assets.count)
    scheduler = .init(itemCount: assets.count, maximumInFlight: maximumInFlight)
  }

  func start() {
    stateQueue.async { [self] in
      guard !didStart else { return }
      didStart = true
      advance()
    }
  }

  func cancel() {
    let first = cancellationLock.withLock {
      guard !cancellationRequested else { return false }
      cancellationRequested = true
      return true
    }
    // A pending session must wait for coordinator admission before reporting completion.
    if first {
      stateQueue.async { [self] in
        if didStart { advance() }
      }
    }
  }

  private func advance() {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard let completion else { return }
    if isCancellationRequested {
      scheduler.cancelUnstarted()
      for index in scheduler.activeIndices {
        switch slots[index] {
        case .classifying(let operation):
          // Wait for Vision to drain before starting the next session.
          operation.cancel()
          continue
        case .requesting(let id, let deadline):
          deadline.cancel()
          imageManager.cancelImageRequest(id)
        case .pending, .finished: break
        }
        scheduler.complete(index: index)
      }
    } else {
      for index in scheduler.fillAvailableSlots() {
        // Shutdown can arrive while a preceding PhotoKit request is being submitted.
        guard !isCancellationRequested else { return }
        requestImage(at: index)
      }
    }

    guard scheduler.isComplete else { return }
    self.completion = nil
    lifecycleCompletion(id)
    guard !isCancellationRequested else { return }
    completion(slots.enumerated().map { index, slot in
      guard case .finished(let outcome) = slot else { return unavailable(at: index) }
      return outcome
    })
  }

  private func requestImage(at index: Int) {
    let localOnly = !options.allowsNetworkAccess
    let requestID = imageManager.requestImage(
      for: assets[index], targetSize: PhotoAssetClassifier.defaultTargetSize,
      contentMode: .aspectFit, options: localOnly ? ImageOptions.offline.value : ImageOptions.online.value
    ) { [weak self] image, info in
      // PhotoKit may deliver just a degraded preview for an iCloud-only asset.
      let cloudOnly = localOnly && info?[PHImageResultIsInCloudKey] as? Bool == true
      let result = cloudOnly ? .unavailable : PhotoAssetImageResult(image: image, info: info)
      self?.stateQueue.async { [weak self] in self?.receive(result, at: index) }
    }
    let deadline = PhotoAssetClassificationImageRequestDeadline(
      schedule: { delay, item in self.stateQueue.asyncAfter(deadline: .now() + delay, execute: item) },
      onTimeout: { [weak self] in
        guard let self, case .requesting(let request, _) = slots[index] else { return }
        imageManager.cancelImageRequest(request)
        let id = assets[index].localIdentifier
        let error = PhotoAssetClassificationError.imageRequestTimedOut(assetId: id)
        complete(.failure(assetId: id, message: error.localizedDescription), at: index)
      })
    slots[index] = .requesting(requestID, deadline)
  }

  private func receive(_ result: PhotoAssetImageResult, at index: Int) {
    guard !isCancellationRequested, case .requesting(_, let deadline) = slots[index],
      deadline.receive(result) else { return }
    let id = assets[index].localIdentifier
    switch result {
    case .preview: return
    case .cancelled: complete(.cancelled(assetID: id), at: index)
    case .failed(let message): complete(.failure(assetId: id, message: message), at: index)
    case .unavailable: complete(unavailable(at: index), at: index)
    case .image(let image):
      let operation = PhotoAssetClassificationPipelineVisionOperation(image: image, assetID: id, options: options)
      operation.completionBlock = { [weak self] in
        self?.stateQueue.async { [weak self] in
          guard let self, case .classifying(let operation) = slots[index] else { return }
          let outcome = operation.isCancelled ? nil : operation.outcome
          complete(outcome ?? .cancelled(assetID: id), at: index)
        }
      }
      slots[index] = .classifying(operation)
      visionQueue.addOperation(operation)
    }
  }

  private func complete(_ outcome: Outcome, at index: Int) {
    guard scheduler.complete(index: index) else { return }
    slots[index] = .finished(outcome)
    advance()
  }

  private func unavailable(at index: Int) -> Outcome {
    let id = assets[index].localIdentifier
    let error = PhotoAssetClassificationError.imageUnavailable(assetId: id)
    return .failure(assetId: id, message: error.localizedDescription)
  }
}
