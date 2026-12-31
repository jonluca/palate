import Photos

/// Decode PhotoKit's untyped callback once. An error or cancellation is terminal
/// even when the callback also carries the degraded flag.
enum PhotoAssetImageResult: @unchecked Sendable {
  case preview(PhotoAssetThumbnailImage?)
  case image(PhotoAssetThumbnailImage)
  case cancelled
  case failed(String)
  case unavailable

  init(image: PhotoAssetThumbnailImage?, info: [AnyHashable: Any]?) {
    if info?[PHImageCancelledKey] as? Bool == true { self = .cancelled }
    else if let error = info?[PHImageErrorKey] as? Error { self = .failed(error.localizedDescription) }
    else if info?[PHImageResultIsDegradedKey] as? Bool == true { self = .preview(image) }
    else { self = image.map(Self.image) ?? .unavailable }
  }

  var isTerminal: Bool {
    if case .preview = self { return false }
    return true
  }

  func thumbnailEvent(for id: String) -> PhotoAssetThumbnailEvent? {
    switch self {
    case .preview(let image): image.map { .image($0, isDegraded: true) }
    case .image(let image): .image(image, isDegraded: false)
    case .cancelled: .failure(.requestCancelled(id))
    case .failed(let reason): .failure(.photoKitFailure(assetIdentifier: id, message: reason))
    case .unavailable: .failure(.imageUnavailable(id))
    }
  }
}
