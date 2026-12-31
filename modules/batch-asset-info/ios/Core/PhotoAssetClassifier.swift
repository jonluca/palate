import Foundation
import Photos
import Vision

enum PhotoAssetClassifier {
  static let defaultTargetSize = CGSize(width: 299, height: 299)
  static func imageRequestOptions() -> PHImageRequestOptions {
    let options = PHImageRequestOptions()
    options.isNetworkAccessAllowed = true
    options.deliveryMode = .highQualityFormat
    options.resizeMode = .fast
    return options
  }

  static func classify(
    image: PhotoAssetThumbnailImage,
    assetId: String,
    options: PhotoAssetClassificationOptions
  ) -> Result<PhotoAssetClassification, Error> {
    guard let input = image.visionImageInput() else {
      return .failure(PhotoAssetClassificationError.imageUnavailable(assetId: assetId))
    }
    let request = VNClassifyImageRequest()
    #if targetEnvironment(simulator)
    // Revision 2 returns identical labels for unrelated simulator images. On revision 1,
    // setComputeDevice(.cpu, for: .main) still fails to create an inference context
    // on the simulator. This compatibility switch also selects CPU preprocessing.
    request.revision = VNClassifyImageRequestRevision1
    request.usesCPUOnly = true
    #endif
    let handler = VNImageRequestHandler(
      cgImage: input.image,
      orientation: input.orientation,
      options: [:]
    )

    do {
      try handler.perform([request])
      guard let observations = request.results else {
        return .failure(PhotoAssetClassificationError.noClassificationResults(assetId: assetId))
      }

      let labels = observations.lazy
        .filter { $0.confidence >= options.confidenceThreshold }
        .prefix(options.maximumLabelCount)
        .map { PhotoAssetClassificationLabel(identifier: $0.identifier, confidence: $0.confidence) }
      return .success(PhotoAssetClassification(assetId: assetId, labels: Array(labels)))
    } catch {
      return .failure(error)
    }
  }
}
