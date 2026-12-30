import BatchAssetInfoCore
import Foundation
import os
import Testing

@testable import PhotosProfilerSupport

@Suite("Image measurement callbacks")
struct ImageMeasurementSessionTests {
  @Test("An idle store delivers metrics without starting a photo request")
  func idleMetrics() async throws {
    let store = PhotoAssetThumbnailStore()
    let snapshot = await store.metricsWhenFetchesFinish(timeoutMilliseconds: 1_000)
    #expect(snapshot?.assetFetchScheduler == .zero)
    #expect(snapshot?.imageRequestCount == 0)
  }

  @Test("Memory peaks, checkpoints and deltas reset when the sampler restarts")
  func resetSampler() async throws {
    let bytes = OSAllocatedUnfairLock(initialState: UInt64(100))
    let sampler = ResidentMemorySampler(
      sampleIntervalMilliseconds: 1_000, unavailable: PreviewCardsBenchmarkError.residentMemoryUnavailable
    ) { bytes.withLock { $0 } }
    try await sampler.start()
    bytes.withLock { $0 = 120 }
    sampler.capture(.nextVisibleTerminal)
    bytes.withLock { $0 = 150 }
    let first = try await sampler.stop()
    #expect(first.nextVisibleTerminalSampledPeakBytes == 120)
    #expect(first.sampledPeakBytes == 150)
    #expect(first.delta(90) == -10)
    bytes.withLock { $0 = 80 }
    try await sampler.start()
    let second = try await sampler.stop()
    #expect(second.baselineBytes == 80)
    #expect(second.sampledPeakBytes == 80)
    #expect(second.nextVisibleTerminalSampledPeakBytes == nil)
    #expect(second.readings.isEmpty)
  }

  @Test("Synchronous replies and a late queued event are distinguished")
  func queuedDelivery() async throws {
    let queue = DispatchQueue(label: "preview-card-queued-delivery")
    let target = try PhotoAssetThumbnailTarget(pixelWidth: 100, pixelHeight: 80)
    let request = try PhotoAssetThumbnailRequestKey(assetIdentifier: "one", target: target)
    let calls = OSAllocatedUnfairLock(initialState: [String]())
    let session = ImageMeasurementSession(
      callbackQueue: queue, timeoutMilliseconds: 5_000,
      accumulator: ImageMeasurementAccumulator(requests: [request], cardCount: 1, displayDegradedImages: false),
      recordQueuedEvents: true, onRenderable: { calls.withLock { $0.append("renderable") } },
      onFinal: { calls.withLock { $0.append("final") } }
    ) { $0.makeMeasurement(allTerminalMilliseconds: $1) }
    let report = await session.run { receive in
      queue.async { receive(.failure(identifier: "one", code: "late")) }
      receive(.image(identifier: "one", pixelWidth: 100, pixelHeight: 80, isDegraded: false))
      return [{ calls.withLock { $0.append("cancel") } }]
    }
    #expect(report.staleEventCount == 1)
    #expect(report.finalCount == 1)
    #expect(report.failureCount == 0)
    #expect(report.allTerminalMilliseconds == report.allFinalMilliseconds)
    #expect(calls.withLock { $0 } == ["renderable", "final", "cancel"])
  }

  @Test("Cancelling the waiter cancels outstanding requests once, without waiting for the timer")
  func cancel() async {
    let cancelled = OSAllocatedUnfairLock(initialState: 0)
    let session = ImageMeasurementSession(
      callbackQueue: DispatchQueue(label: "image-measurement-cancel"),
      imageCount: 1, iteration: 1, samplePosition: .earlier,
      timeoutMilliseconds: 5_000, requestedIdentifiers: ["one"])
    await session.start { _ in [{ cancelled.withLock { $0 += 1 } }] }
    let waiter = Task { await session.result() }
    waiter.cancel()
    let measurement = await waiter.value.measurement
    #expect(measurement.failureCodeCounts == ["CANCELLED": 1])
    #expect(measurement.timedOutCount == 0)
    #expect(cancelled.withLock { $0 } == 1)
  }

  @Test("Invalid dimensions never overflow the report, and only pending requests time out")
  func partialTimeout() async {
    let session = ImageMeasurementSession(
      callbackQueue: DispatchQueue(label: "image-measurement-timeout"),
      imageCount: 2, iteration: 1, samplePosition: .later,
      timeoutMilliseconds: 5, requestedIdentifiers: ["one", "two"])
    let report = await session.run { receive in
      receive(.image(identifier: "one", pixelWidth: 100, pixelHeight: 80, isDegraded: false))
      receive(.image(identifier: "two", pixelWidth: Int.max, pixelHeight: 2, isDegraded: false))
      return []
    }
    #expect(report.invalidDimensionCount == 1)
    #expect(report.finalDimensions?.totalDecodedPixels == 8_000)
    #expect(report.finalCount == 1)
    #expect(report.failureCodeCounts == ["TIMEOUT": 1])
  }
}
