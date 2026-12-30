import Foundation

/// A one-shot session. Loaders deliver callbacks on the same serial queue as the timer.
final class ImageMeasurementSession<Measurement: Sendable>: @unchecked Sendable {
  struct TimedMeasurement: Sendable {
    let measurement: Measurement
    let terminalUptimeNanoseconds: UInt64
  }

  typealias Handler = @Sendable () -> Void
  typealias RequestStarter = @Sendable (
    _ receive: @escaping @Sendable (InitialImageLoadEvent) -> Void
  ) -> [Handler]

  private let callbackQueue: DispatchQueue
  private let timeoutMilliseconds: Int
  private let recordQueuedEvents: Bool
  private let onRenderable: Handler?
  private let onFinal: Handler?
  private let onTerminal: Handler?
  private let makeMeasurement: @Sendable (ImageMeasurementAccumulator, Double) -> Measurement
  private var accumulator: ImageMeasurementAccumulator
  private var startedAt: UInt64?
  private var timer: DispatchSourceTimer?
  private var cancellationHandlers: [Handler] = []
  private var continuation: CheckedContinuation<TimedMeasurement, Never>?
  private var completed: TimedMeasurement?
  private var draining = false

  init(
    callbackQueue: DispatchQueue, timeoutMilliseconds: Int, accumulator: ImageMeasurementAccumulator,
    recordQueuedEvents: Bool = false,
    onRenderable: Handler? = nil, onFinal: Handler? = nil, onTerminal: Handler? = nil,
    makeMeasurement: @escaping @Sendable (ImageMeasurementAccumulator, Double) -> Measurement
  ) {
    self.callbackQueue = callbackQueue
    self.timeoutMilliseconds = timeoutMilliseconds
    self.accumulator = accumulator
    self.recordQueuedEvents = recordQueuedEvents
    self.onRenderable = onRenderable
    self.onFinal = onFinal
    self.onTerminal = onTerminal
    self.makeMeasurement = makeMeasurement
  }

  /// Scroll runs issue visible requests before submitting preheat work or awaiting the result.
  func start(startRequests: @escaping RequestStarter) async {
    await withCheckedContinuation { ready in
      callbackQueue.async { [self] in
        precondition(startedAt == nil)
        startedAt = DispatchTime.now().uptimeNanoseconds
        let source = DispatchSource.makeTimerSource(queue: callbackQueue)
        source.schedule(deadline: .now() + .milliseconds(timeoutMilliseconds))
        source.setEventHandler { [weak self] in self?.stop(cancelled: false) }
        timer = source
        source.resume()
        let handlers = startRequests { [weak self] event in self?.receive(event) }
        if completed == nil {
          cancellationHandlers = handlers
        } else {
          // A synchronous loader may finish before it returns its cancellation handles.
          for cancel in handlers { cancel() }
        }
        ready.resume()
      }
    }
  }

  func result() async -> TimedMeasurement {
    await withTaskCancellationHandler {
      await withCheckedContinuation { waiter in
        callbackQueue.async { [self] in
          precondition(startedAt != nil && continuation == nil)
          if let completed { waiter.resume(returning: completed) }
          else { continuation = waiter }
        }
      }
    } onCancel: {
      self.callbackQueue.async { self.stop(cancelled: true) }
    }
  }

  func runWithTerminalTimestamp(startRequests: @escaping RequestStarter) async -> TimedMeasurement {
    await start(startRequests: startRequests)
    return await result()
  }

  func run(startRequests: @escaping RequestStarter) async -> Measurement {
    await runWithTerminalTimestamp(startRequests: startRequests).measurement
  }

  private func receive(_ event: InitialImageLoadEvent) {
    guard completed == nil, let startedAt else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    let renderable = accumulator.allStripRenderableMilliseconds != nil
    let final = accumulator.allFinalMilliseconds != nil
    accumulator.record(event, elapsedMilliseconds: Double(now - startedAt) / 1_000_000)
    if !renderable, accumulator.allStripRenderableMilliseconds != nil { onRenderable?() }
    if !final, accumulator.allFinalMilliseconds != nil { onFinal?() }
    guard accumulator.isTerminal, !draining else { return }
    if recordQueuedEvents {
      // Preview runs also account for stale callbacks already on the queue.
      draining = true
      callbackQueue.async { self.finish(at: now, cancelRequests: true) }
    } else {
      finish(at: now, cancelRequests: false)
    }
  }

  private func stop(cancelled: Bool) {
    guard completed == nil, !draining else { return }
    let now = DispatchTime.now().uptimeNanoseconds
    accumulator.finishOutstanding(cancelled: cancelled)
    finish(at: now, cancelRequests: true)
  }

  private func finish(at now: UInt64, cancelRequests: Bool) {
    guard completed == nil, let startedAt else { return }
    timer?.cancel()
    timer = nil
    let result = TimedMeasurement(
      measurement: makeMeasurement(accumulator, Double(now - startedAt) / 1_000_000),
      terminalUptimeNanoseconds: now)
    completed = result
    if cancelRequests { for cancel in cancellationHandlers { cancel() } }
    cancellationHandlers.removeAll()
    onTerminal?()
    continuation?.resume(returning: result)
    continuation = nil
  }
}

extension ImageMeasurementSession where Measurement == InitialImageBenchmarkReport.Measurement {
  convenience init(
    callbackQueue: DispatchQueue, strategy: InitialImageStrategy = .batchedThumbnailStore,
    imageCount: Int, iteration: Int, samplePosition: InitialImageSamplePosition,
    timeoutMilliseconds: Int, requestedIdentifiers: [String], displayDegradedImages: Bool = false,
    onTerminal: Handler? = nil
  ) {
    self.init(
      callbackQueue: callbackQueue, timeoutMilliseconds: timeoutMilliseconds,
      accumulator: ImageMeasurementAccumulator(
        requestedIdentifiers: requestedIdentifiers, displayDegradedImages: displayDegradedImages),
      onTerminal: onTerminal
    ) { accumulator, elapsed in
      accumulator.makeMeasurement(
        strategy: strategy, imageCount: imageCount, iteration: iteration,
        samplePosition: samplePosition, allTerminalMilliseconds: elapsed)
    }
  }
}
