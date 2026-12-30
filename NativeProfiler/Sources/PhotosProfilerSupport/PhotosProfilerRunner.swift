import Foundation
@preconcurrency import Photos

struct PhotosProfilerExecutionPlan: Equatable, Sendable {
  let runsMetadata: Bool
  let runsVision: Bool
  let runsInitialImages: Bool
  let runsInitialImagePreheat: Bool
  let runsThumbnailScroll: Bool
  let runsPreviewCards: Bool

  static func make(for mode: ProfilerMode) -> PhotosProfilerExecutionPlan {
    Self(
      runsMetadata: mode == .photos,
      runsVision: mode == .vision || mode == .photos,
      runsInitialImages: mode == .initialImages,
      runsInitialImagePreheat: mode == .initialImagePreheat,
      runsThumbnailScroll: mode == .thumbnailScroll,
      runsPreviewCards: mode == .previewCards)
  }
}

private enum PhotoLibraryVisionAssetSource {
  static func identifiers(maximumCount: Int?) -> [String] {
    let options = PHFetchOptions()
    options.sortDescriptors = [
      NSSortDescriptor(key: #keyPath(PHAsset.creationDate), ascending: false)
    ]
    options.fetchLimit = maximumCount ?? 0
    let assets = PHAsset.fetchAssets(with: .image, options: options)
    return (0..<assets.count).map { assets.object(at: $0).localIdentifier }
  }
}

public struct PhotosProfilerRunner: Sendable {
  private let visionProfiler: any VisionProfiling

  public init(visionProfiler: any VisionProfiling = PhotoLibraryVisionProfiler()) {
    self.visionProfiler = visionProfiler
  }

  public func run(arguments: ProfilerArguments, bundleIdentifier: String) async throws
    -> ProfilerReport
  {
    let authorizationStatus = await PhotoLibraryAuthorization.requestIfNeeded(
      timeoutMilliseconds: arguments.authorizationTimeoutMilliseconds
    )
    try Task.checkCancellation()
    let authorizationName = PhotoLibraryAuthorization.name(for: authorizationStatus)
    guard PhotoLibraryAuthorization.permitsReading(authorizationStatus) else {
      throw PhotosProfilerError.photoLibraryAccessUnavailable(status: authorizationName)
    }

    let plan = PhotosProfilerExecutionPlan.make(for: arguments.mode)
    let metadata = plan.runsMetadata ? try MetadataBenchmarkRunner().run(arguments: arguments) : nil

    let vision: ProfilerReport.Vision?
    if plan.runsVision {
      let identifiers = metadata?.assetIdentifiers ?? (arguments.visionSampleCount == 0
        ? [] : PhotoLibraryVisionAssetSource.identifiers(maximumCount: arguments.maximumAssetCount))
      vision = try await visionProfiler.profile(
        assetIdentifiers: identifiers,
        sampleCount: arguments.visionSampleCount,
        concurrency: arguments.visionConcurrency,
        pipelineMaximumInFlight: arguments.visionPipelineMaximumInFlight,
        pipelineFirst: arguments.visionPipelineFirst,
        iterations: arguments.iterations,
        warmupIterations: arguments.warmupIterations
      )
    } else {
      vision = nil
    }

    let initialImages = plan.runsInitialImages
      ? try await InitialImageBenchmarkRunner().run(arguments: arguments) : nil
    let initialImagePreheat = plan.runsInitialImagePreheat
      ? try await InitialImagePreheatBenchmarkRunner().run(arguments: arguments) : nil
    let thumbnailScroll = plan.runsThumbnailScroll
      ? try await ThumbnailScrollBenchmarkRunner().run(arguments: arguments) : nil
    let previewCards = plan.runsPreviewCards
      ? try await PreviewCardsBenchmarkRunner().run(arguments: arguments) : nil

    return ProfilerReport(
      schemaVersion: 1,
      status: Self.reportStatus(for: vision),
      generatedAt: ISO8601DateFormatter().string(from: Date()),
      authorizationStatus: authorizationName,
      environment: ProfilerReport.Environment(
        bundleIdentifier: bundleIdentifier,
        operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString,
        architecture: Self.architecture,
        activeProcessorCount: ProcessInfo.processInfo.activeProcessorCount,
        physicalMemoryBytes: ProcessInfo.processInfo.physicalMemory
      ),
      configuration: ProfilerReport.Configuration(
        mode: arguments.mode,
        batchSizes: arguments.batchSizes,
        iterations: arguments.iterations,
        warmupIterations: arguments.warmupIterations,
        maximumAssetCount: arguments.maximumAssetCount,
        visionSampleCount: arguments.visionSampleCount,
        visionConcurrency: arguments.visionConcurrency,
        visionPipelineMaximumInFlight: arguments.visionPipelineMaximumInFlight,
        visionPipelineFirst: arguments.visionPipelineFirst,
        authorizationTimeoutMilliseconds: arguments.authorizationTimeoutMilliseconds
      ),
      metadata: metadata?.report,
      vision: vision,
      initialImages: initialImages,
      initialImagePreheat: initialImagePreheat,
      thumbnailScroll: thumbnailScroll,
      previewCards: previewCards
    )
  }

  static func reportStatus(for vision: ProfilerReport.Vision?) -> String {
    guard let vision else {
      return "ok"
    }
    if vision.validation?.exactOutcomeParity == false {
      return "error"
    }
    switch vision.status {
    case "ok", "disabled":
      return "ok"
    case "partial":
      return "partial"
    default:
      return "error"
    }
  }

  private static var architecture: String {
    #if arch(arm64)
      "arm64"
    #elseif arch(x86_64)
      "x86_64"
    #else
      "unknown"
    #endif
  }
}
