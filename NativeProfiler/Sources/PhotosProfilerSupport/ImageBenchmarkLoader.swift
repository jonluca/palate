import BatchAssetInfoCore

protocol ImageBenchmarkLoader: Sendable {
  func request(
    keys: [PhotoAssetThumbnailRequestKey],
    receive: @escaping @Sendable (InitialImageLoadEvent) -> Void
  ) -> [@Sendable () -> Void]
}
