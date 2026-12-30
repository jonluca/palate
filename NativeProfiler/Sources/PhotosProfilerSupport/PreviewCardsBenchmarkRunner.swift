import BatchAssetInfoCore
import Foundation

public struct PreviewCardsBenchmarkRunner: Sendable {
  static let targetVideoStride = 8

  public init() {}

  public func run(arguments: ProfilerArguments) async throws -> PreviewCardsBenchmarkReport {
    let required = try PreviewCardsSamplePlan.requiredIdentifierCount(
      visibleCardCount: arguments.previewCardVisibleCount,
      iterations: arguments.previewCardIterations
    )
    let assetSample = RecentPhotoSample(limit: required, videoStride: Self.targetVideoStride, firstVideo: 0)
    let plan = try PreviewCardsSamplePlan(
      assets: assetSample.assets,
      visibleCardCount: arguments.previewCardVisibleCount,
      iterations: arguments.previewCardIterations
    )
    let geometry = try PreviewCardsGeometry(
      totalCardPixelWidth: arguments.previewCardPixelWidth,
      cardPixelHeight: arguments.previewCardPixelHeight
    )

    var measurements: [PreviewCardsBenchmarkReport.Measurement] = []
    measurements.reserveCapacity(plan.runs.count)
    for run in plan.runs {
      try Task.checkCancellation()
      measurements.append(try await measure(
        run: run, keys: Self.requests(for: run.assignment, geometry: geometry),
        timeoutMilliseconds: arguments.previewCardTimeoutMilliseconds,
        rssSampleIntervalMilliseconds: arguments.previewCardRssSampleIntervalMilliseconds))
    }

    let layouts = try PreviewCardsGeometry.supportedArities.map { arity in
      let target = try geometry.target(for: arity)
      return PreviewCardsBenchmarkReport.CardLayout(
        arity: arity,
        itemPixelWidth: target.pixelWidth,
        itemPixelHeight: target.pixelHeight
      )
    }
    let validation = try Self.validation(
      plan: plan,
      measurements: measurements,
      availableVideoCount: assetSample.availableVideoCount
    )
    return PreviewCardsBenchmarkReport(
      schemaVersion: 1,
      configuration: PreviewCardsBenchmarkReport.Configuration(
        visibleCardCount: arguments.previewCardVisibleCount,
        supportedCardArities: PreviewCardsGeometry.supportedArities,
        totalCardPixelWidth: geometry.totalCardPixelWidth,
        cardPixelHeight: geometry.cardPixelHeight,
        cardLayouts: layouts,
        iterations: arguments.previewCardIterations,
        timeoutMilliseconds: arguments.previewCardTimeoutMilliseconds,
        rssSampleIntervalMilliseconds: arguments.previewCardRssSampleIntervalMilliseconds,
        rssMeasurementScope:
          "Per-run RSS baselines are captured after the profiler creates that run's loader/store; samples are same-process diagnostics and may retain allocator or PhotoKit cache state from earlier runs.",
        networkAccessAllowed: true,
        preheatEnabled: false,
        baselinePhotoKitBehavior:
          "One PHAsset.fetchAssets call per item; PHImageManager.default; current version; highQualityFormat delivery; fast resize; aspectFit request at a source-aspect cover target.",
        candidatePhotoKitBehavior:
          "PhotoAssetThumbnailStore; batched PHAsset fetch; PHCachingImageManager; highQualityFormat delivery; exact resize; aspectFill at the card item target.",
        cacheParityScope:
          "Cold, globally disjoint underlying PhotoKit behavior only. This does not claim parity with expo-image/SDWebImage warm memory or disk caches.",
        workloadShape:
          "\(arguments.previewCardVisibleCount) visible cards, rotating 1/2/3-item card arities; assets are stratified from separate recent-image and recent-video PhotoKit lists, and every item is submitted together as one visible strip.",
        cancelResubmitDiagnostic:
          "Deferred: this schema measures cold visible-strip loading and does not include a cancel/resubmit arm.",
        warmRevisitDiagnostic:
          "Deferred: this schema intentionally uses globally disjoint assets and does not claim warm-revisit cache parity."
      ),
      mediaCoverage: PreviewCardsBenchmarkReport.MediaCoverage(
        supportedMediaTypes: ["image", "video"],
        targetVideoStride: Self.targetVideoStride,
        availableImageCount: assetSample.availableImageCount,
        availableVideoCount: assetSample.availableVideoCount,
        sampledImageCount: plan.sampledImageCount,
        sampledVideoCount: plan.sampledVideoCount,
        imagesOnlyLimitation: assetSample.imagesOnlyLimitation
      ),
      availableEligibleAssetCount: assetSample.availableImageCount
        + assetSample.availableVideoCount,
      sampledIdentifierCount: plan.sampledIdentifierCount,
      sampledIdentifierDigest: plan.sampledIdentifierDigest,
      measurements: measurements,
      comparison: PreviewCardsBenchmarkReport.comparison(measurements),
      validation: validation
    )
  }

