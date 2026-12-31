struct PhotoAssetThumbnailPreheatBudget: Sendable {
  static let windowed = Self(maximumPixelCount: 4_194_304, maximumEstimatedByteCount: 16 * 1_024 * 1_024, maximumKeyCount: 24)
  static let unbounded = Self(maximumPixelCount: .max, maximumEstimatedByteCount: .max)

  let maximumPixelCount: UInt64
  let maximumEstimatedByteCount: UInt64
  var maximumKeyCount = Int.max

  /// First rendering per asset wins. Skip oversized candidates to allow smaller ones later.
  func select(_ candidates: [PhotoAssetThumbnailRequestKey]) -> [PhotoAssetThumbnailRequestKey] {
    var seen = Set<String>()
    var keys: [PhotoAssetThumbnailRequestKey] = []
    // Four bytes per pixel is an estimate, excluding PhotoKit overhead.
    var remaining = min(maximumPixelCount, maximumEstimatedByteCount / 4)
    for key in candidates {
      guard keys.count < maximumKeyCount, remaining > 0 else { break }
      let pixels = UInt64(key.target.pixelWidth * key.target.pixelHeight)
      guard seen.insert(key.assetIdentifier).inserted, pixels <= remaining else { continue }
      keys.append(key)
      remaining -= pixels
    }
    return keys
  }
}
