import BatchAssetInfoCore
import Foundation

public struct ThumbnailScrollBenchmarkRunner: Sendable {
  private static let columnCount = 3
  private static let targetVideoStride = 6

  public init() {}

  public func run(arguments: ProfilerArguments) async throws -> ThumbnailScrollBenchmarkReport {
    let requiredIdentifierCount = try ThumbnailScrollSamplePlan.requiredIdentifierCount(
      columnCount: Self.columnCount,
      visibleRowCount: arguments.thumbnailScrollVisibleRowCount,
      aheadRowCount: arguments.thumbnailScrollAheadRowCount,
      behindRowCount: arguments.thumbnailScrollBehindRowCount,
      flingTransitionCount: arguments.thumbnailScrollFlingTransitionCount,
      iterations: arguments.thumbnailScrollIterations
    )
    let assetSample = RecentPhotoSample(
      limit: requiredIdentifierCount, videoStride: Self.targetVideoStride, firstVideo: Self.targetVideoStride - 1)
    let plan = try ThumbnailScrollSamplePlan(
      assets: assetSample.assets,
      columnCount: Self.columnCount,
      visibleRowCount: arguments.thumbnailScrollVisibleRowCount,
      aheadRowCount: arguments.thumbnailScrollAheadRowCount,
      behindRowCount: arguments.thumbnailScrollBehindRowCount,
      flingTransitionCount: arguments.thumbnailScrollFlingTransitionCount,
      iterations: arguments.thumbnailScrollIterations
    )
    let target = try PhotoAssetThumbnailTarget(
      pixelWidth: arguments.thumbnailScrollPixelWidth,
      pixelHeight: arguments.thumbnailScrollPixelHeight
    )

    var measurements: [ThumbnailScrollBenchmarkReport.Measurement] = []
    measurements.reserveCapacity(plan.runs.count)
    for run in plan.runs {
      try Task.checkCancellation()
      measurements.append(
        try await measure(
          run: run,
          target: target,
          timeoutMilliseconds: arguments.thumbnailScrollTimeoutMilliseconds,
          rssSampleIntervalMilliseconds: arguments.thumbnailScrollRssSampleIntervalMilliseconds
        )
      )
    }

    guard try ProfileAsset.identifiersAbsent(from: measurements, assets: assetSample.assets) else {
      throw ThumbnailScrollBenchmarkError.identifierInReport
    }
    let budget = PhotoAssetThumbnailPreheatBudget.windowedV1
    return ThumbnailScrollBenchmarkReport(
      schemaVersion: 1,
      configuration: ThumbnailScrollBenchmarkReport.Configuration(
        columnCount: Self.columnCount,
        visibleRowCount: arguments.thumbnailScrollVisibleRowCount,
        aheadRowCount: arguments.thumbnailScrollAheadRowCount,
        behindRowCount: arguments.thumbnailScrollBehindRowCount,
        flingTransitionCount: arguments.thumbnailScrollFlingTransitionCount,
        pixelWidth: target.pixelWidth,
        pixelHeight: target.pixelHeight,
        iterations: arguments.thumbnailScrollIterations,
        timeoutMilliseconds: arguments.thumbnailScrollTimeoutMilliseconds,
        rssSampleIntervalMilliseconds: arguments.thumbnailScrollRssSampleIntervalMilliseconds,
        networkAccessAllowed: true,
        contentMode: "aspect-fill",
        requestSubmissionOrder:
          "visible request first, then the arm-specific preheat candidate ordering",
        workloadShape:
          "burst-forward: current visible, immediate speculative window replacements, then destination visible",
        preheatMaximumKeyCount: budget.maximumKeyCount,
        preheatMaximumPixelCount: budget.maximumPixelCount,
        preheatMaximumEstimatedByteCount: budget.maximumEstimatedByteCount,
        preheatEstimatedBytesPerPixel: PhotoAssetThumbnailPreheatBudget.estimatedBytesPerPixel
      ),
      mediaCoverage: ThumbnailScrollBenchmarkReport.MediaCoverage(
        supportedMediaTypes: ["image", "video"],
        videoThumbnailRequestPath:
          "PHCachingImageManager.requestImage(for:targetSize:contentMode:options:resultHandler:)",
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
      assetsPerAssignment: plan.assetsPerAssignment,
      measurements: measurements,
      comparisons: ThumbnailScrollBenchmarkReport.comparisons(measurements),
      validation: ThumbnailScrollBenchmarkReport.Validation(
        globallyDisjointAssignments: true,
        everyVisibleWindowCompletedExactly: true,
        noRawIdentifiersEncoded: true,
        logicalPreheatEmptyAfterEnd: true,
        schedulerStateEmptyAfterCacheCleanup: true
      )
    )
  }

  private func measure(
    run: ThumbnailScrollSamplePlan.Run,
    target: PhotoAssetThumbnailTarget,
    timeoutMilliseconds: Int,
    rssSampleIntervalMilliseconds: Int
  ) async throws -> ThumbnailScrollBenchmarkReport.Measurement {
    let callbackQueue = DispatchQueue(
      label:
        "com.jonluca.palate.photos-profiler.thumbnail-scroll.\(run.arm.rawValue).\(run.iteration)",
      qos: .userInitiated
    )
    let loader = InitialImageCandidateLoader(callbackQueue: callbackQueue)
    let sampler = ResidentMemorySampler(
      sampleIntervalMilliseconds: rssSampleIntervalMilliseconds,
      unavailable: ThumbnailScrollBenchmarkError.residentMemoryUnavailable)
    let currentKeys = try Self.keys(assets: run.assignment.currentVisibleAssets, target: target)
    let nextKeys = try Self.keys(assets: run.assignment.nextVisibleAssets, target: target)
    let windows = try Self.preheatWindows(for: run, target: target)
    func start(_ keys: Keys, at checkpoint: ResidentMemorySampler.Checkpoint) async
      -> ImageMeasurementSession<InitialImageBenchmarkReport.Measurement>
    {
      let session = ImageMeasurementSession(
        callbackQueue: callbackQueue, imageCount: keys.count, iteration: run.iteration,
        samplePosition: run.recencySlot < 2 ? .earlier : .later,
        timeoutMilliseconds: timeoutMilliseconds, requestedIdentifiers: keys.map(\.assetIdentifier)
      ) { sampler.capture(checkpoint) }
      await session.start { loader.request(keys: keys, receive: $0) }
      return session
    }

    try await sampler.start()
    let startedAt = DispatchTime.now().uptimeNanoseconds
    func elapsed(through end: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Double {
      Double(end - startedAt) / 1_000_000
    }
    func preheat(_ keys: Keys) -> Double? {
      guard run.arm != .control else { return nil }
      loader.preheat(keys: keys)
      return elapsed()
    }
    do {
      let currentSession = await start(currentKeys, at: .currentVisibleTerminal)
      let currentRequestSubmittedMilliseconds = elapsed()
      let initialPreheatSubmittedMilliseconds = preheat(windows.initial)
      for keys in windows.rapid { loader.preheat(keys: keys) }
      let rapidUpdatesSubmittedMilliseconds = windows.rapid.isEmpty ? nil : elapsed()
      let nextSession = await start(nextKeys, at: .nextVisibleTerminal)
      let nextRequestSubmittedMilliseconds = elapsed()
      let nextPreheatSubmittedMilliseconds = preheat(windows.next)

      async let currentResult = currentSession.result()
      async let nextResult = nextSession.result()
      let (timedCurrent, timedNext) = await (currentResult, nextResult)
      try Task.checkCancellation()
      try Self.validate(timedCurrent.measurement, arm: run.arm, phase: "current-visible")
      try Self.validate(timedNext.measurement, arm: run.arm, phase: "next-visible")
      let validationCompletedMilliseconds = elapsed()

      let metricsAfterVisibleWindows = await loader.readMetrics()
      let metricsCapturedMilliseconds = elapsed()
      loader.endPreheat()
      let metricsAfterPreheatEnd = try await loader.idleMetrics(
        timeoutMilliseconds: timeoutMilliseconds,
        onTimeout: ThumbnailScrollBenchmarkError.invalidMeasurement(
          arm: run.arm, iteration: run.iteration, reason: "asset fetches did not finish before cleanup"))
      guard metricsAfterPreheatEnd.preheat.activeKeyCount == 0,
        metricsAfterPreheatEnd.preheat.pendingKeyCount == 0
      else {
        throw ThumbnailScrollBenchmarkError.invalidMeasurement(
          arm: run.arm,
          iteration: run.iteration,
          reason: "logical preheat state remained active after ending the lease"
        )
      }
      sampler.capture(.afterPreheatEnd)
      await loader.clear()
      let metricsAfterCacheCleanup = await loader.readMetrics()
      guard metricsAfterCacheCleanup.assetFetchScheduler.isQuiescent else {
        throw ThumbnailScrollBenchmarkError.invalidMeasurement(
          arm: run.arm,
          iteration: run.iteration,
          reason: "scheduler state remained active after cache invalidation"
        )
      }
      sampler.capture(.afterCacheCleanup)
      let memorySnapshot = try await sampler.stop()
      try Self.validateMemory(memorySnapshot, arm: run.arm, iteration: run.iteration)

      let currentEnd = elapsed(through: timedCurrent.terminalUptimeNanoseconds)
      let nextEnd = elapsed(through: timedNext.terminalUptimeNanoseconds)
      // Build the expected plans and digests only after timing and RSS collection finish.
      return ThumbnailScrollBenchmarkReport.Measurement(
        arm: run.arm,
        iteration: run.iteration,
        recencySlot: run.recencySlot,
        executionPosition: run.executionPosition,
        assignmentIdentifierDigest: run.assignment.identifierDigest,
        assignmentImageCount: run.assignment.imageCount,
        assignmentVideoCount: run.assignment.videoCount,
        rapidPreheatUpdateCount: windows.rapid.count,
        initialWindowPlan: Self.plannedWindow(keys: windows.initial),
        rapidWindowPlans: windows.rapid.map(Self.plannedWindow),
        nextWindowPlan: Self.plannedWindow(keys: windows.next),
        currentVisible: timedCurrent.measurement,
        nextVisible: timedNext.measurement,
        continuousTiming: ThumbnailScrollBenchmarkReport.ContinuousTiming(
          elapsedThroughNextVisibleTerminalMilliseconds: nextEnd,
          elapsedThroughAllIssuedVisibleTerminalsMilliseconds: max(currentEnd, nextEnd),
          phaseMarkers: ThumbnailScrollBenchmarkReport.PhaseMarkers(
            currentVisibleRequestSubmittedMilliseconds: currentRequestSubmittedMilliseconds,
            initialPreheatSubmittedMilliseconds: initialPreheatSubmittedMilliseconds,
            rapidPreheatUpdatesSubmittedMilliseconds: rapidUpdatesSubmittedMilliseconds,
            nextVisibleRequestSubmittedMilliseconds: nextRequestSubmittedMilliseconds,
            nextVisiblePreheatSubmittedMilliseconds: nextPreheatSubmittedMilliseconds,
            currentVisibleTerminalMilliseconds: currentEnd,
            nextVisibleTerminalMilliseconds: nextEnd,
            validationCompletedMilliseconds: validationCompletedMilliseconds,
            metricsCapturedMilliseconds: metricsCapturedMilliseconds
          )
        ),
        metricsAfterVisibleWindows: ThumbnailScrollBenchmarkReport.StoreMetrics(
          metricsAfterVisibleWindows
        ),
        metricsAfterPreheatEnd: ThumbnailScrollBenchmarkReport.StoreMetrics(
          metricsAfterPreheatEnd
        ),
        metricsAfterCacheCleanup: ThumbnailScrollBenchmarkReport.StoreMetrics(
          metricsAfterCacheCleanup
        ),
        memory: ThumbnailScrollBenchmarkReport.MemoryMeasurement(memorySnapshot)
      )
    } catch {
      await loader.clear()
      _ = try? await sampler.stop()
      throw error
    }
  }

  typealias Keys = [PhotoAssetThumbnailRequestKey]

  static func preheatWindows(for run: ThumbnailScrollSamplePlan.Run, target: PhotoAssetThumbnailTarget)
    throws -> (initial: Keys, rapid: [Keys], next: Keys)
  {
    guard run.arm != .control else { return ([], [], []) }
    let last = run.assignment.flingTransitionCount
    func window(_ step: Int) throws -> Keys {
      try keys(assets: run.assignment.candidateAssets(for: run.arm, at: step), target: target)
    }
    return try (window(0), (1..<last).map(window), window(last))
  }

  static func plannedWindow(keys: Keys) -> ThumbnailScrollBenchmarkReport.PlannedWindow {
    var digest = ThumbnailScrollOrderedIdentifierDigest()
    for key in keys {
      digest.add(key.assetIdentifier)
    }

    var planner = PhotoAssetThumbnailPreheatPlanner()
    let selection = planner.transition(to: keys, budget: .windowedV1, generation: 0)
    return ThumbnailScrollBenchmarkReport.PlannedWindow(
      requestedCandidateCount: keys.count,
      requestedCandidateOrderedDigest: digest.signature,
      expectedMaximumSelectedKeyCount: selection.activeKeys.count,
      expectedMaximumSelectedPixelCount: selection.activePixelCount,
      expectedMaximumSelectedEstimatedByteCount: selection.activeEstimatedByteCount)
  }

  private static func keys(
    assets: [ThumbnailScrollSamplePlan.Asset],
    target: PhotoAssetThumbnailTarget
  ) throws -> Keys {
    try assets.map { asset in
      try PhotoAssetThumbnailRequestKey(assetIdentifier: asset.identifier, target: target)
    }
  }

  static func validate(
    _ measurement: InitialImageBenchmarkReport.Measurement,
    arm: ThumbnailScrollBenchmarkArm,
    phase: String
  ) throws {
    if let reason = measurement.validationFailure(requireFinalImages: true) {
      throw ThumbnailScrollBenchmarkError.invalidMeasurement(
        arm: arm, iteration: measurement.iteration, reason: "\(phase) \(reason)")
    }
  }

  private static func validateMemory(
    _ snapshot: ResidentMemorySampler.Snapshot,
    arm: ThumbnailScrollBenchmarkArm,
    iteration: Int
  ) throws {
    guard snapshot.readings[.currentVisibleTerminal] != nil,
      snapshot.readings[.nextVisibleTerminal] != nil,
      snapshot.nextVisibleTerminalSampledPeakBytes != nil,
      snapshot.readings[.afterPreheatEnd] != nil,
      snapshot.readings[.afterCacheCleanup] != nil,
      snapshot.sampleCount >= 5
    else {
      throw ThumbnailScrollBenchmarkError.invalidMeasurement(
        arm: arm,
        iteration: iteration,
        reason: "one or more required sampled RSS checkpoints were unavailable"
      )
    }
  }
}
