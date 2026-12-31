public struct PhotoAssetClassificationOptions: Sendable {
  public enum Mode: Sendable {
    case foreground
    /// Process one local image at a time without asking Photos to download originals.
    case background
  }

  public let confidenceThreshold: Float
  public let maximumLabelCount: Int
  public let mode: Mode

  public init(confidenceThreshold: Float, maximumLabelCount: Int, mode: Mode = .foreground) throws {
    guard confidenceThreshold.isFinite, (0...1).contains(confidenceThreshold) else {
      throw PhotoAssetClassificationError.invalidConfidenceThreshold(confidenceThreshold)
    }
    guard (0...1_000).contains(maximumLabelCount) else {
      throw PhotoAssetClassificationError.invalidMaximumLabelCount(maximumLabelCount)
    }

    self.confidenceThreshold = confidenceThreshold
    self.maximumLabelCount = maximumLabelCount
    self.mode = mode
  }
}
