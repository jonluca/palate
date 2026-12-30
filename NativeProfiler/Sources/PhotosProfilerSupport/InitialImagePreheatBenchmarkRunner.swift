import BatchAssetInfoCore
import Foundation

public struct InitialImagePreheatBenchmarkRunner: Sendable {
  public init() {}

  public func run(arguments: ProfilerArguments) async throws -> InitialImagePreheatBenchmarkReport {
    let (plan, target, available) = try RecentPhotoSample.initialImages(arguments, preheat: true)
    let measurements = try await plan.measurements { trial in
      try await measure(
        arm: trial.isCandidate ? .windowedPreheat : .control,
        assignment: trial.assignment, imageCount: trial.pair.imageCount,
        iteration: trial.pair.iteration, executedFirst: trial.executedFirst,
        target: target, timeoutMilliseconds: arguments.initialImageTimeoutMilliseconds)
    }
    let budget = PhotoAssetThumbnailPreheatBudget.windowedV1
    return InitialImagePreheatBenchmarkReport(
      schemaVersion: 2,
      configuration: InitialImagePreheatBenchmarkReport.Configuration(
        imageCounts: arguments.initialImageCounts,
        pixelWidth: target.pixelWidth,
        pixelHeight: target.pixelHeight,
        iterations: arguments.initialImageIterations,
        timeoutMilliseconds: arguments.initialImageTimeoutMilliseconds,
        networkAccessAllowed: true,
        leadWindowMatchesTargetCount: true,
        preheatEstimatedBytesPerPixel: PhotoAssetThumbnailPreheatBudget.estimatedBytesPerPixel,
        preheatMaximumPixelCount: budget.maximumPixelCount,
        preheatMaximumEstimatedByteCount: budget.maximumEstimatedByteCount,
        preheatMaximumKeyCount: budget.maximumKeyCount
      ),
      availableRecentImageCount: available,
      sampledIdentifierCount: plan.sampledIdentifierCount,
      sampledIdentifierDigest: plan.sampledIdentifierDigest,
      disjointLeadAndTargetWindows: true,
      measurements: measurements,
      comparisons: arguments.initialImageCounts.map { imageCount in
        InitialImagePreheatBenchmarkReport.comparison(
          imageCount: imageCount,
          measurements: measurements
        )
      }
    )
  }