  private static func validation(
    plan: PreviewCardsSamplePlan,
    measurements: [PreviewCardsBenchmarkReport.Measurement],
    availableVideoCount: Int
  ) throws -> PreviewCardsBenchmarkReport.Validation {
    let candidateMeasurements = measurements.filter {
      $0.strategy == .photoAssetThumbnailStore
    }
    let everyStripBecameRenderable =
      measurements.count == plan.runs.count
      && measurements.allSatisfy { measurement in
        measurement.load.renderableCount == measurement.load.requestedCount
          && measurement.load.allStripRenderableMilliseconds != nil
      }
    let everyRequestCompletedExactly =
      measurements.count == plan.runs.count
      && measurements.allSatisfy { measurement in
        measurement.load.finalCount == measurement.load.requestedCount
          && measurement.load.failureCount == 0
          && measurement.load.timedOutCount == 0
      }
    let matchingRequestedAndFinalDigests = measurements.allSatisfy { measurement in
      measurement.load.requestedIdentifierDigest == measurement.assignmentIdentifierDigest
        && measurement.load.finalIdentifierDigest == measurement.load.requestedIdentifierDigest
    }
    let validDecodedDimensions = measurements.allSatisfy { measurement in
      measurement.load.invalidDimensionCount == 0
        && (measurement.load.finalDimensions?.totalDecodedPixels ?? 0) > 0
    }
    let noUnexpectedOrStaleEvents = measurements.allSatisfy { measurement in
      measurement.load.unexpectedEventCount == 0 && measurement.load.staleEventCount == 0
    }
    let candidateStoreSchedulerQuiescent =
      candidateMeasurements.count * 2 == measurements.count
      && candidateMeasurements.allSatisfy { measurement in
        guard let metrics = measurement.storeMetricsAfterCleanup else {
          return false
        }
        return metrics.assetFetchScheduler.activeBatchPriority == nil
          && metrics.assetFetchScheduler.queuedPreheatIdentifierCount == 0
          && metrics.assetFetchScheduler.queuedVisibleIdentifierCount == 0
          && metrics.preheat.activeKeyCount == 0
          && metrics.preheat.pendingKeyCount == 0
      }
    let candidatePreheatUnused = candidateMeasurements.allSatisfy {
      $0.storeMetricsAtTerminal?.preheat == .zero
    }
    let noRawIdentifiersEncoded = try ProfileAsset.identifiersAbsent(
      from: measurements, assets: plan.runs.lazy.flatMap(\.assignment.assets))
    let result = PreviewCardsBenchmarkReport.Validation(
      globallyDisjointAssignments: plan.hasGloballyDisjointAssignments,
      counterbalancedRecencyExecutionAndGeometry: plan.isFullyCounterbalanced,
      mixedMediaCoverage: plan.sampledImageCount > 0
        && (availableVideoCount == 0 || plan.sampledVideoCount > 0),
      everyStripBecameRenderable: everyStripBecameRenderable,
      everyRequestCompletedExactly: everyRequestCompletedExactly,
      matchingRequestedAndFinalDigests: matchingRequestedAndFinalDigests,
      validDecodedDimensions: validDecodedDimensions,
      noUnexpectedOrStaleEvents: noUnexpectedOrStaleEvents,
      candidateStoreSchedulerQuiescent: candidateStoreSchedulerQuiescent,
      candidatePreheatUnused: candidatePreheatUnused,
      noRawIdentifiersEncoded: noRawIdentifiersEncoded
    )
    let checks = [
      ("globally disjoint assignments", result.globallyDisjointAssignments),
      (
        "independent recency/execution/geometry counterbalance",
        result.counterbalancedRecencyExecutionAndGeometry
      ),
      ("available mixed-media coverage", result.mixedMediaCoverage),
      ("all strips renderable", result.everyStripBecameRenderable),
      ("exact terminal results", result.everyRequestCompletedExactly),
      ("identifier digest parity", result.matchingRequestedAndFinalDigests),
      ("decoded dimensions", result.validDecodedDimensions),
      ("unexpected/stale events", result.noUnexpectedOrStaleEvents),
      ("candidate scheduler quiescence", result.candidateStoreSchedulerQuiescent),
      ("candidate preheat unused", result.candidatePreheatUnused),
      ("aggregate-only identifier privacy", result.noRawIdentifiersEncoded),
    ]
    if let failed = checks.first(where: { !$0.1 }) {
      throw PreviewCardsBenchmarkError.invalidReport(reason: failed.0)
    }
    return result
  }

