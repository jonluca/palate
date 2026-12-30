import Foundation

enum InitialImagePreheatPlannerBenchmark {
  struct Configuration: Encodable {
    var assetCount = 4_096
    var windowSize = 48
    var windowStep = 12
    var windowCount = 128
    var pixelWidth = 384
    var pixelHeight = 480
    var samples = 15
    var warmupSamples = 3

    // Safe after validation bounds the entry count and step.
    var requiredAssets: Int { windowSize + (windowCount - 1) * windowStep }
  }

  struct TimingSummary: Encodable {
    let samplesMilliseconds: [Double]
    let minimumMilliseconds: Double
    let medianMilliseconds: Double
    let p95Milliseconds: Double
    let maximumMilliseconds: Double
  }

  struct StrategyReport: Encodable {
    let timing: TimingSummary
    let startsPerSample: Int
    let stopsPerSample: Int
    let retainedPerSample: Int
  }

  struct Report: Encodable {
    let schemaVersion: Int
    let benchmark: String
    let generatedAt: String
    let configuration: Configuration
    let usesSyntheticIdentifiers: Bool
    let accessesPhotoLibrary: Bool
    let independentFullWindowStarts: StrategyReport
    let overlappingPreheat: StrategyReport
    let startOperationReductionRatio: Double
    let notes: [String]
  }

  struct ArmResult {
    let elapsedMilliseconds: Double
    let starts: Int
    let stops: Int
    let retained: Int
  }

  enum Strategy {
    case independentFullWindowStarts
    case overlappingPreheat
  }

  enum BenchmarkError: Error, LocalizedError {
    case invalidArgument(String)
    case invariantFailure(String)

    var errorDescription: String? {
      switch self {
      case .invalidArgument(let message), .invariantFailure(let message):
        return message
      }
    }
  }

  static let defaultConfiguration = Configuration()

  static let maximumAssetCount = 1_000_000
  static let maximumWindowEntries = 5_000_000
  static let maximumTimedPlannerItemsPerArm = 50_000_000

