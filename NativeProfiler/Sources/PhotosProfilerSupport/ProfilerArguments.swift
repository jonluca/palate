import BatchAssetInfoCore
import ProfilerCore

public struct ProfilerArguments: Equatable, Sendable {
  public static let maximumBatchSize = PhotoAssetScanSession.maximumPageSize
  public static let defaultBatchSizes = [2_000, 500, 250]
  public static let maximumInitialImageCount = 500
  public static let defaultInitialImageCounts = [9, 24]
  public static let defaultInitialImagePixelWidth = 384
  public static let defaultInitialImagePixelHeight = 480
  public static let defaultInitialImageIterations = 4
  public static let defaultInitialImageTimeoutMilliseconds = 30_000
  public static let defaultThumbnailScrollVisibleRowCount = 4
  public static let defaultThumbnailScrollAheadRowCount = 3
  public static let defaultThumbnailScrollBehindRowCount = 1
  public static let defaultThumbnailScrollFlingTransitionCount = 4
  public static let defaultThumbnailScrollPixelWidth = 480
  public static let defaultThumbnailScrollPixelHeight = 480
  public static let defaultThumbnailScrollIterations = 4
  public static let defaultThumbnailScrollTimeoutMilliseconds = 30_000
  public static let defaultThumbnailScrollRssSampleIntervalMilliseconds = 5
  public static let maximumThumbnailScrollRowCount = 16
  public static let maximumThumbnailScrollFlingTransitionCount = 8
  public static let maximumThumbnailScrollRssSampleIntervalMilliseconds = 1_000
  public static let defaultPreviewCardVisibleCount = 4
  public static let defaultPreviewCardPixelWidth = 1_200
  public static let defaultPreviewCardPixelHeight = 320
  public static let defaultPreviewCardIterations = 12
  public static let defaultPreviewCardTimeoutMilliseconds = 30_000
  public static let defaultPreviewCardRssSampleIntervalMilliseconds = 5
  public static let maximumPreviewCardVisibleCount = 32
  public static let maximumPreviewCardRssSampleIntervalMilliseconds = 1_000
  public static let defaultAuthorizationTimeoutMilliseconds = 30_000
  public static let maximumAuthorizationTimeoutMilliseconds = 300_000

  public let mode: ProfilerMode
  public let batchSizes: [Int]
  public let iterations: Int
  public let warmupIterations: Int
  public let maximumAssetCount: Int?
  public let visionSampleCount: Int
  public let visionConcurrency: Int
  public let visionPipelineMaximumInFlight: Int
  public let visionPipelineFirst: Bool
  public let authorizationTimeoutMilliseconds: Int
  public let initialImageCounts: [Int]
  public let initialImagePixelWidth: Int
  public let initialImagePixelHeight: Int
  public let initialImageIterations: Int
  public let initialImageTimeoutMilliseconds: Int
  public let thumbnailScrollVisibleRowCount: Int
  public let thumbnailScrollAheadRowCount: Int
  public let thumbnailScrollBehindRowCount: Int
  public let thumbnailScrollFlingTransitionCount: Int
  public let thumbnailScrollPixelWidth: Int
  public let thumbnailScrollPixelHeight: Int
  public let thumbnailScrollIterations: Int
  public let thumbnailScrollTimeoutMilliseconds: Int
  public let thumbnailScrollRssSampleIntervalMilliseconds: Int
  public let previewCardVisibleCount: Int
  public let previewCardPixelWidth: Int
  public let previewCardPixelHeight: Int
  public let previewCardIterations: Int
  public let previewCardTimeoutMilliseconds: Int
  public let previewCardRssSampleIntervalMilliseconds: Int
  public let showHelp: Bool

