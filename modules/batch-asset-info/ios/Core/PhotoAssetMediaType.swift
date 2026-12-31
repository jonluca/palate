public enum PhotoAssetMediaType: Sendable {
  case photo
  case video(duration: Double)

  public var rawValue: String {
    switch self {
    case .photo: "photo"
    case .video: "video"
    }
  }
}
