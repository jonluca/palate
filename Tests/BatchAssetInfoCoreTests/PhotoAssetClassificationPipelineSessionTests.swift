import Foundation
import Photos
import Testing

@testable import BatchAssetInfoCore

@Suite("Photo classification pipeline session")
struct PhotoAssetClassificationPipelineSessionTests {
  @Test(
    "Offline foreground and all background scans defer cloud-only previews",
    arguments: [PhotoAssetClassificationOptions.Mode.foreground, .background])
  func localOnlyRequests(_ mode: PhotoAssetClassificationOptions.Mode) throws {
    let manager = PausingImageManager()
    let finished = DispatchSemaphore(value: 0)
    let session = PhotoAssetClassificationPipelineSession(
      assets: [LocalAsset()],
      options: try .init(
        confidenceThreshold: 0.1, maximumLabelCount: 1, mode: mode,
        allowsNetworkAccess: mode == .background),
      imageManager: manager, maximumInFlight: 1, visionQueue: OperationQueue(),
      completion: { results in
        defer { finished.signal() }
        guard case .failure(let id, _) = results.first else {
          Issue.record("Expected an unavailable photo")
          return
        }
        #expect(id == "stub")
      },
      lifecycleCompletion: { _ in })
    defer { withExtendedLifetime(session) {} }
    session.start()
    #expect(finished.wait(timeout: .now() + 2) == .success)
    #expect(manager.requested == 1)
    #expect(manager.allowsNetwork == false)
  }

  @Test("Cancellation before coordinator start defers lifecycle completion", arguments: [0, 3])
  func cancellationBeforeStartDefersLifecycleCompletion(count: Int) throws {
    let stateQueue = DispatchQueue(
      label: "com.jonluca.palate.tests.photo-classification-pipeline.state"
    )
    let cancellationDrained = DispatchSemaphore(value: 0)
    let lifecycleCompleted = DispatchSemaphore(value: 0)
    let manager = PausingImageManager()
    let session = PhotoAssetClassificationPipelineSession(
      assets: Array(repeating: LocalAsset(), count: count),
      options: try PhotoAssetClassificationOptions(
        confidenceThreshold: 0.1,
        maximumLabelCount: 10
      ),
      imageManager: manager,
      maximumInFlight: 1,
      visionQueue: OperationQueue(),
      stateQueue: stateQueue,
      completion: { _ in },
      lifecycleCompletion: { _ in
        lifecycleCompleted.signal()
      }
    )

    session.cancel()
    stateQueue.async {
      cancellationDrained.signal()
    }

    #expect(cancellationDrained.wait(timeout: .now() + 1) == .success)
    #expect(lifecycleCompleted.wait(timeout: .now()) == .timedOut)

    session.start()

    #expect(lifecycleCompleted.wait(timeout: .now() + 1) == .success)
    #expect(manager.requested == 0)
  }

  @Test("Pausing inside the first request stops admission and cancels that request once")
  func cancelDuringAdmission() throws {
    let queue = DispatchQueue(label: "tests.classification.admission")
    let finished = DispatchSemaphore(value: 0)
    let manager = PausingImageManager()
    let session = PhotoAssetClassificationPipelineSession(
      assets: [LocalAsset(), LocalAsset(), LocalAsset()],
      options: try .init(confidenceThreshold: 0.1, maximumLabelCount: 1),
      imageManager: manager,
      maximumInFlight: 3, visionQueue: OperationQueue(), stateQueue: queue,
      completion: { _ in Issue.record("Cancelled session delivered results") },
      lifecycleCompletion: { _ in queue.async { finished.signal() } })
    manager.session = session
    session.start()
    #expect(finished.wait(timeout: .now() + 2) == .success)
    #expect(manager.requested == 1)
    #expect(manager.cancelled == [1])
  }

  @Test("An inline preview and duplicate terminal callbacks consume one slot per asset")
  func duplicateCallbacks() throws {
    let manager = PausingImageManager()
    let finished = DispatchSemaphore(value: 0)
    let session = PhotoAssetClassificationPipelineSession(
      assets: [LocalAsset(), LocalAsset()],
      options: try .init(confidenceThreshold: 0.1, maximumLabelCount: 1),
      imageManager: manager, maximumInFlight: 1, visionQueue: OperationQueue(),
      completion: { results in
        #expect(results.count == 2)
        for result in results {
          guard case .failure(_, let message) = result else {
            Issue.record("Expected an image failure")
            continue
          }
          #expect(message == URLError(.timedOut).localizedDescription)
        }
        finished.signal()
      },
      lifecycleCompletion: { _ in })
    defer { withExtendedLifetime(session) {} }
    session.start()
    #expect(finished.wait(timeout: .now() + 2) == .success)
    #expect(manager.requested == 2)
    #expect(manager.allowsNetwork == true)
    #expect(manager.options.count == 2)
    #expect(manager.options.first === manager.options.last)
    #expect(manager.options.first?.deliveryMode == .highQualityFormat)
    #expect(manager.options.first?.resizeMode == .fast)
    #expect(manager.cancelled.isEmpty)
  }

  private final class LocalAsset: PHAsset, @unchecked Sendable {
    override var localIdentifier: String { "stub" }
  }

  private final class PausingImageManager: PHCachingImageManager, @unchecked Sendable {
    weak var session: PhotoAssetClassificationPipelineSession?
    var requested: PHImageRequestID = 0
    var options: [PHImageRequestOptions] = []
    var allowsNetwork: Bool? { options.last?.isNetworkAccessAllowed }
    var cancelled: [PHImageRequestID] = []

    override func requestImage(
      for asset: PHAsset, targetSize: CGSize, contentMode: PHImageContentMode,
      options: PHImageRequestOptions?,
      resultHandler: @escaping (PhotoAssetThumbnailImage?, [AnyHashable: Any]?) -> Void
    ) -> PHImageRequestID {
      requested += 1
      if let options { self.options.append(options) }
      if let session {
        session.cancel()
      } else if allowsNetwork == false {
        resultHandler(nil, [PHImageResultIsInCloudKey: true, PHImageResultIsDegradedKey: true])
      } else {
        resultHandler(nil, [PHImageResultIsDegradedKey: true])
        resultHandler(nil, [PHImageErrorKey: URLError(.timedOut)])
        resultHandler(nil, [PHImageCancelledKey: true])
      }
      return requested
    }

    override func cancelImageRequest(_ requestID: PHImageRequestID) {
      cancelled.append(requestID)
    }
  }
}
