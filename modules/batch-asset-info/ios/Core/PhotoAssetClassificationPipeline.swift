import Foundation
import Photos

final class PhotoAssetClassificationLifecycleGate: @unchecked Sendable {
  private let condition = NSCondition()
  private var isDestroyed = false
  private var activeAdmissionCount = 0

  func admit() -> Bool {
    condition.withLock { !isDestroyed }
  }

  @discardableResult
  func performIfActive<Result>(_ operation: () throws -> Result) rethrows -> Result? {
    condition.lock()
    guard !isDestroyed else {
      condition.unlock()
      return nil
    }
    activeAdmissionCount += 1
    condition.unlock()

    defer {
      condition.lock()
      activeAdmissionCount -= 1
      if isDestroyed, activeAdmissionCount == 0 {
        condition.broadcast()
      }
      condition.unlock()
    }
    return try operation()
  }

  func destroy() {
    condition.lock()
    isDestroyed = true
    while activeAdmissionCount > 0 {
      condition.wait()
    }
    condition.unlock()
  }
}

struct PhotoAssetClassificationRuntimeConfiguration: Equatable, Sendable {
  enum PageOrchestrationStrategy: String, Equatable, Sendable {
    case serial
    case lookahead
  }

  enum ResultTransport: String, Equatable, Sendable {
    case legacy
    case packedV1 = "packed-v1"
  }

  static let visionConcurrencyEnvironmentKey = "PALATE_VISION_CONCURRENCY"
  static let pipelineDepthEnvironmentKey = "PALATE_VISION_PIPELINE_DEPTH"
  static let resultPageSizeEnvironmentKey = "PALATE_VISION_RESULT_PAGE_SIZE"
  static let resultTransportEnvironmentKey = "PALATE_VISION_RESULT_TRANSPORT"
  static let pageOrchestrationStrategyEnvironmentKey =
    "PALATE_VISION_PAGE_ORCHESTRATION_STRATEGY"
  static let defaultResultPageSize = 1_000
  static let maximumVisionConcurrency = 16
  static let maximumPipelineDepth = 64
  static let maximumResultPageSize = 2_000

  let visionConcurrency: Int
  let pipelineMaximumInFlight: Int
  let resultPageSize: Int
  let resultTransport: ResultTransport
  let pageOrchestrationStrategy: PageOrchestrationStrategy

  static func resolve(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Self {
    func positive(_ key: String, maximum: Int, fallback: Int) -> Int {
      guard let value = environment[key].flatMap(Int.init), (1...maximum).contains(value) else {
        return fallback
      }
      return value
    }

    return Self(
      visionConcurrency: positive(
        visionConcurrencyEnvironmentKey, maximum: maximumVisionConcurrency,
        fallback: PhotoAssetClassifier.recommendedConcurrency),
      pipelineMaximumInFlight: positive(
        pipelineDepthEnvironmentKey, maximum: maximumPipelineDepth,
        fallback: PhotoAssetClassificationPipeline.defaultMaximumInFlight),
      resultPageSize: positive(
        resultPageSizeEnvironmentKey, maximum: maximumResultPageSize, fallback: defaultResultPageSize),
      resultTransport: environment[resultTransportEnvironmentKey].flatMap(ResultTransport.init(rawValue:)) ?? .legacy,
      pageOrchestrationStrategy: environment[pageOrchestrationStrategyEnvironmentKey]
        .flatMap(PageOrchestrationStrategy.init(rawValue:)) ?? .lookahead)
  }
}

public final class PhotoAssetClassificationPipeline: @unchecked Sendable {
  public static let defaultMaximumInFlight = 4

  private let imageManager: PHCachingImageManager
  private let classifier: PhotoAssetClassifier
  private let maximumInFlight: Int
  private let visionQueue: OperationQueue
  private let coordinator = PhotoAssetClassificationPipelineCoordinator.shared
  private let lifecycleLock = NSLock()
  private var sessions: [UUID: PhotoAssetClassificationPipelineSession] = [:]
  private var isShutdown = false

  public convenience init(
    imageManager: PHCachingImageManager = PHCachingImageManager(),
    maximumInFlight: Int = PhotoAssetClassificationPipeline.defaultMaximumInFlight,
    visionConcurrency: Int = PhotoAssetClassifier.recommendedConcurrency
  ) {
    precondition(visionConcurrency > 0, "Photo classification visionConcurrency must be positive")
    let queue = OperationQueue()
    queue.name = "com.jonluca.palate.photo-classification-pipeline.vision"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = visionConcurrency
    self.init(
      imageManager: imageManager,
      maximumInFlight: maximumInFlight,
      visionQueue: queue
    )
  }

  public init(
    imageManager: PHCachingImageManager = PHCachingImageManager(),
    maximumInFlight: Int = PhotoAssetClassificationPipeline.defaultMaximumInFlight,
    visionQueue: OperationQueue
  ) {
    precondition(maximumInFlight > 0, "Photo classification maximumInFlight must be positive")
    self.imageManager = imageManager
    classifier = PhotoAssetClassifier(imageManager: imageManager)
    self.maximumInFlight = maximumInFlight
    self.visionQueue = visionQueue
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
      classifier: classifier,
      maximumInFlight: maximumInFlight,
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
    if !registered { completion(Self.cancelledOutcomes(for: assets)) }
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

  private static func cancelledOutcomes(for assets: [PHAsset])
    -> [PhotoAssetClassificationOutcome]
  {
    assets.map { .cancelled(assetID: $0.localIdentifier) }
  }
}
