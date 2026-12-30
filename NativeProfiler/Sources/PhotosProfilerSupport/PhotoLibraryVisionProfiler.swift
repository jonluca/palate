import BatchAssetInfoCore
import Foundation
@preconcurrency import Photos

public struct PhotoLibraryVisionProfiler: VisionProfiling {
  private struct Measurement: Sendable {
    let outcomes: [PhotoAssetClassificationOutcome]
    let elapsedMilliseconds: Double
  }

  private struct StrategyMeasurements {
    private(set) var samplesMilliseconds: [Double] = []
    private(set) var processedSampleCount = 0
    private(set) var maximumFailureCount = 0
    private(set) var latestTotalLabelCount = 0

    mutating func record(_ measurement: Measurement) {
      samplesMilliseconds.append(measurement.elapsedMilliseconds)
      processedSampleCount = measurement.outcomes.count
      latestTotalLabelCount = 0
      var failures = 0
      for outcome in measurement.outcomes {
        switch outcome {
        case .failure: failures += 1
        case .success(let result): latestTotalLabelCount += result.labels.count
        }
      }
      maximumFailureCount = max(maximumFailureCount, failures)
    }

    func report(assetCount: Int) -> ProfilerReport.Vision.Strategy {
      precondition(!samplesMilliseconds.isEmpty)
      let timing = BenchmarkSummary.calculate(
        milliseconds: samplesMilliseconds,
        assetCount: assetCount
      )
      return ProfilerReport.Vision.Strategy(
        elapsedMilliseconds: timing.medianMilliseconds,
        assetsPerSecond: timing.medianAssetsPerSecond,
        processedSampleCount: processedSampleCount,
        failureCount: maximumFailureCount,
        totalLabelCount: latestTotalLabelCount,
        samplesMilliseconds: samplesMilliseconds,
        medianMilliseconds: timing.medianMilliseconds,
        p95Milliseconds: timing.p95Milliseconds
      )
    }
  }

  private struct MeasurementPair: Sendable {
    let baseline: Measurement
    let pipeline: Measurement
  }

  struct AssetWindowPlan: Equatable, Sendable {
    let assetsPerComparison: Int
    let comparisonCount: Int
    let requestedUniqueAssetCount: Int
    let profiledUniqueAssetCount: Int

    func range(forComparisonAt index: Int) -> Range<Int> {
      precondition((0..<comparisonCount).contains(index))
      let start = index * assetsPerComparison
      return start..<(start + assetsPerComparison)
    }
  }

  public init() {}