  private func measure(
    arm: InitialImagePreheatBenchmarkReport.Arm,
    assignment: InitialImageSamplePlan.Assignment,
    imageCount: Int,
    iteration: Int,
    executedFirst: Bool,
    target: PhotoAssetThumbnailTarget,
    timeoutMilliseconds: Int
  ) async throws -> InitialImagePreheatBenchmarkReport.Measurement {
    let callbackQueue = DispatchQueue(
      label:
        "com.jonluca.palate.photos-profiler.initial-image-preheat.\(arm.rawValue).\(iteration)",
      qos: .userInitiated
    )
    let loader = InitialImageCandidateLoader(callbackQueue: callbackQueue)
    func keys(_ identifiers: [String]) throws -> [PhotoAssetThumbnailRequestKey] {
      try identifiers.map { try PhotoAssetThumbnailRequestKey(assetIdentifier: $0, target: target) }
    }
    let leadKeys = try keys(assignment.leadIdentifiers)
    let targetKeys = try keys(assignment.targetIdentifiers)
    let startedAt = DispatchTime.now().uptimeNanoseconds
    func elapsed(through end: UInt64 = DispatchTime.now().uptimeNanoseconds) -> Double {
      Double(end - startedAt) / 1_000_000
    }

    struct Window {
      let load: InitialImageBenchmarkReport.Measurement
      let metrics: PhotoAssetThumbnailStoreMetrics
      let start: Double
      let end: Double
      let validated: Double
      let metricsCaptured: Double
    }

    func measureWindow(_ keys: [PhotoAssetThumbnailRequestKey], phase: String) async throws -> Window {
      try Task.checkCancellation()
      let start = elapsed()
      let session = ImageMeasurementSession(
        callbackQueue: callbackQueue, imageCount: imageCount, iteration: iteration,
        samplePosition: assignment.position, timeoutMilliseconds: timeoutMilliseconds,
        requestedIdentifiers: keys.map(\.assetIdentifier))
      let timed = await session.runWithTerminalTimestamp { loader.request(keys: keys, receive: $0) }
      try Task.checkCancellation()
      try Self.validate(timed.measurement, arm: arm, phase: phase)
      let validated = elapsed()
      let metrics = await loader.readMetrics()
      let captured = elapsed()
      try Self.validate(metrics, arm: arm, phase: phase, iteration: iteration)
      return Window(
        load: timed.measurement, metrics: metrics, start: start,
        end: elapsed(through: timed.terminalUptimeNanoseconds), validated: validated, metricsCaptured: captured)
    }

    var submitted: Double?
    if arm == .windowedPreheat {
      loader.preheat(keys: targetKeys)
      submitted = elapsed()
    }
    let lead: Window
    let destination: Window
    do {
      lead = try await measureWindow(leadKeys, phase: "lead")
      destination = try await measureWindow(targetKeys, phase: "target")
    } catch {
      await loader.clear()
      throw error
    }
    await loader.clear()
    return .init(
      arm: arm, imageCount: imageCount, iteration: iteration,
      samplePosition: assignment.position, executedFirst: executedFirst,
      lead: .init(
        requestedIdentifierDigest: lead.load.requestedIdentifierDigest,
        finalIdentifierDigest: lead.load.finalIdentifierDigest,
        requestedCount: lead.load.requestedCount, finalCount: lead.load.finalCount,
        failureCount: lead.load.failureCount, timedOutCount: lead.load.timedOutCount,
        elapsedMilliseconds: lead.load.allTerminalMilliseconds),
      target: destination.load,
      continuousTiming: .init(
        elapsedThroughTargetTerminalMilliseconds: destination.end,
        phaseMarkers: .init(
          preheatSubmittedMilliseconds: submitted,
          leadRequestStartedMilliseconds: lead.start, leadTerminalMilliseconds: lead.end,
          leadValidationCompletedMilliseconds: lead.validated, metricsAfterLeadCapturedMilliseconds: lead.metricsCaptured,
          targetRequestStartedMilliseconds: destination.start, targetTerminalMilliseconds: destination.end,
          targetValidationCompletedMilliseconds: destination.validated,
          metricsAfterTargetCapturedMilliseconds: destination.metricsCaptured)),
      metricsAfterLead: .init(lead.metrics), metricsAfterTarget: .init(destination.metrics))
  }

  static func validate(
    _ measurement: InitialImageBenchmarkReport.Measurement,
    arm: InitialImagePreheatBenchmarkReport.Arm,
    phase: String
  ) throws {
    if let reason = measurement.validationFailure(requireFinalImages: true) {
      throw InitialImageBenchmarkError.invalidMeasurement(
        strategy: measurement.strategy, iteration: measurement.iteration, reason: "\(arm.rawValue) \(phase) \(reason)")
    }
  }

  static func validate(
    _ metrics: PhotoAssetThumbnailStoreMetrics,
    arm: InitialImagePreheatBenchmarkReport.Arm,
    phase: String,
    iteration: Int
  ) throws {
    let scheduler = metrics.assetFetchScheduler
    let scheduledBatchCount = scheduler.preheatBatchCount + scheduler.visibleBatchCount
    let scheduledIdentifierCount =
      scheduler.preheatBatchIdentifierCount + scheduler.visibleBatchIdentifierCount
    let reason: String?
    if metrics.assetFetchBatchCount != scheduledBatchCount {
      reason =
        "\(phase) aggregate asset-fetch batch count \(metrics.assetFetchBatchCount) did not match scheduler count \(scheduledBatchCount)"
    } else if metrics.assetFetchIdentifierCount != scheduledIdentifierCount {
      reason =
        "\(phase) aggregate asset-fetch identifier count \(metrics.assetFetchIdentifierCount) did not match scheduler count \(scheduledIdentifierCount)"
    } else if !scheduler.isQuiescent {
      reason =
        "\(phase) asset-fetch scheduler was not quiescent (active=\(scheduler.activeBatchPriority?.rawValue ?? "none"), queuedVisible=\(scheduler.queuedVisibleIdentifierCount), queuedPreheat=\(scheduler.queuedPreheatIdentifierCount))"
    } else {
      reason = nil
    }

    if let reason {
      throw InitialImageBenchmarkError.invalidMeasurement(
        strategy: .batchedThumbnailStore,
        iteration: iteration,
        reason: "\(arm.rawValue): \(reason)"
      )
    }
  }
}
