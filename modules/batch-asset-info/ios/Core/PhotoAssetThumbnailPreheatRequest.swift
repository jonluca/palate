public struct PhotoAssetThumbnailPreheatRequest: Equatable, Sendable {
  public static let maximumPayloadSize = 64

  public let scopeID: String
  public let keys: [PhotoAssetThumbnailRequestKey]

  public init?(scopeID: String, uris: [String], pixelWidth: Int, pixelHeight: Int) {
    guard !scopeID.isEmpty,
      let target = try? PhotoAssetThumbnailTarget(pixelWidth: pixelWidth, pixelHeight: pixelHeight)
    else { return nil }

    self.scopeID = scopeID
    var seen = Set<String>()
    keys = uris.prefix(Self.maximumPayloadSize).compactMap { uri in
      guard let id = PhotoAssetURI.localIdentifier(from: uri), seen.insert(id).inserted else { return nil }
      return try? PhotoAssetThumbnailRequestKey(assetIdentifier: id, target: target)
    }
  }
}
