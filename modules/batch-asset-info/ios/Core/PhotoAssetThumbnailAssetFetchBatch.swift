struct PhotoAssetThumbnailAssetFetchBatch: Equatable, Sendable {
  let sequence: UInt64
  let cacheGeneration: UInt64
  let priority: PhotoAssetThumbnailAssetFetchPriority
  let identifiers: [String]
}
