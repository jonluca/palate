import CoreLocation
import Photos

public struct PhotoAssetScanRecord: Sendable {
  public let id: String
  public let uri: String
  public let creationTime: Double?
  public let latitude: Double?
  public let longitude: Double?
  public let mediaType: PhotoAssetMediaType
  public let duration: Double?

  // The scanning path only needs these fields. Avoid loading pixel dimensions,
  // modification time, altitude and motion data for every asset in the library.
  package init(asset: PHAsset, identifier: String? = nil) throws {
    id = identifier ?? asset.localIdentifier
    mediaType = PhotoAssetMediaType(asset.mediaType)
    guard mediaType == .photo || mediaType == .video else {
      throw PhotoAssetScanError.unsupportedMediaType(id: id, mediaType: mediaType)
    }

    uri = PhotoAssetURI.schemePrefix + id
    creationTime = asset.creationDate.map { $0.timeIntervalSince1970 * 1000 }
    duration = mediaType == .video ? asset.duration : nil
    if let coordinate = asset.location?.coordinate, CLLocationCoordinate2DIsValid(coordinate) {
      latitude = coordinate.latitude
      longitude = coordinate.longitude
    } else {
      latitude = nil
      longitude = nil
    }
  }
}