  public init(
    mode: ProfilerMode = .photos,
    batchSizes: [Int] = Self.defaultBatchSizes,
    iterations: Int = 5,
    warmupIterations: Int = 1,
    maximumAssetCount: Int? = nil,
    visionSampleCount: Int = 0,
    visionConcurrency: Int = PhotoAssetClassifier.recommendedConcurrency,
    visionPipelineMaximumInFlight: Int = PhotoAssetClassificationPipeline.defaultMaximumInFlight,
    visionPipelineFirst: Bool = false,
    authorizationTimeoutMilliseconds: Int = Self.defaultAuthorizationTimeoutMilliseconds,
    initialImageCounts: [Int] = Self.defaultInitialImageCounts,
    initialImagePixelWidth: Int = Self.defaultInitialImagePixelWidth,
    initialImagePixelHeight: Int = Self.defaultInitialImagePixelHeight,
    initialImageIterations: Int = Self.defaultInitialImageIterations,
    initialImageTimeoutMilliseconds: Int = Self.defaultInitialImageTimeoutMilliseconds,
    thumbnailScrollVisibleRowCount: Int = Self.defaultThumbnailScrollVisibleRowCount,
    thumbnailScrollAheadRowCount: Int = Self.defaultThumbnailScrollAheadRowCount,
    thumbnailScrollBehindRowCount: Int = Self.defaultThumbnailScrollBehindRowCount,
    thumbnailScrollFlingTransitionCount: Int = Self.defaultThumbnailScrollFlingTransitionCount,
    thumbnailScrollPixelWidth: Int = Self.defaultThumbnailScrollPixelWidth,
    thumbnailScrollPixelHeight: Int = Self.defaultThumbnailScrollPixelHeight,
    thumbnailScrollIterations: Int = Self.defaultThumbnailScrollIterations,
    thumbnailScrollTimeoutMilliseconds: Int = Self.defaultThumbnailScrollTimeoutMilliseconds,
    thumbnailScrollRssSampleIntervalMilliseconds: Int = Self
      .defaultThumbnailScrollRssSampleIntervalMilliseconds,
    previewCardVisibleCount: Int = Self.defaultPreviewCardVisibleCount,
    previewCardPixelWidth: Int = Self.defaultPreviewCardPixelWidth,
    previewCardPixelHeight: Int = Self.defaultPreviewCardPixelHeight,
    previewCardIterations: Int = Self.defaultPreviewCardIterations,
    previewCardTimeoutMilliseconds: Int = Self.defaultPreviewCardTimeoutMilliseconds,
    previewCardRssSampleIntervalMilliseconds: Int = Self
      .defaultPreviewCardRssSampleIntervalMilliseconds,
    showHelp: Bool = false
  ) throws {
    guard !batchSizes.isEmpty else {
      throw ProfilerArgumentsError.emptyBatchSizes
    }
    guard batchSizes.allSatisfy({ (1...Self.maximumBatchSize).contains($0) }) else {
      throw ProfilerArgumentsError.batchSizeOutOfRange(maximum: Self.maximumBatchSize)
    }
    guard iterations > 0 else {
      throw ProfilerArgumentsError.nonPositiveValue(option: "--iterations")
    }
    guard warmupIterations >= 0 else {
      throw ProfilerArgumentsError.negativeValue(option: "--warmup")
    }
    guard iterations <= Int.max / MemoryLayout<Double>.stride else {
      throw ProfilerArgumentsError.valueOutOfRange(option: "--iterations", maximum: Int.max / MemoryLayout<Double>.stride)
    }
    guard warmupIterations <= Int.max - iterations else {
      throw ProfilerArgumentsError.valueOutOfRange(option: "--warmup", maximum: Int.max - iterations)
    }
    if let maximumAssetCount, maximumAssetCount <= 0 {
      throw ProfilerArgumentsError.nonPositiveValue(option: "--max-assets")
    }
    guard visionSampleCount >= 0 else {
      throw ProfilerArgumentsError.negativeValue(option: "--vision-sample")
    }
    guard visionSampleCount == 0 || iterations.isMultiple(of: 2) else {
      throw ProfilerArgumentsError.visionIterationsMustBeEven
    }
    guard visionConcurrency > 0 else {
      throw ProfilerArgumentsError.nonPositiveValue(option: "--vision-concurrency")
    }
    guard visionPipelineMaximumInFlight > 0 else {
      throw ProfilerArgumentsError.nonPositiveValue(option: "--vision-pipeline-depth")
    }
    guard authorizationTimeoutMilliseconds > 0 else {
      throw ProfilerArgumentsError.nonPositiveValue(option: "--authorization-timeout-ms")
    }
    guard authorizationTimeoutMilliseconds <= Self.maximumAuthorizationTimeoutMilliseconds else {
      throw ProfilerArgumentsError.authorizationTimeoutOutOfRange(
        maximumMilliseconds: Self.maximumAuthorizationTimeoutMilliseconds
      )
    }
    guard !initialImageCounts.isEmpty else {
      throw ProfilerArgumentsError.emptyImageCounts
    }
    guard initialImageCounts.allSatisfy({ (1...Self.maximumInitialImageCount).contains($0) }) else {
      throw ProfilerArgumentsError.imageCountOutOfRange(maximum: Self.maximumInitialImageCount)
    }
    for (width, height) in [
      (initialImagePixelWidth, initialImagePixelHeight),
      (thumbnailScrollPixelWidth, thumbnailScrollPixelHeight),
      (previewCardPixelWidth, previewCardPixelHeight),
    ] {
      guard (try? PhotoAssetThumbnailTarget(pixelWidth: width, pixelHeight: height)) != nil else {
        throw ProfilerArgumentsError.imageDimensionOutOfRange(maximum: PhotoAssetThumbnailTarget.maximumDimension)
      }
    }
    for (option, value) in [
      ("--image-iterations", initialImageIterations), ("--image-timeout-ms", initialImageTimeoutMilliseconds),
      ("--scroll-iterations", thumbnailScrollIterations), ("--scroll-timeout-ms", thumbnailScrollTimeoutMilliseconds),
      ("--preview-iterations", previewCardIterations), ("--preview-timeout-ms", previewCardTimeoutMilliseconds),
    ] {
      guard value > 0 else { throw ProfilerArgumentsError.nonPositiveValue(option: option) }
    }
    guard initialImageIterations.isMultiple(of: 2) else {
      throw ProfilerArgumentsError.imageIterationsMustBeEven
    }
    guard mode != .initialImagePreheat || initialImageIterations.isMultiple(of: 4) else {
      throw ProfilerArgumentsError.imagePreheatIterationsMustBeMultipleOfFour
    }
    guard thumbnailScrollIterations.isMultiple(of: 4) else {
      throw ProfilerArgumentsError.thumbnailScrollIterationsMustBeMultipleOfFour
    }
    guard previewCardIterations.isMultiple(of: 12) else {
      throw ProfilerArgumentsError.previewCardIterationsMustBeMultipleOfTwelve
    }
    for (option, value) in [
      ("--image-timeout-ms", initialImageTimeoutMilliseconds),
      ("--scroll-timeout-ms", thumbnailScrollTimeoutMilliseconds),
      ("--preview-timeout-ms", previewCardTimeoutMilliseconds),
    ] where value > Int.max / 1_000_000 {
      throw ProfilerArgumentsError.valueOutOfRange(option: option, maximum: Int.max / 1_000_000)
    }
    for (option, value, limit) in [
      ("--scroll-visible-rows", thumbnailScrollVisibleRowCount, Self.maximumThumbnailScrollRowCount),
      ("--scroll-ahead-rows", thumbnailScrollAheadRowCount, Self.maximumThumbnailScrollRowCount),
      ("--scroll-behind-rows", thumbnailScrollBehindRowCount, Self.maximumThumbnailScrollRowCount),
      ("--scroll-fling-windows", thumbnailScrollFlingTransitionCount, Self.maximumThumbnailScrollFlingTransitionCount),
      ("--scroll-rss-sample-ms", thumbnailScrollRssSampleIntervalMilliseconds, Self.maximumThumbnailScrollRssSampleIntervalMilliseconds),
      ("--preview-visible-cards", previewCardVisibleCount, Self.maximumPreviewCardVisibleCount),
      ("--preview-rss-sample-ms", previewCardRssSampleIntervalMilliseconds, Self.maximumPreviewCardRssSampleIntervalMilliseconds),
    ] {
      guard (1...limit).contains(value) else {
        throw ProfilerArgumentsError.valueOutOfRange(option: option, maximum: limit)
      }
    }

    self.mode = mode
    self.batchSizes = Self.uniqued(batchSizes)
    self.iterations = iterations
    self.warmupIterations = warmupIterations
    self.maximumAssetCount = maximumAssetCount
    self.visionSampleCount = visionSampleCount
    self.visionConcurrency = visionConcurrency
    self.visionPipelineMaximumInFlight = visionPipelineMaximumInFlight
    self.visionPipelineFirst = visionPipelineFirst
    self.authorizationTimeoutMilliseconds = authorizationTimeoutMilliseconds
    self.initialImageCounts = Self.uniqued(initialImageCounts)
    self.initialImagePixelWidth = initialImagePixelWidth
    self.initialImagePixelHeight = initialImagePixelHeight
    self.initialImageIterations = initialImageIterations
    self.initialImageTimeoutMilliseconds = initialImageTimeoutMilliseconds
    self.thumbnailScrollVisibleRowCount = thumbnailScrollVisibleRowCount
    self.thumbnailScrollAheadRowCount = thumbnailScrollAheadRowCount
    self.thumbnailScrollBehindRowCount = thumbnailScrollBehindRowCount
    self.thumbnailScrollFlingTransitionCount = thumbnailScrollFlingTransitionCount
    self.thumbnailScrollPixelWidth = thumbnailScrollPixelWidth
    self.thumbnailScrollPixelHeight = thumbnailScrollPixelHeight
    self.thumbnailScrollIterations = thumbnailScrollIterations
    self.thumbnailScrollTimeoutMilliseconds = thumbnailScrollTimeoutMilliseconds
    self.thumbnailScrollRssSampleIntervalMilliseconds =
      thumbnailScrollRssSampleIntervalMilliseconds
    self.previewCardVisibleCount = previewCardVisibleCount
    self.previewCardPixelWidth = previewCardPixelWidth
    self.previewCardPixelHeight = previewCardPixelHeight
    self.previewCardIterations = previewCardIterations
    self.previewCardTimeoutMilliseconds = previewCardTimeoutMilliseconds
    self.previewCardRssSampleIntervalMilliseconds = previewCardRssSampleIntervalMilliseconds
    self.showHelp = showHelp
  }

