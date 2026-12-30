import BatchAssetInfoCore
import Foundation
import ProfilerCore

public struct ThumbnailScrollBenchmarkReport: Encodable, Sendable {
  public struct Configuration: Encodable, Sendable {
    public let columnCount: Int
    public let visibleRowCount: Int
    public let aheadRowCount: Int
    public let behindRowCount: Int
    public let flingTransitionCount: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let iterations: Int
    public let timeoutMilliseconds: Int
    public let rssSampleIntervalMilliseconds: Int
    public let networkAccessAllowed: Bool
    public let contentMode: String
    public let requestSubmissionOrder: String
    public let workloadShape: String
    public let preheatMaximumKeyCount: Int
    public let preheatMaximumPixelCount: UInt64
    public let preheatMaximumEstimatedByteCount: UInt64
    public let preheatEstimatedBytesPerPixel: UInt64
  }

  public struct MediaCoverage: Encodable, Sendable {
    public let supportedMediaTypes: [String]
    public let videoThumbnailRequestPath: String
    public let availableImageCount: Int
    public let availableVideoCount: Int
    public let sampledImageCount: Int
    public let sampledVideoCount: Int
    public let imagesOnlyLimitation: String?
  }

  public struct AssetFetchSchedulerMetrics: Encodable, Equatable, Sendable {
    public let supersededPreheatBatchCount: Int
    public let supersededPreheatIdentifierCount: Int
    public let visiblePromotionIdentifierCount: Int
    public let removedQueuedVisibleIdentifierCount: Int
    public let invalidatedInFlightBatchCount: Int
    public let invalidatedInFlightIdentifierCount: Int
    public let maximumQueuedPreheatIdentifierCount: Int
    public let maximumQueuedVisibleIdentifierCount: Int
    public let preheatBatchCount: Int
    public let preheatBatchIdentifierCount: Int
    public let visibleBatchCount: Int
    public let visibleBatchIdentifierCount: Int
    public let activeBatchPriority: String?
    public let queuedPreheatIdentifierCount: Int
    public let queuedVisibleIdentifierCount: Int

    init(_ metrics: PhotoAssetThumbnailAssetFetchSchedulerMetrics) {
      supersededPreheatBatchCount = metrics.supersededPreheatBatchCount
      supersededPreheatIdentifierCount = metrics.supersededPreheatIdentifierCount
      visiblePromotionIdentifierCount = metrics.visiblePromotionIdentifierCount
      removedQueuedVisibleIdentifierCount = metrics.removedQueuedVisibleIdentifierCount
      invalidatedInFlightBatchCount = metrics.invalidatedInFlightBatchCount
      invalidatedInFlightIdentifierCount = metrics.invalidatedInFlightIdentifierCount
      maximumQueuedPreheatIdentifierCount = metrics.maximumQueuedPreheatIdentifierCount
      maximumQueuedVisibleIdentifierCount = metrics.maximumQueuedVisibleIdentifierCount
      preheatBatchCount = metrics.preheatBatchCount
      preheatBatchIdentifierCount = metrics.preheatBatchIdentifierCount
      visibleBatchCount = metrics.visibleBatchCount
      visibleBatchIdentifierCount = metrics.visibleBatchIdentifierCount
      activeBatchPriority = metrics.activeBatchPriority?.rawValue
      queuedPreheatIdentifierCount = metrics.queuedPreheatIdentifierCount
      queuedVisibleIdentifierCount = metrics.queuedVisibleIdentifierCount
    }
  }

  public typealias PreheatMetrics = PhotoAssetThumbnailPreheatRuntimeMetrics

  public struct StoreMetrics: Encodable, Equatable, Sendable {
    public let assetFetchBatchCount: Int
    public let assetFetchIdentifierCount: Int
    public let imageRequestCount: Int
    public let assetFetchScheduler: AssetFetchSchedulerMetrics
    public let preheat: PreheatMetrics

    init(_ metrics: PhotoAssetThumbnailStoreMetrics) {
      assetFetchBatchCount = metrics.assetFetchBatchCount
      assetFetchIdentifierCount = metrics.assetFetchIdentifierCount
      imageRequestCount = metrics.imageRequestCount
      assetFetchScheduler = AssetFetchSchedulerMetrics(metrics.assetFetchScheduler)
      preheat = metrics.preheat
    }
  }

  public struct PlannedWindow: Encodable, Equatable, Sendable {
    public let requestedCandidateCount: Int
    public let requestedCandidateOrderedDigest: String
    public let expectedMaximumSelectedKeyCount: Int
    public let expectedMaximumSelectedPixelCount: UInt64
    public let expectedMaximumSelectedEstimatedByteCount: UInt64
  }

  public struct PhaseMarkers: Encodable, Equatable, Sendable {
    public let currentVisibleRequestSubmittedMilliseconds: Double
    public let initialPreheatSubmittedMilliseconds: Double?
    public let rapidPreheatUpdatesSubmittedMilliseconds: Double?
    public let nextVisibleRequestSubmittedMilliseconds: Double
    public let nextVisiblePreheatSubmittedMilliseconds: Double?
    public let currentVisibleTerminalMilliseconds: Double
    public let nextVisibleTerminalMilliseconds: Double
    public let validationCompletedMilliseconds: Double
    public let metricsCapturedMilliseconds: Double
  }

