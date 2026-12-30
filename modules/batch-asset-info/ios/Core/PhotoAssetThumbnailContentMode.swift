import Photos

public enum PhotoAssetThumbnailContentMode: String, Hashable, Sendable {
  case aspectFill
  case aspectFit

  var photoKitValue: PHImageContentMode {
    self == .aspectFill ? .aspectFill : .aspectFit
  }
}
