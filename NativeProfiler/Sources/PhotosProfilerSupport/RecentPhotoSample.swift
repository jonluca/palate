import BatchAssetInfoCore
@preconcurrency import Photos

struct RecentPhotoSample {
  let assets: [ProfileAsset]
  let availableImageCount: Int
  let availableVideoCount: Int

  var imagesOnlyLimitation: String? {
    availableVideoCount == 0
      ? "This Photos library exposed no eligible videos, so the run is images-only."
      : nil
  }

  init(limit: Int, videoStride: Int, firstVideo: Int) {
    let images = Self.recent(.image)
    let videos = Self.recent(.video)
    availableImageCount = images.count
    availableVideoCount = videos.count
    // Resolve only the identifiers used by the interleaved sample.
    assets = Self.interleave(
      images: (0..<images.count).lazy.map { images.object(at: $0).localIdentifier },
      videos: (0..<videos.count).lazy.map { videos.object(at: $0).localIdentifier },
      limit: limit, videoStride: videoStride, firstVideo: firstVideo)
  }

  static func initialImages(_ arguments: ProfilerArguments, preheat: Bool) throws
    -> (InitialImageSamplePlan, PhotoAssetThumbnailTarget, Int)
  {
    let counts = arguments.initialImageCounts
    let iterations = arguments.initialImageIterations
    let required = try InitialImageSamplePlan.requiredIdentifierCount(
      preheat: preheat, imageCounts: counts, iterations: iterations)
    try Task.checkCancellation()
    let images = recent(.image)
    guard required <= images.count else {
      throw InitialImageBenchmarkError.insufficientImageAssets(required: required, available: images.count)
    }
    let plan = try InitialImageSamplePlan(
      preheat: preheat, identifiers: (0..<required).map { images.object(at: $0).localIdentifier },
      imageCounts: counts, iterations: iterations)
    let target = try PhotoAssetThumbnailTarget(
      pixelWidth: arguments.initialImagePixelWidth, pixelHeight: arguments.initialImagePixelHeight)
    return (plan, target, images.count)
  }

  static func interleave(
    images: some Collection<String>, videos: some Collection<String>,
    limit: Int, videoStride: Int, firstVideo: Int
  ) -> [ProfileAsset] {
    guard limit > 0 else { return [] }
    let imageCount = min(images.count, limit)
    let count = imageCount + min(videos.count, limit - imageCount)
    let offset = min(firstVideo, limit - 1)
    var image = images.startIndex
    var video = videos.startIndex
    var result: [ProfileAsset] = []
    result.reserveCapacity(count)
    for index in 0..<count {
      if video != videos.endIndex && (index % videoStride == offset || image == images.endIndex) {
        result.append(ProfileAsset(identifier: videos[video], mediaType: .video))
        videos.formIndex(after: &video)
      } else {
        result.append(ProfileAsset(identifier: images[image], mediaType: .image))
        images.formIndex(after: &image)
      }
    }
    return result
  }

  private static func recent(_ type: PHAssetMediaType) -> PHFetchResult<PHAsset> {
    let options = PHFetchOptions()
    options.sortDescriptors = [NSSortDescriptor(key: #keyPath(PHAsset.creationDate), ascending: false)]
    options.includeAssetSourceTypes = .typeUserLibrary
    options.includeAllBurstAssets = false
    options.includeHiddenAssets = false
    return PHAsset.fetchAssets(with: type, options: options)
  }
}
