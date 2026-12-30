import BatchAssetInfoCore
import Foundation
import ProfilerCore

public struct InitialImageBenchmarkRunner: Sendable {
  public init() {}

  public func run(arguments: ProfilerArguments) async throws -> InitialImageBenchmarkReport {
    let (plan, target, available) = try RecentPhotoSample.initialImages(arguments, preheat: false)
    let measurements = try await plan.measurements { trial in
      try await measure(
        strategy: trial.isCandidate ? .batchedThumbnailStore : .currentPerItemRefetch,
        assignment: trial.assignment, imageCount: trial.pair.imageCount,
        iteration: trial.pair.iteration,
        target: target, timeoutMilliseconds: arguments.initialImageTimeoutMilliseconds)
    }
    return InitialImageBenchmarkReport(
      configuration: InitialImageBenchmarkReport.Configuration(
        imageCounts: arguments.initialImageCounts,
        pixelWidth: target.pixelWidth,
        pixelHeight: target.pixelHeight,
        iterations: arguments.initialImageIterations,
        timeoutMilliseconds: arguments.initialImageTimeoutMilliseconds,
        networkAccessAllowed: true,
        networkPolicy:
          "Both strategies allow PhotoKit network access because the production thumbnail store currently requires it."
      ),
      availableRecentImageCount: available,
      sampledIdentifierCount: plan.sampledIdentifierCount,
      sampledIdentifierDigest: plan.sampledIdentifierDigest,
      disjointSampleSets: true,
      measurements: measurements,
      comparisons: arguments.initialImageCounts.map { imageCount in
        Self.comparison(imageCount: imageCount, measurements: measurements)
      }
    )
  }

  private func measure(
    strategy: InitialImageStrategy,
    assignment: InitialImageSamplePlan.Assignment,
    imageCount: Int,
    iteration: Int,
    target: PhotoAssetThumbnailTarget,
    timeoutMilliseconds: Int
  ) async throws -> InitialImageBenchmarkReport.Measurement {
    let queue = DispatchQueue(
      label: "com.jonluca.palate.photos-profiler.initial-images.\(strategy.rawValue)",
      qos: .userInitiated)
    let loader: any ImageBenchmarkLoader = switch strategy {
    case .currentPerItemRefetch: InitialImageBaselineLoader(callbackQueue: queue)
    case .batchedThumbnailStore: InitialImageCandidateLoader(callbackQueue: queue)
    }
    let keys = try assignment.targetIdentifiers.map {
      try PhotoAssetThumbnailRequestKey(assetIdentifier: $0, target: target)
    }
    let session = ImageMeasurementSession(
      callbackQueue: queue, strategy: strategy, imageCount: imageCount,
      iteration: iteration, samplePosition: assignment.position,
      timeoutMilliseconds: timeoutMilliseconds, requestedIdentifiers: assignment.targetIdentifiers)
    let measurement = await session.run { loader.request(keys: keys, receive: $0) }
    try Task.checkCancellation()
    if let reason = measurement.validationFailure(requireFinalImages: false) {
      throw InitialImageBenchmarkError.invalidMeasurement(strategy: strategy, iteration: iteration, reason: reason)
    }
    return measurement
  }

  private static func comparison(
    imageCount: Int,
    measurements: [InitialImageBenchmarkReport.Measurement]
  ) -> InitialImageBenchmarkReport.CountComparison {
    let matching = measurements.filter { $0.imageCount == imageCount }
    let baseline = aggregate(matching.filter { $0.strategy == .currentPerItemRefetch })
    let candidate = aggregate(matching.filter { $0.strategy == .batchedThumbnailStore })
    let speedup = SampleStatistics.speedups(from: baseline, to: candidate)
    return InitialImageBenchmarkReport.CountComparison(
      imageCount: imageCount,
      baseline: baseline,
      candidate: candidate,
      candidateSpeedup: InitialImageBenchmarkReport.CandidateSpeedup(
        firstRenderable: speedup(\.medianFirstRenderableMilliseconds),
        firstFinal: speedup(\.medianFirstFinalMilliseconds),
        allVisibleFinal: speedup(\.medianAllVisibleFinalMilliseconds),
        finalP50: speedup(\.medianFinalP50Milliseconds),
        finalP95: speedup(\.medianFinalP95Milliseconds)
      )
    )
  }

  private static func aggregate(
    _ measurements: [InitialImageBenchmarkReport.Measurement]
  ) -> InitialImageBenchmarkReport.StrategyAggregate {
    InitialImageBenchmarkReport.StrategyAggregate(
      measurementCount: measurements.count,
      finalImageCount: measurements.reduce(0) { $0 + $1.finalCount },
      failureCount: measurements.reduce(0) { $0 + $1.failureCount },
      timedOutCount: measurements.reduce(0) { $0 + $1.timedOutCount },
      medianFirstRenderableMilliseconds: SampleStatistics.median(
        measurements.compactMap(\.firstRenderableMilliseconds)),
      medianFirstFinalMilliseconds: SampleStatistics.median(measurements.compactMap(\.firstFinalMilliseconds)),
      medianAllVisibleFinalMilliseconds: SampleStatistics.medianWhenComplete(
        measurements.map(\.allVisibleFinalMilliseconds)
      ),
      medianFinalP50Milliseconds: SampleStatistics.median(
        measurements.compactMap { $0.finalLatency?.p50Milliseconds }),
      medianFinalP95Milliseconds: SampleStatistics.median(
        measurements.compactMap { $0.finalLatency?.p95Milliseconds }),
      medianFinalMaximumMilliseconds: SampleStatistics.median(
        measurements.compactMap { $0.finalLatency?.maximumMilliseconds })
    )
  }
}
