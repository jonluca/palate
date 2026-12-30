import Foundation
import os

final class PhotoAssetVisionResultTransportRuntimeAttestation: @unchecked Sendable {
  static let schemaVersion = 2
  static let validationRunIDEnvironmentKey = "PALATE_VISION_VALIDATION_RUN_ID"
  static let validationAttestationPathEnvironmentKey =
    "PALATE_VISION_RESULT_TRANSPORT_ATTESTATION_PATH"

  enum DispatchCompletion: String, Equatable, Sendable {
    case resolved
    case rejected
    case cancelled
  }

  struct Dispatch: Hashable, Sendable {
    fileprivate let ownerID: UUID
    fileprivate let id: UInt64
    fileprivate let requestedAssetCount: Int
  }

  struct Payload: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let runId: String
    @ExplicitNullString var configuredResultTransport: String?
    let resolvedResultTransport: String
    let selectedResultTransport: String
    let observedAtEpochSeconds: Double
    let lastObservedAtEpochSeconds: Double
    let startedBatchCount: Int
    let startedRequestedAssetCount: Int
    let completedBatchCount: Int
    let completedRequestedAssetCount: Int
    let resolvedBatchCount: Int
    let resolvedRequestedAssetCount: Int
    let rejectedBatchCount: Int
    let rejectedRequestedAssetCount: Int
    let cancelledBatchCount: Int
    let cancelledRequestedAssetCount: Int
    let inFlightBatchCount: Int
    let inFlightRequestedAssetCount: Int
  }

  enum ValidationError: Error, Equatable, LocalizedError {
    case invalidRunID
    case invalidAttestationPath
    case invalidRequestedAssetCount(Int)
    case invalidObservedTimestamp
    case observedTimestampMovedBackward(previous: Double, subsequent: Double)
    case mixedSelectedTransports(first: String, subsequent: String)
    case foreignDispatch
    case dispatchAlreadyCompleted(UInt64)
    case counterOverflow

    var errorDescription: String? {
      switch self {
      case .invalidRunID:
        "Vision result transport validation run ID must be non-empty."
      case .invalidAttestationPath:
        "Vision result transport attestation path must be a non-empty absolute path."
      case .invalidRequestedAssetCount(let count):
        "Vision result transport requested-asset count must be non-negative; received \(count)."
      case .invalidObservedTimestamp:
        "Vision result transport attestation timestamp must be finite."
      case .observedTimestampMovedBackward(let previous, let subsequent):
        "Vision result transport attestation timestamp moved backward from \(previous) to \(subsequent)."
      case .mixedSelectedTransports(let first, let subsequent):
        "Vision result transport changed from \(first) to \(subsequent) during one validation run."
      case .foreignDispatch:
        "Vision result transport dispatch belongs to a different attestation instance."
      case .dispatchAlreadyCompleted(let id):
        "Vision result transport dispatch \(id) is unknown or already completed."
      case .counterOverflow:
        "Vision result transport attestation counters overflowed."
      }
    }
  }

  private typealias Transport = PhotoAssetClassificationRuntimeConfiguration.ResultTransport

  private struct Request: Hashable, Sendable {
    let runID: String
    let path: String
    let configuredTransport: String?
    let resolvedTransport: Transport

    init?(environment: [String: String]) throws(ValidationError) {
      guard let runID = environment[validationRunIDEnvironmentKey],
        let path = environment[validationAttestationPathEnvironmentKey] else { return nil }
      guard !runID.isEmpty else { throw .invalidRunID }
      guard (path as NSString).isAbsolutePath else { throw .invalidAttestationPath }
      self.runID = runID
      self.path = path
      configuredTransport = environment[PhotoAssetClassificationRuntimeConfiguration.resultTransportEnvironmentKey]
      resolvedTransport = PhotoAssetClassificationRuntimeConfiguration.resolve(environment: environment).resultTransport
    }
  }

  static func isEnabled(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    (try? Request(environment: environment)) != nil
  }

  private struct Counter {
    var batches = 0
    var requestedAssets = 0

    mutating func add(_ count: Int) throws {
      guard batches < Int.max, count <= Int.max - requestedAssets else {
        throw ValidationError.counterOverflow
      }
      batches += 1
      requestedAssets += count
    }
  }

  private struct State {
    let selectedTransport: Transport
    let firstObservedAtEpochSeconds: Double
    var lastObservedAtEpochSeconds: Double
    var started = Counter()
    var resolved = Counter()
    var rejected = Counter()
    var cancelled = Counter()
  }

  private final class SharedState: @unchecked Sendable {
    let ownerID = UUID()
    let lock = NSLock()
    var state: State?
    var active = Set<UInt64>()
  }

  private static let runs = OSAllocatedUnfairLock(initialState: [Request: SharedState]())
  private let run: Result<(Request, SharedState)?, ValidationError>
  private let observedAtEpochSeconds: () -> Double

  init(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    observedAtEpochSeconds: @escaping () -> Double = { Date().timeIntervalSince1970 }
  ) {
    self.observedAtEpochSeconds = observedAtEpochSeconds
    do {
      guard let request = try Request(environment: environment) else {
        run = .success(nil)
        return
      }
      let shared = Self.runs.withLock { runs in
        if let existing = runs[request] { return existing }
        let created = SharedState()
        runs[request] = created
        return created
      }
      run = .success((request, shared))
    } catch {
      run = .failure(error)
    }
  }

  func beginDispatchIfRequested(
    selectedTransport: PhotoAssetClassificationRuntimeConfiguration.ResultTransport,
    requestedAssetCount: Int
  ) throws -> Dispatch? {
    guard let (request, shared) = try run.get() else { return nil }
    guard requestedAssetCount >= 0 else {
      throw ValidationError.invalidRequestedAssetCount(requestedAssetCount)
    }

    return try shared.lock.withLock {
      if let first = shared.state?.selectedTransport, first != selectedTransport {
        throw ValidationError.mixedSelectedTransports(
          first: first.rawValue, subsequent: selectedTransport.rawValue)
      }
      let timestamp = try validatedTimestamp(after: shared.state?.lastObservedAtEpochSeconds)
      var candidate = shared.state ?? State(
        selectedTransport: selectedTransport,
        firstObservedAtEpochSeconds: timestamp, lastObservedAtEpochSeconds: timestamp)
      try candidate.started.add(requestedAssetCount)
      candidate.lastObservedAtEpochSeconds = timestamp
      try write(candidate, request: request)
      let id = UInt64(candidate.started.batches)
      shared.state = candidate
      shared.active.insert(id)
      return Dispatch(ownerID: shared.ownerID, id: id, requestedAssetCount: requestedAssetCount)
    }
  }

  @discardableResult
  func completeDispatchIfRequested(
    _ dispatch: Dispatch?,
    completion: DispatchCompletion
  ) throws -> Bool {
    guard let dispatch, let (request, shared) = try run.get() else { return false }
    guard dispatch.ownerID == shared.ownerID else { throw ValidationError.foreignDispatch }
    return try shared.lock.withLock {
      guard shared.active.contains(dispatch.id), var candidate = shared.state else {
        throw ValidationError.dispatchAlreadyCompleted(dispatch.id)
      }
      candidate.lastObservedAtEpochSeconds = try validatedTimestamp(after: candidate.lastObservedAtEpochSeconds)
      switch completion {
      case .resolved: try candidate.resolved.add(dispatch.requestedAssetCount)
      case .rejected: try candidate.rejected.add(dispatch.requestedAssetCount)
      case .cancelled: try candidate.cancelled.add(dispatch.requestedAssetCount)
      }

      // Publish before consuming the token so a failed atomic write can be retried.
      try write(candidate, request: request)
      shared.state = candidate
      shared.active.remove(dispatch.id)
      return true
    }
  }

  private func validatedTimestamp(after previous: Double?) throws -> Double {
    let timestamp = observedAtEpochSeconds()
    guard timestamp.isFinite else {
      throw ValidationError.invalidObservedTimestamp
    }
    if let previous, timestamp < previous {
      throw ValidationError.observedTimestampMovedBackward(
        previous: previous,
        subsequent: timestamp
      )
    }
    return timestamp
  }

  private func write(_ state: State, request: Request) throws {
    // Completions are disjoint subsets of started dispatches, so the sums fit in Int.
    let completed = Counter(
      batches: state.resolved.batches + state.rejected.batches + state.cancelled.batches,
      requestedAssets: state.resolved.requestedAssets + state.rejected.requestedAssets
        + state.cancelled.requestedAssets)
    let payload = Payload(
      schemaVersion: Self.schemaVersion,
      runId: request.runID,
      configuredResultTransport: request.configuredTransport,
      resolvedResultTransport: request.resolvedTransport.rawValue,
      selectedResultTransport: state.selectedTransport.rawValue,
      observedAtEpochSeconds: state.firstObservedAtEpochSeconds,
      lastObservedAtEpochSeconds: state.lastObservedAtEpochSeconds,
      startedBatchCount: state.started.batches,
      startedRequestedAssetCount: state.started.requestedAssets,
      completedBatchCount: completed.batches,
      completedRequestedAssetCount: completed.requestedAssets,
      resolvedBatchCount: state.resolved.batches,
      resolvedRequestedAssetCount: state.resolved.requestedAssets,
      rejectedBatchCount: state.rejected.batches,
      rejectedRequestedAssetCount: state.rejected.requestedAssets,
      cancelledBatchCount: state.cancelled.batches,
      cancelledRequestedAssetCount: state.cancelled.requestedAssets,
      inFlightBatchCount: state.started.batches - completed.batches,
      inFlightRequestedAssetCount: state.started.requestedAssets - completed.requestedAssets
    )
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(payload)
    try data.write(to: URL(fileURLWithPath: request.path), options: .atomic)
  }
}
