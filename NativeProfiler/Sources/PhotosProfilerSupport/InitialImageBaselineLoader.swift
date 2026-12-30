import BatchAssetInfoCore
import Foundation
@preconcurrency import Photos

final class InitialImageBaselineLoader: ImageBenchmarkLoader, @unchecked Sendable {
  private let imageManager = PHImageManager.default()
  private let fetchQueue = DispatchQueue(
    label: "com.jonluca.palate.photos-profiler.initial-images.baseline",
    qos: .userInitiated,
    attributes: .concurrent
  )
  private let callbackQueue: DispatchQueue

  init(callbackQueue: DispatchQueue) {
    self.callbackQueue = callbackQueue
  }

  func request(
    keys: [PhotoAssetThumbnailRequestKey],
    receive: @escaping @Sendable (InitialImageLoadEvent) -> Void
  ) -> [@Sendable () -> Void] {
    keys.map { key in
      let token = InitialImageBaselineRequestToken(imageManager: imageManager)
      let identifier = key.assetIdentifier
      fetchQueue.async { [self] in
        @Sendable func deliver(_ event: InitialImageLoadEvent) {
          callbackQueue.async {
            if !token.isCancelled { receive(event) }
          }
        }
        guard !token.isCancelled else { return }
        let assets = PHAsset.fetchAssets(withLocalIdentifiers: [identifier], options: nil)
        guard let asset = assets.firstObject else {
          deliver(.failure(identifier: identifier, code: "ASSET_NOT_FOUND"))
          return
        }
        guard !token.isCancelled else { return }

        let options = PHImageRequestOptions()
        options.version = .current
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true
        let id = imageManager.requestImage(
          for: asset, targetSize: Self.expoCoverTarget(for: asset, container: key.target),
          contentMode: .aspectFit, options: options
        ) { image, info in
          guard !token.isCancelled else { return }
          if info?[PHImageCancelledKey] as? Bool == true {
            deliver(.failure(identifier: identifier, code: "CANCELLED"))
          } else if info?[PHImageErrorKey] is Error {
            deliver(.failure(identifier: identifier, code: "PHOTOKIT_ERROR"))
          } else if let image {
            let size = InitialImagePixelSize.read(image)
            deliver(.image(
              identifier: identifier, pixelWidth: size.width, pixelHeight: size.height,
              isDegraded: info?[PHImageResultIsDegradedKey] as? Bool ?? false))
          } else if info?[PHImageResultIsDegradedKey] as? Bool != true {
            let inCloud = info?[PHImageResultIsInCloudKey] as? Bool == true
            deliver(.failure(identifier: identifier, code: inCloud ? "ICLOUD_UNAVAILABLE" : "IMAGE_UNAVAILABLE"))
          }
        }
        token.assign(id)
      }
      return { token.cancel() }
    }
  }

  private static func expoCoverTarget(
    for asset: PHAsset,
    container: PhotoAssetThumbnailTarget
  ) -> CGSize {
    let sourceWidth = max(1, asset.pixelWidth)
    let sourceHeight = max(1, asset.pixelHeight)
    let ratio = max(
      Double(container.pixelWidth) / Double(sourceWidth),
      Double(container.pixelHeight) / Double(sourceHeight)
    )
    return CGSize(
      width: (Double(sourceWidth) * ratio).rounded(.up),
      height: (Double(sourceHeight) * ratio).rounded(.up)
    )
  }
}
