import Photos

/// Mutable only on the thumbnail store's state queue.
final class PhotoAssetThumbnailRequestEntry {
  enum Phase {
    case pending
    case waitingForAsset
    case requesting(PHImageRequestID)
  }

  let id = UUID()
  var subscribers: [UUID: PhotoAssetThumbnailSubscriber] = [:]
  var phase: Phase = .pending
  var latestDegradedImage: PhotoAssetThumbnailImage?

  func acceptsImageResult(from entryId: UUID) -> Bool {
    id == entryId
  }

  func deliver(_ event: PhotoAssetThumbnailEvent) {
    for subscriber in subscribers.values { subscriber.deliver(event) }
  }
}