  public func profile(
    assetIdentifiers: [String],
    sampleCount: Int,
    concurrency: Int,
    pipelineMaximumInFlight: Int,
    pipelineFirst: Bool,
    iterations: Int,
    warmupIterations: Int
  ) async throws -> ProfilerReport.Vision {
    guard sampleCount > 0 else {
      return ProfilerReport.Vision(
        status: "disabled",
        requestedSampleCount: 0,
        processedSampleCount: 0,
        failureCount: 0,
        totalLabelCount: 0,
        concurrency: concurrency,
        elapsedMilliseconds: nil,
        assetsPerSecond: nil,
        details: "Pass --vision-sample N to profile the shared PhotoKit/Vision classifier"
      )
    }

    for (option, value) in [
      ("--iterations", iterations), ("--vision-concurrency", concurrency),
      ("--vision-pipeline-depth", pipelineMaximumInFlight),
    ] where value <= 0 {
      throw ProfilerArgumentsError.nonPositiveValue(option: option)
    }
    guard warmupIterations >= 0 else { throw ProfilerArgumentsError.negativeValue(option: "--warmup") }
    guard warmupIterations <= Int.max - iterations else {
      throw ProfilerArgumentsError.valueOutOfRange(option: "--warmup", maximum: Int.max - iterations)
    }
    let comparisonWindowCount = warmupIterations + iterations
    let requested = Self.assetWindowPlan(
      availableAssetCount: assetIdentifiers.count,
      requestedAssetsPerComparison: sampleCount,
      comparisonCount: comparisonWindowCount)
    try Task.checkCancellation()
    let candidates = assetIdentifiers.prefix(requested.requestedUniqueAssetCount)
    let availableAssets = Self.refetch(candidates)
    let unavailableAssetCount = candidates.count - availableAssets.count
    let windowPlan = Self.assetWindowPlan(
      availableAssetCount: availableAssets.count,
      requestedAssetsPerComparison: sampleCount,
      comparisonCount: comparisonWindowCount
    )
    guard windowPlan.assetsPerComparison > 0 else {
      return ProfilerReport.Vision(
        status: "partial",
        requestedSampleCount: sampleCount,
        processedSampleCount: 0,
        failureCount: unavailableAssetCount,
        totalLabelCount: 0,
        concurrency: concurrency,
        elapsedMilliseconds: nil,
        assetsPerSecond: nil,
        details:
          "The available Photos snapshot is too small to allocate one disjoint asset to each comparison window",
        pipelineMaximumInFlight: pipelineMaximumInFlight,
        measurementOrder: [],
        availableAssetCount: assetIdentifiers.count,
        requestedUniqueAssetCount: windowPlan.requestedUniqueAssetCount,
        profiledUniqueAssetCount: 0,
        comparisonWindowCount: comparisonWindowCount,
        unavailableAssetCount: unavailableAssetCount
      )
    }

    let options = try PhotoAssetClassificationOptions(
      confidenceThreshold: 0.1,
      maximumLabelCount: 50
    )

    var baselineMeasurements = StrategyMeasurements()
    var pipelineMeasurements = StrategyMeasurements()
    var parityAccumulator = VisionOutcomeParityValidator.Accumulator()

    for index in 0..<comparisonWindowCount {
      try Task.checkCancellation()
      let pair = await measurePair(
        assets: Array(availableAssets[windowPlan.range(forComparisonAt: index)]),
        options: options,
        concurrency: concurrency,
        maximumInFlight: pipelineMaximumInFlight,
        pipelineFirst: Self.pipelineRunsFirst(at: index, startingWithPipeline: pipelineFirst))
      parityAccumulator.compare(baseline: pair.baseline.outcomes, pipeline: pair.pipeline.outcomes)
      if index >= warmupIterations {
        baselineMeasurements.record(pair.baseline)
        pipelineMeasurements.record(pair.pipeline)
      }
    }

    let baselineReport = baselineMeasurements.report(assetCount: windowPlan.assetsPerComparison)
    let pipelineReport = pipelineMeasurements.report(assetCount: windowPlan.assetsPerComparison)
    let validation = parityAccumulator.validation
    let failureCount = pipelineReport.failureCount + unavailableAssetCount
    var detailComponents: [String] = []
    if windowPlan.assetsPerComparison < sampleCount {
      detailComponents.append(
        "Reduced each comparison from \(sampleCount) to \(windowPlan.assetsPerComparison) assets to keep all windows disjoint"
      )
    }
    if unavailableAssetCount > 0 {
      detailComponents.append(
        "PhotoKit could not refetch \(unavailableAssetCount) retained identifier(s)"
      )
    }
    if !validation.exactOutcomeParity {
      detailComponents.append(
        "Baseline and pipeline differed for \(validation.mismatchCount) asset outcome(s)"
      )
    }

    return ProfilerReport.Vision(
      status: failureCount == 0 && validation.exactOutcomeParity ? "ok" : "partial",
      requestedSampleCount: sampleCount,
      processedSampleCount: pipelineReport.processedSampleCount,
      failureCount: failureCount,
      totalLabelCount: pipelineReport.totalLabelCount,
      concurrency: concurrency,
      elapsedMilliseconds: pipelineReport.elapsedMilliseconds,
      assetsPerSecond: pipelineReport.assetsPerSecond,
      details: detailComponents.isEmpty ? nil : detailComponents.joined(separator: " | "),
      baseline: baselineReport,
      pipeline: pipelineReport,
      validation: validation,
      pipelineMaximumInFlight: pipelineMaximumInFlight,
      pipelineRanFirst: Self.pipelineRunsFirst(at: warmupIterations, startingWithPipeline: pipelineFirst),
      measurementOrder: Self.measurementOrder(
        iterations: iterations, warmupIterations: warmupIterations, startingWithPipeline: pipelineFirst),
      availableAssetCount: assetIdentifiers.count,
      requestedUniqueAssetCount: windowPlan.requestedUniqueAssetCount,
      profiledUniqueAssetCount: windowPlan.profiledUniqueAssetCount,
      comparisonWindowCount: comparisonWindowCount,
      unavailableAssetCount: unavailableAssetCount
    )
  }

  private static func refetch(_ identifiers: ArraySlice<String>) -> [PHAsset] {
    guard !identifiers.isEmpty else { return [] }
    let result = PHAsset.fetchAssets(withLocalIdentifiers: Array(identifiers), options: nil)
    var byID = [String: PHAsset](minimumCapacity: result.count)
    result.enumerateObjects { asset, _, _ in byID[asset.localIdentifier] = asset }
    // Preserve snapshot order and never claim duplicate identifiers as disjoint samples.
    return identifiers.compactMap { byID.removeValue(forKey: $0) }
  }