  private func measure(
    run: PreviewCardsSamplePlan.Run, keys: [PhotoAssetThumbnailRequestKey],
    timeoutMilliseconds: Int, rssSampleIntervalMilliseconds: Int
  ) async throws -> PreviewCardsBenchmarkReport.Measurement {
    let queue = DispatchQueue(
      label: "com.jonluca.palate.photos-profiler.preview-cards.\(run.strategy.rawValue).\(run.iteration)",
      qos: .userInitiated)
    let candidate = run.strategy == .photoAssetThumbnailStore
      ? InitialImageCandidateLoader(callbackQueue: queue) : nil
    let loader: any ImageBenchmarkLoader = candidate ?? InitialImageBaselineLoader(callbackQueue: queue)
    let sampler = ResidentMemorySampler(
      sampleIntervalMilliseconds: rssSampleIntervalMilliseconds,
      unavailable: PreviewCardsBenchmarkError.residentMemoryUnavailable)
    try await sampler.start()
    do {
      let session = ImageMeasurementSession(
        callbackQueue: queue, timeoutMilliseconds: timeoutMilliseconds,
        accumulator: ImageMeasurementAccumulator(
          requests: keys, cardCount: run.assignment.cards.count, displayDegradedImages: false),
        recordQueuedEvents: true, onRenderable: { sampler.capture(.allStripRenderable) },
        onFinal: { sampler.capture(.allFinal) }
      ) { accumulator, elapsed in
        accumulator.makeMeasurement(allTerminalMilliseconds: elapsed)
      }
      let load = await session.run { loader.request(keys: keys, receive: $0) }
      try Task.checkCancellation()
      try Self.validate(load, run: run)
      var terminal: PhotoAssetThumbnailStoreMetrics?
      var cleaned: PhotoAssetThumbnailStoreMetrics?
      if let candidate {
        let metrics = try await candidate.idleMetrics(
          timeoutMilliseconds: timeoutMilliseconds,
          onTimeout: PreviewCardsBenchmarkError.invalidMeasurement(
            strategy: run.strategy, iteration: run.iteration, reason: "asset fetches did not finish before cleanup"))
        try Self.validatePreheatUnused(metrics, run: run)
        terminal = metrics
        await candidate.clear()
        let afterCleanup = await candidate.readMetrics()
        try Self.validateSchedulerQuiescent(afterCleanup, run: run)
        cleaned = afterCleanup
      }
      sampler.capture(.afterTeardown)
      let memory = try await sampler.stop()
      try Self.validateMemory(memory, run: run)
      return Self.measurement(
        run: run, load: load, metricsAtTerminal: terminal, metricsAfterCleanup: cleaned, memory: memory)
    } catch {
      await candidate?.clear()
      _ = try? await sampler.stop()
      throw error
    }
  }

  private static func measurement(
    run: PreviewCardsSamplePlan.Run,
    load: PreviewCardsBenchmarkReport.LoadMeasurement,
    metricsAtTerminal: PhotoAssetThumbnailStoreMetrics?,
    metricsAfterCleanup: PhotoAssetThumbnailStoreMetrics?,
    memory: ResidentMemorySampler.Snapshot
  ) -> PreviewCardsBenchmarkReport.Measurement {
    PreviewCardsBenchmarkReport.Measurement(
      strategy: run.strategy,
      iteration: run.iteration,
      recencySlot: run.recencySlot,
      executionPosition: run.executionPosition,
      cardArities: run.assignment.arities,
      assignmentIdentifierDigest: run.assignment.identifierDigest,
      assignmentOrderedIdentifierDigest: run.assignment.orderedIdentifierDigest,
      assignmentImageCount: run.assignment.imageCount,
      assignmentVideoCount: run.assignment.videoCount,
      load: load,
      storeMetricsAtTerminal: metricsAtTerminal.map(
        ThumbnailScrollBenchmarkReport.StoreMetrics.init
      ),
      storeMetricsAfterCleanup: metricsAfterCleanup.map(
        ThumbnailScrollBenchmarkReport.StoreMetrics.init
      ),
      memory: PreviewCardsBenchmarkReport.MemoryMeasurement(memory)
    )
  }