  public init(commandLineArguments: [String]) throws {
    let options = try ProfilerOptions<ProfilerArgumentsError>(
      commandLineArguments, integers: [
        "--iterations", "--warmup", "--max-assets", "--vision-sample", "--vision-concurrency",
        "--vision-pipeline-depth", "--authorization-timeout-ms", "--image-width", "--image-height",
        "--image-iterations", "--image-timeout-ms", "--scroll-visible-rows", "--scroll-ahead-rows",
        "--scroll-behind-rows", "--scroll-fling-windows", "--scroll-width", "--scroll-height",
        "--scroll-iterations", "--scroll-timeout-ms", "--scroll-rss-sample-ms",
        "--preview-visible-cards", "--preview-width", "--preview-height", "--preview-iterations",
        "--preview-timeout-ms", "--preview-rss-sample-ms",
      ], strings: ["--mode", "--batch-sizes", "--image-counts"], flags: ["--vision-pipeline-first"])
    let name = options.strings["--mode"] ?? ProfilerMode.photos.rawValue
    guard let mode = ProfilerMode(rawValue: name) else { throw ProfilerArgumentsError.invalidMode(name) }

    func list(_ option: String, _ fallback: [Int], _ invalid: (String) -> ProfilerArgumentsError) throws -> [Int] {
      guard let raw = options.strings[option] else { return fallback }
      return try raw.split(separator: ",", omittingEmptySubsequences: false).map { component in
        guard let value = Int(component) else { throw invalid(raw) }
        return value
      }
    }

    try self.init(
      mode: mode,
      batchSizes: try list("--batch-sizes", Self.defaultBatchSizes, ProfilerArgumentsError.invalidBatchSizes),
      iterations: options.integers["--iterations"] ?? 5,
      warmupIterations: options.integers["--warmup"] ?? 1,
      maximumAssetCount: options.integers["--max-assets"],
      visionSampleCount: options.integers["--vision-sample"] ?? 0,
      visionConcurrency: options.integers["--vision-concurrency"] ?? PhotoAssetClassifier.recommendedConcurrency,
      visionPipelineMaximumInFlight: options.integers["--vision-pipeline-depth"] ?? PhotoAssetClassificationPipeline.defaultMaximumInFlight,
      visionPipelineFirst: options.flags.contains("--vision-pipeline-first"),
      authorizationTimeoutMilliseconds: options.integers["--authorization-timeout-ms"] ?? Self.defaultAuthorizationTimeoutMilliseconds,
      initialImageCounts: try list("--image-counts", Self.defaultInitialImageCounts, ProfilerArgumentsError.invalidImageCounts),
      initialImagePixelWidth: options.integers["--image-width"] ?? Self.defaultInitialImagePixelWidth,
      initialImagePixelHeight: options.integers["--image-height"] ?? Self.defaultInitialImagePixelHeight,
      initialImageIterations: options.integers["--image-iterations"] ?? Self.defaultInitialImageIterations,
      initialImageTimeoutMilliseconds: options.integers["--image-timeout-ms"] ?? Self.defaultInitialImageTimeoutMilliseconds,
      thumbnailScrollVisibleRowCount: options.integers["--scroll-visible-rows"] ?? Self.defaultThumbnailScrollVisibleRowCount,
      thumbnailScrollAheadRowCount: options.integers["--scroll-ahead-rows"] ?? Self.defaultThumbnailScrollAheadRowCount,
      thumbnailScrollBehindRowCount: options.integers["--scroll-behind-rows"] ?? Self.defaultThumbnailScrollBehindRowCount,
      thumbnailScrollFlingTransitionCount: options.integers["--scroll-fling-windows"] ?? Self.defaultThumbnailScrollFlingTransitionCount,
      thumbnailScrollPixelWidth: options.integers["--scroll-width"] ?? Self.defaultThumbnailScrollPixelWidth,
      thumbnailScrollPixelHeight: options.integers["--scroll-height"] ?? Self.defaultThumbnailScrollPixelHeight,
      thumbnailScrollIterations: options.integers["--scroll-iterations"] ?? Self.defaultThumbnailScrollIterations,
      thumbnailScrollTimeoutMilliseconds: options.integers["--scroll-timeout-ms"] ?? Self.defaultThumbnailScrollTimeoutMilliseconds,
      thumbnailScrollRssSampleIntervalMilliseconds: options.integers["--scroll-rss-sample-ms"] ?? Self.defaultThumbnailScrollRssSampleIntervalMilliseconds,
      previewCardVisibleCount: options.integers["--preview-visible-cards"] ?? Self.defaultPreviewCardVisibleCount,
      previewCardPixelWidth: options.integers["--preview-width"] ?? Self.defaultPreviewCardPixelWidth,
      previewCardPixelHeight: options.integers["--preview-height"] ?? Self.defaultPreviewCardPixelHeight,
      previewCardIterations: options.integers["--preview-iterations"] ?? Self.defaultPreviewCardIterations,
      previewCardTimeoutMilliseconds: options.integers["--preview-timeout-ms"] ?? Self.defaultPreviewCardTimeoutMilliseconds,
      previewCardRssSampleIntervalMilliseconds: options.integers["--preview-rss-sample-ms"] ?? Self.defaultPreviewCardRssSampleIntervalMilliseconds,
      showHelp: options.showHelp
    )
  }