  static func assetWindowPlan(
    availableAssetCount: Int,
    requestedAssetsPerComparison: Int,
    comparisonCount: Int
  ) -> AssetWindowPlan {
    precondition(availableAssetCount >= 0)
    precondition(requestedAssetsPerComparison > 0)
    precondition(comparisonCount > 0)

    let (requestedUniqueAssetCount, overflowed) =
      requestedAssetsPerComparison.multipliedReportingOverflow(by: comparisonCount)
    let requestedUniqueCount = overflowed ? Int.max : requestedUniqueAssetCount
    let assetsPerComparison = min(
      requestedAssetsPerComparison,
      availableAssetCount / comparisonCount
    )
    return AssetWindowPlan(
      assetsPerComparison: assetsPerComparison,
      comparisonCount: comparisonCount,
      requestedUniqueAssetCount: requestedUniqueCount,
      profiledUniqueAssetCount: assetsPerComparison * comparisonCount
    )
  }

  static func measurementOrder(
    iterations: Int,
    warmupIterations: Int,
    startingWithPipeline: Bool
  ) -> [String] {
    precondition(iterations > 0)
    precondition(warmupIterations >= 0)
    return (0..<iterations).map { runIndex in
      pipelineRunsFirst(
        at: warmupIterations + runIndex,
        startingWithPipeline: startingWithPipeline
      )
        ? "pipeline-then-baseline" : "baseline-then-pipeline"
    }
  }

  static func pipelineRunsFirst(at runIndex: Int, startingWithPipeline: Bool) -> Bool {
    precondition(runIndex >= 0)
    return runIndex.isMultiple(of: 2) ? startingWithPipeline : !startingWithPipeline
  }

  private func measurePair(
    assets: [PHAsset],
    options: PhotoAssetClassificationOptions,
    concurrency: Int,
    maximumInFlight: Int,
    pipelineFirst: Bool
  ) async -> MeasurementPair {
    func baseline() async -> Measurement {
      await measureBaseline(assets: assets, options: options, concurrency: concurrency)
    }
    func pipeline() async -> Measurement {
      await measurePipeline(
        assets: assets, options: options, concurrency: concurrency, maximumInFlight: maximumInFlight)
    }
    if pipelineFirst {
      let first = await pipeline()
      return await MeasurementPair(baseline: baseline(), pipeline: first)
    }
    let first = await baseline()
    return await MeasurementPair(baseline: first, pipeline: pipeline())
  }

  private func measureBaseline(
    assets: [PHAsset],
    options: PhotoAssetClassificationOptions,
    concurrency: Int
  ) async -> Measurement {
    let classifier = PhotoAssetClassifier()
    let accumulator = VisionProfileOutcomeAccumulator(count: assets.count)
    let queue = OperationQueue()
    queue.name = "com.jonluca.palate.photos-profiler.vision-baseline"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = concurrency

    let start = DispatchTime.now().uptimeNanoseconds
    for (index, asset) in assets.enumerated() {
      queue.addOperation {
        let result = autoreleasepool {
          classifier.classify(asset: asset, options: options)
        }
        let outcome: PhotoAssetClassificationOutcome
        switch result {
        case .success(let classification):
          outcome = .success(classification)
        case .failure(let error):
          outcome = .failure(assetId: asset.localIdentifier, message: error.localizedDescription)
        }
        accumulator.record(outcome, at: index)
      }
    }
    await withCheckedContinuation { continuation in
      queue.addBarrierBlock {
        continuation.resume()
      }
    }
    let outcomes = accumulator.snapshot()
    let elapsedMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    return Measurement(outcomes: outcomes, elapsedMilliseconds: elapsedMilliseconds)
  }

  private func measurePipeline(
    assets: [PHAsset],
    options: PhotoAssetClassificationOptions,
    concurrency: Int,
    maximumInFlight: Int
  ) async -> Measurement {
    let pipeline = PhotoAssetClassificationPipeline(
      maximumInFlight: maximumInFlight,
      visionConcurrency: concurrency
    )
    defer { pipeline.shutdown() }
    let start = DispatchTime.now().uptimeNanoseconds
    let outcomes = await withCheckedContinuation { continuation in
      pipeline.classify(assets: assets, options: options) { outcomes in
        continuation.resume(returning: outcomes)
      }
    }
    let elapsedMilliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
    return Measurement(outcomes: outcomes, elapsedMilliseconds: elapsedMilliseconds)
  }
}