  static func run() throws {
    guard let configuration = try parseConfiguration(CommandLine.arguments.dropFirst()) else {
      print(usage)
      return
    }
    try validate(configuration)

    let target = try PhotoAssetThumbnailTarget(
      pixelWidth: configuration.pixelWidth,
      pixelHeight: configuration.pixelHeight
    )
    let keys = try (0..<configuration.requiredAssets).map { index in
      try PhotoAssetThumbnailRequestKey(
        assetIdentifier: "synthetic-asset-\(index)",
        target: target,
        contentMode: .aspectFill
      )
    }
    let windows = (0..<configuration.windowCount).map { windowIndex in
      let start = windowIndex * configuration.windowStep
      return Array(keys[start..<(start + configuration.windowSize)])
    }
    let pixelsPerKey = UInt64(target.pixelWidth) * UInt64(target.pixelHeight)
    let maximumPixelCount = pixelsPerKey * UInt64(configuration.windowSize)
    let budget = PhotoAssetThumbnailPreheatBudget(
      maximumPixelCount: maximumPixelCount,
      maximumEstimatedByteCount:
        maximumPixelCount * PhotoAssetThumbnailPreheatBudget.estimatedBytesPerPixel
    )
    try validatePlannerModel(windows: windows, step: configuration.windowStep, budget: budget)

    var fullMeasurements: [Double] = []
    var preheatMeasurements: [Double] = []
    var fullReference: ArmResult?
    var preheatReference: ArmResult?
    let totalSamples = configuration.warmupSamples + configuration.samples
    for sampleIndex in 0..<totalSamples {
      let full: ArmResult
      let preheat: ArmResult
      if sampleIndex.isMultiple(of: 2) {
        full = measure(.independentFullWindowStarts, windows: windows, budget: budget)
        preheat = measure(.overlappingPreheat, windows: windows, budget: budget)
      } else {
        preheat = measure(.overlappingPreheat, windows: windows, budget: budget)
        full = measure(.independentFullWindowStarts, windows: windows, budget: budget)
      }
      try validate(full: full, preheat: preheat, configuration: configuration)

      guard sampleIndex >= configuration.warmupSamples else {
        continue
      }
      fullMeasurements.append(full.elapsedMilliseconds)
      preheatMeasurements.append(preheat.elapsedMilliseconds)
      fullReference = full
      preheatReference = preheat
    }

    guard let fullReference, let preheatReference else {
      throw BenchmarkError.invariantFailure("No measured benchmark samples were produced.")
    }
    let report = Report(
      schemaVersion: 1,
      benchmark: "initial-image-thumbnail-preheat-planner",
      generatedAt: ISO8601DateFormatter().string(from: Date()),
      configuration: configuration,
      usesSyntheticIdentifiers: true,
      accessesPhotoLibrary: false,
      independentFullWindowStarts: StrategyReport(
        timing: summarize(fullMeasurements),
        startsPerSample: fullReference.starts,
        stopsPerSample: fullReference.stops,
        retainedPerSample: fullReference.retained
      ),
      overlappingPreheat: StrategyReport(
        timing: summarize(preheatMeasurements),
        startsPerSample: preheatReference.starts,
        stopsPerSample: preheatReference.stops,
        retainedPerSample: preheatReference.retained
      ),
      startOperationReductionRatio: Double(fullReference.starts) / Double(preheatReference.starts),
      notes: [
        "Elapsed time covers the native planner and cache deltas for synthetic keys. PhotoKit and image decoding are excluded.",
        "The independent arm resets planner state for every window. Its zero stops exclude stop-all calls.",
        "The preheated arm retains overlap and emits ordered per-key start and stop deltas.",
        "Arms are counterbalanced, inputs are identical, and correctness invariants are checked before results are emitted.",
      ]
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    print(String(decoding: try encoder.encode(report), as: UTF8.self))
  }

  static var usage: String {
    """
    Usage: benchmark-initial-image-preheat-planner.sh [options]

      --asset-count=N    Synthetic identifiers (default: \(defaultConfiguration.assetCount))
      --window-size=N    Keys per preheat window (default: \(defaultConfiguration.windowSize))
      --window-step=N    New keys per shifted window (default: \(defaultConfiguration.windowStep))
      --window-count=N   Window transitions per sample (default: \(defaultConfiguration.windowCount))
      --pixel-width=N    Target pixel width (default: \(defaultConfiguration.pixelWidth))
      --pixel-height=N   Target pixel height (default: \(defaultConfiguration.pixelHeight))
      --samples=N        Measured counterbalanced pairs (default: \(defaultConfiguration.samples))
      --warmup=N         Warmup pairs (default: \(defaultConfiguration.warmupSamples))
      --help, -h         Show this help
    """
  }

  private static func parseConfiguration(_ arguments: some Sequence<String>) throws -> Configuration? {
    var configuration = defaultConfiguration
    for argument in arguments where argument != "--" {
      if argument == "--help" || argument == "-h" { return nil }
      let pieces = argument.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
      guard pieces.count == 2, pieces[0].hasPrefix("--"), let value = Int(pieces[1]) else {
        throw BenchmarkError.invalidArgument("Unknown or invalid argument: \(argument)")
      }
      switch pieces[0] {
      case "--asset-count": configuration.assetCount = value
      case "--window-size": configuration.windowSize = value
      case "--window-step": configuration.windowStep = value
      case "--window-count": configuration.windowCount = value
      case "--pixel-width": configuration.pixelWidth = value
      case "--pixel-height": configuration.pixelHeight = value
      case "--samples": configuration.samples = value
      case "--warmup": configuration.warmupSamples = value
      default: throw BenchmarkError.invalidArgument("Unknown option: \(pieces[0])")
      }
    }
    return configuration
  }

  private static func validate(_ configuration: Configuration) throws {
    guard configuration.assetCount > 0,
      configuration.windowSize > 0,
      configuration.windowStep > 0,
      configuration.windowStep <= configuration.windowSize,
      configuration.windowCount > 1,
      configuration.pixelWidth > 0,
      configuration.pixelHeight > 0,
      configuration.samples > 0,
      configuration.warmupSamples >= 0
    else {
      throw BenchmarkError.invalidArgument(
        "Use positive dimensions and counts, at least two windows, a nonnegative warmup, and a step within the window size."
      )
    }
    let (totalSamples, sampleOverflow) = configuration.samples.addingReportingOverflow(
      configuration.warmupSamples
    )
    guard !sampleOverflow else {
      throw BenchmarkError.invalidArgument("Samples plus warmup overflowed the bounded work model.")
    }
    guard configuration.assetCount <= maximumAssetCount else {
      throw BenchmarkError.invalidArgument(
        "Asset count exceeds the bounded maximum of \(maximumAssetCount)."
      )
    }
    let (windowEntries, windowEntriesOverflow) = configuration.windowCount
      .multipliedReportingOverflow(by: configuration.windowSize)
    guard !windowEntriesOverflow, windowEntries <= maximumWindowEntries else {
      throw BenchmarkError.invalidArgument(
        "Window count times window size exceeds the bounded maximum of \(maximumWindowEntries)."
      )
    }
    let (timedPlannerItems, timedItemsOverflow) = windowEntries.multipliedReportingOverflow(
      by: totalSamples
    )
    guard !timedItemsOverflow, timedPlannerItems <= maximumTimedPlannerItemsPerArm else {
      throw BenchmarkError.invalidArgument(
        "Synthetic planner work per arm exceeds the bounded maximum of \(maximumTimedPlannerItemsPerArm) items."
      )
    }
    guard configuration.requiredAssets <= configuration.assetCount else {
      throw BenchmarkError.invalidArgument(
        "Asset count must cover every non-wrapping shifted window (required: \(configuration.requiredAssets))."
      )
    }
  }

  private static func measure(
    _ strategy: Strategy,
    windows: [[PhotoAssetThumbnailRequestKey]],
    budget: PhotoAssetThumbnailPreheatBudget
  ) -> ArmResult {
    let start = DispatchTime.now().uptimeNanoseconds
    var starts = 0
    var stops = 0
    var retained = 0

    var planner = PhotoAssetThumbnailPreheatPlanner()
    for window in windows {
      if strategy == .independentFullWindowStarts { planner = PhotoAssetThumbnailPreheatPlanner() }
      let delta = planner.transition(to: window, budget: budget, generation: 0)
      starts += delta.starts.count
      stops += delta.stops.count
      retained += delta.retained.count
    }

    let end = DispatchTime.now().uptimeNanoseconds
    return ArmResult(
      elapsedMilliseconds: Double(end - start) / 1_000_000,
      starts: starts,
      stops: stops,
      retained: retained
    )
  }

  private static func validatePlannerModel(
    windows: [[PhotoAssetThumbnailRequestKey]], step: Int,
    budget: PhotoAssetThumbnailPreheatBudget
  ) throws {
    var preheatPlanner = PhotoAssetThumbnailPreheatPlanner()
    var previousWindow: [PhotoAssetThumbnailRequestKey]?

    for window in windows {
      var restartPlanner = PhotoAssetThumbnailPreheatPlanner()
      let restart = restartPlanner.transition(to: window, budget: budget, generation: 0)
      guard restart.starts == window,
        restart.stops.isEmpty,
        restart.retained.isEmpty,
        restart.activeKeys == window
      else {
        throw BenchmarkError.invariantFailure(
          "Full-window planner identities did not match the requested synthetic window."
        )
      }

      let preheat = preheatPlanner.transition(to: window, budget: budget, generation: 0)
      let retained = previousWindow == nil ? 0 : window.count - step
      guard preheat.starts.elementsEqual(window.dropFirst(retained)),
        preheat.stops.elementsEqual((previousWindow ?? []).prefix(step)),
        preheat.retained.elementsEqual(window.prefix(retained)),
        preheat.activeKeys == window
      else {
        throw BenchmarkError.invariantFailure(
          "Preheated planner identities did not match the exact synthetic overlap delta."
        )
      }
      previousWindow = window
    }
  }

  private static func validate(
    full: ArmResult,
    preheat: ArmResult,
    configuration: Configuration
  ) throws {
    let expectedFullStarts = configuration.windowCount * configuration.windowSize
    let expectedShiftedKeys = (configuration.windowCount - 1) * configuration.windowStep
    let expectedPreheatStarts = configuration.windowSize + expectedShiftedKeys
    let expectedRetained =
      (configuration.windowCount - 1)
      * (configuration.windowSize - configuration.windowStep)
    guard full.starts == expectedFullStarts,
      full.stops == 0,
      full.retained == 0,
      preheat.starts == expectedPreheatStarts,
      preheat.stops == expectedShiftedKeys,
      preheat.retained == expectedRetained
    else {
      throw BenchmarkError.invariantFailure(
        "Planner operation counts did not match the synthetic model."
      )
    }
  }

  private static func summarize(_ values: [Double]) -> TimingSummary {
    let stats = SampleStatistics(values)
    return TimingSummary(
      samplesMilliseconds: values, minimumMilliseconds: stats.minimum,
      medianMilliseconds: stats.median, p95Milliseconds: stats.p95, maximumMilliseconds: stats.maximum)
  }
}

do {
  try InitialImagePreheatPlannerBenchmark.run()
} catch {
  FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
  exit(1)
}
