import Foundation
@preconcurrency import Photos

final class PhotoAssetClassificationPipelineSession: @unchecked Sendable {
  let id = UUID()

  private let assets: [PHAsset]
  private let options: PhotoAssetClassificationOptions
  private let imageManager: PHCachingImageManager
  private let classifier: PhotoAssetClassifier
  private var completion: (@Sendable ([PhotoAssetClassificationOutcome]) -> Void)?
  private let lifecycleCompletion: @Sendable (UUID) -> Void
  private let stateQueue: DispatchQueue
  private let visionQueue: OperationQueue
  private let cancellationLock = NSLock()
  private var cancellationRequested = false

  private struct ImageRequest {
    let id: PHImageRequestID
    let deadline: PhotoAssetClassificationImageRequestDeadline
  }

  private var outcomes: [PhotoAssetClassificationOutcome?]
  private var imageRequests: [Int: ImageRequest] = [:]
  private var visionOperations: [Int: PhotoAssetClassificationPipelineVisionOperation] = [:]
  private var scheduler: PhotoAssetClassificationPipelineScheduler
  private var didStart = false

  init(
    assets: [PHAsset],
    options: PhotoAssetClassificationOptions,
    imageManager: PHCachingImageManager,
    classifier: PhotoAssetClassifier,
    maximumInFlight: Int,
    visionQueue: OperationQueue,
    stateQueue: DispatchQueue = DispatchQueue(
      label: "com.jonluca.palate.photo-classification-pipeline.state",
      qos: .userInitiated
    ),
    completion: @escaping @Sendable ([PhotoAssetClassificationOutcome]) -> Void,
    lifecycleCompletion: @escaping @Sendable (UUID) -> Void
  ) {
    self.assets = assets
    self.options = options
    self.imageManager = imageManager
    self.classifier = classifier
    self.completion = completion
    self.lifecycleCompletion = lifecycleCompletion
    outcomes = Array(repeating: nil, count: assets.count)
    scheduler = PhotoAssetClassificationPipelineScheduler(
      itemCount: assets.count,
      maximumInFlight: maximumInFlight
    )

    self.visionQueue = visionQueue
    self.stateQueue = stateQueue
  }

  func start() {
    stateQueue.async { [self] in
      guard !didStart, completion != nil else {
        return
      }
      didStart = true
      guard !isCancellationRequested else {
        cancelOnStateQueue()
        return
      }
      fillAvailableSlots()
      finishIfNeeded()
    }
  }

  func cancel() {
    let first = cancellationLock.withLock {
      guard !cancellationRequested else { return false }
      cancellationRequested = true
      return true
    }
    if first { stateQueue.async { [self] in cancelOnStateQueue() } }
  }

  private func fillAvailableSlots() {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    for index in scheduler.fillAvailableSlots() {
      // Shutdown can arrive while a preceding PhotoKit request is being submitted.
      guard !isCancellationRequested else { return }
      requestImage(at: index)
    }
  }

  private func requestImage(at index: Int) {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    let requestID = imageManager.requestImage(
      for: assets[index],
      targetSize: PhotoAssetClassifier.defaultTargetSize,
      contentMode: .aspectFit,
      options: PhotoAssetClassifier.imageRequestOptions(synchronous: false)
    ) { [weak self] image, info in
      guard let self else {
        return
      }
      let result = PhotoAssetImageResult(image: image, info: info)
      self.stateQueue.async { [self] in
        self.handleImageResult(result, at: index)
      }
    }
    let deadline = PhotoAssetClassificationImageRequestDeadline(
      schedule: { delay, item in
        self.stateQueue.asyncAfter(deadline: .now() + delay, execute: item)
      },
      onTimeout: { [weak self] in
        self?.handleImageTimeout(at: index)
      }
    )
    imageRequests[index] = ImageRequest(id: requestID, deadline: deadline)
  }

  private func handleImageTimeout(at index: Int) {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard let request = imageRequests.removeValue(forKey: index) else { return }
    imageManager.cancelImageRequest(request.id)
    let id = assets[index].localIdentifier
    complete(.failure(
      assetId: id, message: PhotoAssetClassificationError.imageRequestTimedOut(assetId: id).localizedDescription),
      at: index)
  }

  private func handleImageResult(_ result: PhotoAssetImageResult, at index: Int) {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard !isCancellationRequested, imageRequests[index]?.deadline.receive(result) == true else { return }
    imageRequests.removeValue(forKey: index)
    let id = assets[index].localIdentifier
    if let error = result.errorDescription {
      complete(.failure(assetId: id, message: error), at: index)
      return
    }
    if result.isCancelled {
      complete(.cancelled(assetID: id), at: index)
      return
    }
    guard let image = result.image else {
      complete(unavailable(at: index), at: index)
      return
    }

    let operation = PhotoAssetClassificationPipelineVisionOperation(
      image: image,
      assetID: id,
      options: options,
      classifier: classifier
    )
    operation.completionBlock = { [weak self, weak operation] in
      guard let self, let operation else {
        return
      }
      stateQueue.async { [self] in
        self.handleVisionOperationCompletion(operation, at: index)
      }
    }
    visionOperations[index] = operation
    visionQueue.addOperation(operation)
  }

  private func handleVisionOperationCompletion(
    _ operation: PhotoAssetClassificationPipelineVisionOperation, at index: Int
  ) {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard visionOperations[index] === operation else { return }
    visionOperations.removeValue(forKey: index)
    let outcome = operation.isCancelled ? nil : operation.outcome
    complete(outcome ?? .cancelled(assetID: assets[index].localIdentifier), at: index)
  }

  private func complete(_ outcome: PhotoAssetClassificationOutcome, at index: Int) {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard scheduler.complete(index: index) else { return }
    outcomes[index] = outcome
    if !isCancellationRequested { fillAvailableSlots() }
    finishIfNeeded()
  }

  private func cancelOnStateQueue() {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    // A session can be cancelled after its pipeline registers it but before the global
    // coordinator admits it. Defer lifecycle completion until `start()` so the coordinator
    // cannot observe the finish before it has installed the session in its scheduler.
    guard didStart, completion != nil else {
      return
    }

    for request in imageRequests.values {
      request.deadline.cancel()
      imageManager.cancelImageRequest(request.id)
    }
    imageRequests.removeAll()
    scheduler.cancelUnstarted()
    for index in scheduler.activeIndices where visionOperations[index] == nil {
      scheduler.complete(index: index)
    }
    for operation in visionOperations.values { operation.cancel() }
    finishIfNeeded()
  }

  private func finishIfNeeded() {
    dispatchPrecondition(condition: .onQueue(stateQueue))
    guard scheduler.isComplete, let completion else { return }
    self.completion = nil
    lifecycleCompletion(id)
    guard !isCancellationRequested else { return }
    completion(outcomes.enumerated().map { index, outcome in
      outcome ?? unavailable(at: index)
    })
  }

  private var isCancellationRequested: Bool {
    cancellationLock.withLock { cancellationRequested }
  }

  private func unavailable(at index: Int) -> PhotoAssetClassificationOutcome {
    let id = assets[index].localIdentifier
    return .failure(assetId: id, message: PhotoAssetClassificationError.imageUnavailable(
      assetId: id).localizedDescription)
  }
}
