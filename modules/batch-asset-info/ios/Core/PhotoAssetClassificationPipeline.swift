import Foundation
import Photos

public final class PhotoAssetClassificationPipeline: @unchecked Sendable {
  private let imageManager = PHCachingImageManager()
  private let visionQueue = OperationQueue()
  private let coordinator = PhotoAssetClassificationPipelineCoordinator.shared
  private let lifecycleLock = NSLock()
  private var sessions: [UUID: PhotoAssetClassificationPipelineSession] = [:]
  private var isShutdown = false

  public init() {
    visionQueue.name = "com.jonluca.palate.photo-classification-pipeline.vision"
    visionQueue.qualityOfService = .userInitiated
    // Vision and PhotoKit contend above two workers on Apple silicon.
    visionQueue.maxConcurrentOperationCount = min(max(ProcessInfo.processInfo.activeProcessorCount - 1, 1), 2)
  }

  deinit {
    shutdown()
  }

  public func classify(
    assets: [PHAsset],
    options: PhotoAssetClassificationOptions,
    completion: @escaping @Sendable ([PhotoAssetClassificationOutcome]) -> Void
  ) {
    let session = PhotoAssetClassificationPipelineSession(
      assets: assets,
      options: options,
      imageManager: imageManager,
      maximumInFlight: options.mode == .background ? 1 : 4,
      visionQueue: visionQueue,
      completion: completion,
      lifecycleCompletion: { [weak self, coordinator] sessionID in
        self?.removeSession(id: sessionID)
        coordinator.sessionDidFinish(id: sessionID)
      }
    )

    // Enqueue while registering so shutdown cannot overtake the last admission.
    let registered = lifecycleLock.withLock {
      guard !isShutdown else { return false }
      sessions[session.id] = session
      coordinator.enqueue(session)
      return true
    }
    if !registered { completion(assets.map { .cancelled(assetID: $0.localIdentifier) }) }
  }

  public func shutdown() {
    let owned = lifecycleLock.withLock {
      isShutdown = true
      defer { sessions.removeAll() }
      return sessions
    }
    guard !owned.isEmpty else { return }
    for session in owned.values { session.cancel() }
    coordinator.removePending(sessionIDs: Set(owned.keys))
  }

  private func removeSession(id: UUID) {
    _ = lifecycleLock.withLock { sessions.removeValue(forKey: id) }
  }
}
