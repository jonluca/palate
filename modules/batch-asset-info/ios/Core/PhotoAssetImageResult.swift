import Photos

struct PhotoAssetImageResult: @unchecked Sendable {
  let image: PhotoAssetThumbnailImage?
  let isDegraded: Bool
  let isCancelled: Bool
  let errorDescription: String?

  var isTerminal: Bool { !isDegraded || isCancelled || errorDescription != nil }

  func thumbnailEvent(for id: String) -> PhotoAssetThumbnailEvent? {
    if isCancelled { return .failure(.requestCancelled(id)) }
    if let errorDescription {
      return .failure(.photoKitFailure(assetIdentifier: id, message: errorDescription))
    }
    if let image { return .image(image, isDegraded: isDegraded) }
    return isDegraded ? nil : .failure(.imageUnavailable(id))
  }
}

extension PhotoAssetImageResult {
  init(image: PhotoAssetThumbnailImage?, info: [AnyHashable: Any]?) {
    self.init(
      image: image,
      isDegraded: info?[PHImageResultIsDegradedKey] as? Bool ?? false,
      isCancelled: info?[PHImageCancelledKey] as? Bool ?? false,
      errorDescription: (info?[PHImageErrorKey] as? Error)?.localizedDescription)
  }
}