  public static let usage = """
    Usage: PalatePhotosProfiler [options]

      --change-scan-database=PATH  Read-only full-versus-history scan preparation benchmark (standalone option)

      --mode MODE             photos, vision, initial-images, initial-image-preheat, thumbnail-scroll, or preview-cards (default: photos)
      --batch-sizes N,N,...  Batch/page sizes from 1 through 5000 (default: 2000,500,250)
      --iterations N         Measured iterations per strategy and batch size; Vision requires an even value (default: 5)
      --warmup N             Unmeasured warmup iterations (default: 1)
      --max-assets N         Profile at most the first N assets in the retained snapshot
      --vision-sample N      Classify N assets with the shared Vision core (default: 0)
      --vision-concurrency N Maximum parallel Vision classifications (default: \(PhotoAssetClassifier.recommendedConcurrency))
      --vision-pipeline-depth N Maximum acquired/processing pipeline assets (default: \(PhotoAssetClassificationPipeline.defaultMaximumInFlight))
      --vision-pipeline-first Run the pipelined strategy before the synchronous baseline
      --authorization-timeout-ms N Wait 1...\(maximumAuthorizationTimeoutMilliseconds) ms for the Photos permission decision (default: \(defaultAuthorizationTimeoutMilliseconds))
      --image-counts N,N,... Visible image counts (default: 9,24; maximum: \(maximumInitialImageCount))
      --image-width N        Thumbnail target width in pixels (default: \(defaultInitialImagePixelWidth))
      --image-height N       Thumbnail target height in pixels (default: \(defaultInitialImagePixelHeight))
      --image-iterations N   Even A/B iterations; preheat mode requires a multiple of four (default: \(defaultInitialImageIterations))
      --image-timeout-ms N   Timeout per strategy measurement (default: \(defaultInitialImageTimeoutMilliseconds))
      --scroll-visible-rows N Fully or partially visible 3-column rows (default: \(defaultThumbnailScrollVisibleRowCount))
      --scroll-ahead-rows N  Rows ahead in candidate windows (default: \(defaultThumbnailScrollAheadRowCount))
      --scroll-behind-rows N Rows behind in candidate windows (default: \(defaultThumbnailScrollBehindRowCount))
      --scroll-fling-windows N Forward window transitions per burst (default: \(defaultThumbnailScrollFlingTransitionCount))
      --scroll-width N       Grid thumbnail target width in pixels (default: \(defaultThumbnailScrollPixelWidth))
      --scroll-height N      Grid thumbnail target height in pixels (default: \(defaultThumbnailScrollPixelHeight))
      --scroll-iterations N  Multiple-of-four four-arm iterations (default: \(defaultThumbnailScrollIterations))
      --scroll-timeout-ms N  Timeout per visible window (default: \(defaultThumbnailScrollTimeoutMilliseconds))
      --scroll-rss-sample-ms N Sampled resident-memory interval (default: \(defaultThumbnailScrollRssSampleIntervalMilliseconds))
      --preview-visible-cards N Visible card strips (default: \(defaultPreviewCardVisibleCount))
      --preview-width N      Total card width in pixels (default: \(defaultPreviewCardPixelWidth))
      --preview-height N     Card height in pixels (default: \(defaultPreviewCardPixelHeight))
      --preview-iterations N Multiple-of-twelve A/B iterations (default: \(defaultPreviewCardIterations))
      --preview-timeout-ms N Timeout per card strip (default: \(defaultPreviewCardTimeoutMilliseconds))
      --preview-rss-sample-ms N Sampled resident-memory interval (default: \(defaultPreviewCardRssSampleIntervalMilliseconds))
      --help, -h             Print this help
    """

  private static func uniqued(_ values: [Int]) -> [Int] {
    var seen = Set<Int>()
    return values.filter { seen.insert($0).inserted }
  }
}
