import CoreLocation
import Photos

public struct PhotoAssetScanRecord: Sendable {
  public let id: String
  public let creationTime: Double?
  public let location: PhotoAssetLocation?
  public let mediaType: PhotoAssetMediaType
  public var uri: String { "ph://" + id }
  public var duration: Double? {
    guard case .video(let seconds) = mediaType else { return nil }
    return seconds
  }

  init(asset: PHAsset, id: String) throws {
    self.id = id
    mediaType = switch asset.mediaType {
    case .image: .photo
    case .video: .video(duration: asset.duration)
    default: throw PhotoAssetScanError.unsupportedMediaType(id: id, mediaType: asset.mediaType)
    }
    creationTime = asset.creationDate.map { $0.timeIntervalSince1970 * 1000 }
    location = asset.location.flatMap {
      PhotoAssetLocation(latitude: $0.coordinate.latitude, longitude: $0.coordinate.longitude)
    }
  }
}
