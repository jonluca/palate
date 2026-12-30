import Darwin
import Foundation

final class ResidentMemorySampler: @unchecked Sendable {
  enum Checkpoint: Hashable, Sendable {
    case allStripRenderable
    case allFinal
    case afterTeardown
    case currentVisibleTerminal
    case nextVisibleTerminal
    case afterPreheatEnd
    case afterCacheCleanup
  }

  struct Snapshot: Equatable, Sendable {
    let baselineBytes: UInt64
    let readings: [Checkpoint: UInt64]
    let nextVisibleTerminalSampledPeakBytes: UInt64?
    let sampledPeakBytes: UInt64
    let sampleCount: Int

    func delta(_ bytes: UInt64) -> Int64 {
      bytes >= baselineBytes ? Int64(clamping: bytes - baselineBytes) : -Int64(clamping: baselineBytes - bytes)
    }
  }

  typealias Reader = @Sendable () -> UInt64?

  private let queue = DispatchQueue(
    label: "com.jonluca.palate.photos-profiler.rss",
    qos: .utility
  )
  private let sampleIntervalMilliseconds: Int
  private let unavailable: any Error
  private let reader: Reader
  private var timer: DispatchSourceTimer?
  private var baselineBytes: UInt64?
  private var sampledPeakBytes: UInt64 = 0
  private var sampleCount = 0
  private var checkpointBytes: [Checkpoint: UInt64] = [:]
  private var peakAtNextVisibleTerminal: UInt64?

  init(
    sampleIntervalMilliseconds: Int,
    unavailable: any Error,
    reader: @escaping Reader = ResidentMemorySampler.readCurrentResidentBytes
  ) {
    self.sampleIntervalMilliseconds = max(1, sampleIntervalMilliseconds)
    self.unavailable = unavailable
    self.reader = reader
  }

  func start() async throws {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        guard timer == nil else {
          continuation.resume()
          return
        }
        sampledPeakBytes = 0
        sampleCount = 0
        checkpointBytes.removeAll(keepingCapacity: true)
        peakAtNextVisibleTerminal = nil
        baselineBytes = recordSample()
        guard baselineBytes != nil else {
          continuation.resume(throwing: unavailable)
          return
        }

        let source = DispatchSource.makeTimerSource(queue: queue)
        source.schedule(
          deadline: .now() + .milliseconds(sampleIntervalMilliseconds),
          repeating: .milliseconds(sampleIntervalMilliseconds),
          leeway: .milliseconds(max(1, sampleIntervalMilliseconds / 2))
        )
        source.setEventHandler { [weak self] in
          guard let self, self.timer != nil else { return }
          _ = self.recordSample()
        }
        timer = source
        source.resume()
        continuation.resume()
      }
    }
  }

  func capture(_ checkpoint: Checkpoint) {
    let bytes = reader()
    queue.async { [self] in
      if timer != nil, let bytes {
        recordSample(bytes)
        checkpointBytes[checkpoint] = bytes
        if checkpoint == .nextVisibleTerminal { peakAtNextVisibleTerminal = sampledPeakBytes }
      }
    }
  }

  func stop() async throws -> Snapshot {
    try await withCheckedThrowingContinuation { continuation in
      queue.async { [self] in
        if timer != nil { _ = recordSample() }
        timer?.cancel()
        timer = nil
        guard let baselineBytes else {
          continuation.resume(throwing: unavailable)
          return
        }
        continuation.resume(
          returning: Snapshot(
            baselineBytes: baselineBytes,
            readings: checkpointBytes,
            nextVisibleTerminalSampledPeakBytes: peakAtNextVisibleTerminal,
            sampledPeakBytes: sampledPeakBytes,
            sampleCount: sampleCount
          )
        )
      }
    }
  }

  private func recordSample() -> UInt64? {
    guard let bytes = reader() else {
      return nil
    }
    recordSample(bytes)
    return bytes
  }

  private func recordSample(_ bytes: UInt64) {
    sampledPeakBytes = max(sampledPeakBytes, bytes)
    sampleCount += 1
  }

  private static func readCurrentResidentBytes() -> UInt64? {
    var information = mach_task_basic_info_data_t()
    var count = mach_msg_type_number_t(
      MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size
    )
    let result = withUnsafeMutablePointer(to: &information) { pointer in
      pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { reboundPointer in
        task_info(
          mach_task_self_,
          task_flavor_t(MACH_TASK_BASIC_INFO),
          reboundPointer,
          &count
        )
      }
    }
    guard result == KERN_SUCCESS else {
      return nil
    }
    return UInt64(information.resident_size)
  }
}
