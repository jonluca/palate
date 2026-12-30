import Foundation

public enum PhotoAssetThumbnailError: Error, Equatable, LocalizedError, Sendable {
  case invalidURI(String)
  case invalidAssetIdentifier
  case invalidTarget(width: Double, height: Double, scale: Double)
  case targetTooLarge(width: Int, height: Int, maximumDimension: Int)
  case targetPixelCountTooLarge(width: Int, height: Int, maximumPixelCount: Int)
  case photoLibraryAccessRequired(status: Int)
  case assetNotFound(String)
  case requestCancelled(String)
  case imageUnavailable(String)
  case photoKitFailure(assetIdentifier: String, message: String)
  case cacheCleared

  public var code: String {
    switch self {
    case .invalidURI: "ERR_THUMBNAIL_INVALID_URI"
    case .invalidAssetIdentifier: "ERR_THUMBNAIL_INVALID_ASSET_ID"
    case .invalidTarget, .targetTooLarge, .targetPixelCountTooLarge: "ERR_THUMBNAIL_INVALID_TARGET"
    case .photoLibraryAccessRequired: "ERR_THUMBNAIL_PHOTOS_PERMISSION"
    case .assetNotFound: "ERR_THUMBNAIL_ASSET_NOT_FOUND"
    case .requestCancelled: "ERR_THUMBNAIL_CANCELLED"
    case .imageUnavailable: "ERR_THUMBNAIL_IMAGE_UNAVAILABLE"
    case .photoKitFailure: "ERR_THUMBNAIL_PHOTOKIT"
    case .cacheCleared: "ERR_THUMBNAIL_CACHE_CLEARED"
    }
  }

  public var errorDescription: String? {
    switch self {
    case .invalidURI(let uri):
      "The photo thumbnail URI is not a valid ph:// URI: \(uri)"
    case .invalidAssetIdentifier:
      "The photo thumbnail asset identifier must not be empty."
    case .invalidTarget(let width, let height, let scale):
      "Photo thumbnail dimensions and scale must be finite and greater than zero (width: \(width), height: \(height), scale: \(scale))."
    case .targetTooLarge(let width, let height, let maximumDimension):
      "Photo thumbnail target \(width)x\(height) exceeds the maximum dimension of \(maximumDimension) pixels."
    case .targetPixelCountTooLarge(let width, let height, let maximumPixelCount):
      "Photo thumbnail target \(width)x\(height) exceeds the maximum decoded pixel count of \(maximumPixelCount)."
    case .photoLibraryAccessRequired(let status):
      "Photo library read access is required to load thumbnails (authorization status: \(status))."
    case .assetNotFound(let assetIdentifier):
      "Photo asset \(assetIdentifier) was not found or is no longer accessible."
    case .requestCancelled(let assetIdentifier):
      "Photo thumbnail request for \(assetIdentifier) was cancelled."
    case .imageUnavailable(let assetIdentifier):
      "PhotoKit did not return a thumbnail for asset \(assetIdentifier)."
    case .photoKitFailure(let assetIdentifier, let message):
      "PhotoKit failed to load thumbnail \(assetIdentifier): \(message)"
    case .cacheCleared:
      "The photo thumbnail cache was cleared while the request was active."
    }
  }
}

public struct PhotoAssetThumbnailRetryPolicy: Sendable {
  private var retried = false

  public init() {}

  public mutating func consumeRetry(for error: PhotoAssetThumbnailError) -> Bool {
    guard !retried else { return false }
    switch error {
    case .requestCancelled, .imageUnavailable, .photoKitFailure:
      retried = true
      return true
    default: return false
    }
  }

  public mutating func reset() { retried = false }
}