  public struct ContinuousTiming: Encodable, Equatable, Sendable {
    /// Destination latency; the intentionally uncancelled current window may finish later.
    public let elapsedThroughNextVisibleTerminalMilliseconds: Double
    public let elapsedThroughAllIssuedVisibleTerminalsMilliseconds: Double
    public let phaseMarkers: PhaseMarkers
  }

  public struct MemoryMeasurement: Encodable, Equatable, Sendable {
    public let source: String
    public let units: String
    public let sameProcessAllocatorAndPhotoKitCachesMayCarryAcrossArms: Bool
    public let baselineRssBytes: UInt64
    public let currentVisibleTerminalRssBytes: UInt64?
    public let nextVisibleTerminalRssBytes: UInt64?
    public let afterPreheatEndRssBytes: UInt64?
    public let afterCacheCleanupRssBytes: UInt64?
    public let sampledPeakRssBytes: UInt64
    public let sampledPeakThroughNextVisibleTerminalRssBytes: UInt64?
    public let currentVisibleTerminalDeltaBytes: Int64?
    public let nextVisibleTerminalDeltaBytes: Int64?
    public let afterPreheatEndDeltaBytes: Int64?
    public let afterCacheCleanupDeltaBytes: Int64?
    public let sampledPeakDeltaBytes: Int64
    public let sampledPeakThroughNextVisibleTerminalDeltaBytes: Int64?
    public let sampleCount: Int

    init(_ snapshot: ResidentMemorySampler.Snapshot) {
      source = "mach_task_basic_info.resident_size"
      units = "bytes"
      sameProcessAllocatorAndPhotoKitCachesMayCarryAcrossArms = true
      baselineRssBytes = snapshot.baselineBytes
      currentVisibleTerminalRssBytes = snapshot.readings[.currentVisibleTerminal]
      nextVisibleTerminalRssBytes = snapshot.readings[.nextVisibleTerminal]
      afterPreheatEndRssBytes = snapshot.readings[.afterPreheatEnd]
      afterCacheCleanupRssBytes = snapshot.readings[.afterCacheCleanup]
      sampledPeakRssBytes = snapshot.sampledPeakBytes
      sampledPeakThroughNextVisibleTerminalRssBytes =
        snapshot.nextVisibleTerminalSampledPeakBytes
      currentVisibleTerminalDeltaBytes = snapshot.readings[.currentVisibleTerminal].map(snapshot.delta)
      nextVisibleTerminalDeltaBytes = snapshot.readings[.nextVisibleTerminal].map(snapshot.delta)
      afterPreheatEndDeltaBytes = snapshot.readings[.afterPreheatEnd].map(snapshot.delta)
      afterCacheCleanupDeltaBytes = snapshot.readings[.afterCacheCleanup].map(snapshot.delta)
      sampledPeakDeltaBytes = snapshot.delta(snapshot.sampledPeakBytes)
      sampledPeakThroughNextVisibleTerminalDeltaBytes = snapshot.nextVisibleTerminalSampledPeakBytes.map(snapshot.delta)
      sampleCount = snapshot.sampleCount
    }
  }

  public struct Measurement: Encodable, Equatable, Sendable {
    public let arm: ThumbnailScrollBenchmarkArm
    public let iteration: Int
    public let recencySlot: Int
    public let executionPosition: Int
    public let assignmentIdentifierDigest: String
    public let assignmentImageCount: Int
    public let assignmentVideoCount: Int
    public let rapidPreheatUpdateCount: Int
    public let initialWindowPlan: PlannedWindow
    public let rapidWindowPlans: [PlannedWindow]
    public let nextWindowPlan: PlannedWindow
    public let currentVisible: InitialImageBenchmarkReport.Measurement
    public let nextVisible: InitialImageBenchmarkReport.Measurement
    public let continuousTiming: ContinuousTiming
    public let metricsAfterVisibleWindows: StoreMetrics
    public let metricsAfterPreheatEnd: StoreMetrics
    public let metricsAfterCacheCleanup: StoreMetrics
    public let memory: MemoryMeasurement
  }

  public struct ArmAggregate: Encodable, Equatable, Sendable {
    public let measurementCount: Int
    public let currentVisibleFinalCount: Int
    public let nextVisibleFinalCount: Int
    public let failureCount: Int
    public let timedOutCount: Int
    public let medianCurrentVisibleAllTerminalMilliseconds: Double?
    public let medianNextVisibleAllTerminalMilliseconds: Double?
    public let medianDestinationCycleMilliseconds: Double?
    public let medianAllIssuedVisibleTerminalsMilliseconds: Double?
    public let medianSampledPeakRssDeltaBytes: Double?
    public let maximumSampledPeakRssDeltaBytes: Int64?
    public let medianStartedKeyCount: Double?
    public let medianStoppedKeyCountAfterEnd: Double?
    public let medianSupersededPreheatIdentifierCount: Double?
    public let medianVisiblePromotionIdentifierCount: Double?
  }