  static func validate(
    _ load: PreviewCardsBenchmarkReport.LoadMeasurement,
    run: PreviewCardsSamplePlan.Run
  ) throws {
    let expectedCount = run.assignment.assets.count
    let reason: String?
    if load.requestedCount != expectedCount {
      reason = "requested count did not match the assigned card assets"
    } else if load.cardCount != run.assignment.cards.count {
      reason = "card count did not match the assigned visible cards"
    } else if load.degradedAssetCount != 0 || load.degradedEventCount != 0 {
      reason = "the high-quality-only card path received a degraded image"
    } else if load.renderableCount != expectedCount || load.allStripRenderableMilliseconds == nil {
      reason = "the full visible card strip did not become renderable"
    } else if load.finalCount != expectedCount || load.allFinalMilliseconds == nil {
      reason = "the full visible card strip did not produce final images"
    } else if load.failureCount != 0 || load.timedOutCount != 0 {
      reason = "the visible card strip recorded a failure or timeout"
    } else if load.unexpectedEventCount != 0 || load.staleEventCount != 0 {
      reason = "the visible card strip received an unexpected or stale event"
    } else if load.invalidDimensionCount != 0 {
      reason = "the visible card strip received an invalid decoded dimension"
    } else if load.requestedIdentifierDigest != run.assignment.identifierDigest {
      reason = "requested identifier digest did not match the assignment"
    } else if load.finalIdentifierDigest != load.requestedIdentifierDigest {
      reason = "final identifier digest did not match the requested digest"
    } else if (load.finalDimensions?.totalDecodedPixels ?? 0) <= 0 {
      reason = "final decoded dimensions were unavailable"
    } else {
      reason = nil
    }
    if let reason {
      throw PreviewCardsBenchmarkError.invalidMeasurement(
        strategy: run.strategy,
        iteration: run.iteration,
        reason: reason
      )
    }
  }

  private static func validatePreheatUnused(
    _ metrics: PhotoAssetThumbnailStoreMetrics,
    run: PreviewCardsSamplePlan.Run
  ) throws {
    guard metrics.preheat == .zero else {
      throw PreviewCardsBenchmarkError.invalidMeasurement(
        strategy: run.strategy,
        iteration: run.iteration,
        reason: "the cold preview-card candidate unexpectedly used preheat state"
      )
    }
  }

  private static func validateSchedulerQuiescent(
    _ metrics: PhotoAssetThumbnailStoreMetrics,
    run: PreviewCardsSamplePlan.Run
  ) throws {
    guard metrics.assetFetchScheduler.isQuiescent,
      metrics.preheat.activeKeyCount == 0,
      metrics.preheat.pendingKeyCount == 0
    else {
      throw PreviewCardsBenchmarkError.invalidMeasurement(
        strategy: run.strategy,
        iteration: run.iteration,
        reason: "the candidate store was not physically quiescent after cleanup"
      )
    }
  }

  private static func validateMemory(
    _ snapshot: ResidentMemorySampler.Snapshot,
    run: PreviewCardsSamplePlan.Run
  ) throws {
    guard snapshot.readings[.allStripRenderable] != nil,
      snapshot.readings[.allFinal] != nil,
      snapshot.readings[.afterTeardown] != nil,
      snapshot.sampleCount >= 5
    else {
      throw PreviewCardsBenchmarkError.invalidMeasurement(
        strategy: run.strategy,
        iteration: run.iteration,
        reason: "one or more required sampled RSS checkpoints were unavailable"
      )
    }
  }

  private static func requests(
    for assignment: PreviewCardsSamplePlan.Assignment,
    geometry: PreviewCardsGeometry
  ) throws -> [PhotoAssetThumbnailRequestKey] {
    try assignment.cards.flatMap { card in
      let target = try geometry.target(for: card.arity)
      return try card.assets.map { asset in
        try PhotoAssetThumbnailRequestKey(assetIdentifier: asset.identifier, target: target)
      }
    }
  }
}