  public struct ArmComparison: Encodable, Equatable, Sendable {
    public let arm: ThumbnailScrollBenchmarkArm
    public let aggregate: ArmAggregate
    public let currentVisibleSpeedupVersusControl: Double?
    public let nextVisibleSpeedupVersusControl: Double?
    public let destinationCycleSpeedupVersusControl: Double?
    public let allIssuedVisibleTerminalsSpeedupVersusControl: Double?
  }

  public struct Validation: Encodable, Sendable {
    public let globallyDisjointAssignments: Bool
    public let everyVisibleWindowCompletedExactly: Bool
    public let noRawIdentifiersEncoded: Bool
    public let logicalPreheatEmptyAfterEnd: Bool
    public let schedulerStateEmptyAfterCacheCleanup: Bool
  }

  public let schemaVersion: Int
  public let configuration: Configuration
  public let mediaCoverage: MediaCoverage
  public let availableEligibleAssetCount: Int
  public let sampledIdentifierCount: Int
  public let sampledIdentifierDigest: String
  public let assetsPerAssignment: Int
  public let measurements: [Measurement]
  public let comparisons: [ArmComparison]
  public let validation: Validation

  static func comparisons(_ measurements: [Measurement]) -> [ArmComparison] {
    let control = aggregate(measurements.filter { $0.arm == .control })
    return ThumbnailScrollBenchmarkArm.allCases.map { arm in
      let aggregate = arm == .control ? control : aggregate(measurements.filter { $0.arm == arm })
      let speedup = SampleStatistics.speedups(from: control, to: aggregate)
      return ArmComparison(
        arm: arm,
        aggregate: aggregate,
        currentVisibleSpeedupVersusControl: speedup(\.medianCurrentVisibleAllTerminalMilliseconds),
        nextVisibleSpeedupVersusControl: speedup(\.medianNextVisibleAllTerminalMilliseconds),
        destinationCycleSpeedupVersusControl: speedup(\.medianDestinationCycleMilliseconds),
        allIssuedVisibleTerminalsSpeedupVersusControl: speedup(\.medianAllIssuedVisibleTerminalsMilliseconds)
      )
    }
  }

  private static func aggregate(_ measurements: [Measurement]) -> ArmAggregate {
    ArmAggregate(
      measurementCount: measurements.count,
      currentVisibleFinalCount: measurements.reduce(0) { $0 + $1.currentVisible.finalCount },
      nextVisibleFinalCount: measurements.reduce(0) { $0 + $1.nextVisible.finalCount },
      failureCount: measurements.reduce(0) {
        $0 + $1.currentVisible.failureCount + $1.nextVisible.failureCount
      },
      timedOutCount: measurements.reduce(0) {
        $0 + $1.currentVisible.timedOutCount + $1.nextVisible.timedOutCount
      },
      medianCurrentVisibleAllTerminalMilliseconds: SampleStatistics.median(
        measurements.map(\.currentVisible.allTerminalMilliseconds)
      ),
      medianNextVisibleAllTerminalMilliseconds: SampleStatistics.median(
        measurements.map(\.nextVisible.allTerminalMilliseconds)
      ),
      medianDestinationCycleMilliseconds: SampleStatistics.median(
        measurements.map(\.continuousTiming.elapsedThroughNextVisibleTerminalMilliseconds)
      ),
      medianAllIssuedVisibleTerminalsMilliseconds: SampleStatistics.median(
        measurements.map(
          \.continuousTiming.elapsedThroughAllIssuedVisibleTerminalsMilliseconds
        )
      ),
      medianSampledPeakRssDeltaBytes: SampleStatistics.median(
        measurements.compactMap {
          $0.memory.sampledPeakThroughNextVisibleTerminalDeltaBytes.map(Double.init)
        }
      ),
      maximumSampledPeakRssDeltaBytes: measurements.compactMap(
        \.memory.sampledPeakThroughNextVisibleTerminalDeltaBytes
      ).max(),
      medianStartedKeyCount: SampleStatistics.median(
        measurements.map { Double($0.metricsAfterVisibleWindows.preheat.startedKeyCount) }
      ),
      medianStoppedKeyCountAfterEnd: SampleStatistics.median(
        measurements.map { Double($0.metricsAfterPreheatEnd.preheat.stoppedKeyCount) }
      ),
      medianSupersededPreheatIdentifierCount: SampleStatistics.median(
        measurements.map {
          Double(
            $0.metricsAfterVisibleWindows.assetFetchScheduler.supersededPreheatIdentifierCount)
        }
      ),
      medianVisiblePromotionIdentifierCount: SampleStatistics.median(
        measurements.map {
          Double($0.metricsAfterVisibleWindows.assetFetchScheduler.visiblePromotionIdentifierCount)
        }
      )
    )
  }
}
