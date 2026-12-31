import Foundation
import Observation

/// Keep the next request separate from the current run. Expiration must never
/// pause a foreground scan that has since taken its place.
@MainActor @Observable
final class BackgroundPhotoRefresh {
  private static let enabledKey = "backgroundPhotoRefreshEnabled"
  private static let dateKey = "lastBackgroundPhotoCheck"
  private let defaults: UserDefaults
  private let hasAccess: () -> Bool
  private let schedule: @Sendable (Bool) async throws -> Void
  @ObservationIgnored private var submission: Task<Void, Never>?
  @ObservationIgnored private var running: Task<Bool, Never>?

  private(set) var lastCheck: Date?
  private(set) var schedulingFailed = false
  var enabled: Bool {
    didSet {
      defaults.set(enabled, forKey: Self.enabledKey)
      updateSchedule()
    }
  }

  init(
    defaults: UserDefaults = .standard, hasAccess: @escaping () -> Bool,
    schedule: @escaping @Sendable (Bool) async throws -> Void
  ) {
    self.defaults = defaults
    self.hasAccess = hasAccess
    self.schedule = schedule
    enabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    lastCheck = defaults.object(forKey: Self.dateKey) as? Date
  }

  func canRefresh() -> Bool {
    enabled && defaults.bool(forKey: "hasCompletedInitialScan") && hasAccess()
  }

  func reset() {
    lastCheck = nil
    defaults.removeObject(forKey: Self.dateKey)
    enabled = true
    defaults.removeObject(forKey: Self.enabledKey)
  }

  func resumeForeground() {
    running?.cancel()
    updateSchedule()
  }

  func updateSchedule() {
    submit()
  }

  private func submit(completion: AsyncStream<Void>.Continuation? = nil) {
    let requested = canRefresh()
    if !requested { running?.cancel() }
    // A submit can still be in flight when the switch is turned off. Issue the
    // cancellation after it returns, even if the submitting task was cancelled.
    let previous = submission
    previous?.cancel()
    submission = Task {
      defer { completion?.finish() }
      await previous?.value
      guard !Task.isCancelled else { return }
      do {
        try await schedule(requested)
        schedulingFailed = false
      } catch {
        schedulingFailed = requested
      }
    }
  }

  func start(_ scan: @escaping @MainActor () async throws -> Void) -> Task<Bool, Never> {
    guard running == nil else { return Task { false } }
    // Schedule the next wake alongside this scan. Expiration can interrupt
    // the wait even when iOS hasn't replied to the submission yet.
    let (scheduled, completion) = AsyncStream<Void>.makeStream()
    submit(completion: completion)
    let operation = Task(priority: .utility) {
      defer { running = nil }
      guard !Task.isCancelled else { return false }
      var success = true
      if canRefresh() {
        do {
          try await scan()
          guard !Task.isCancelled, canRefresh() else { return false }
          let date = Date.now
          defaults.set(date, forKey: Self.dateKey)
          lastCheck = date
        } catch { success = false }
      }
      var waiter = scheduled.makeAsyncIterator()
      _ = await waiter.next()
      return success && !Task.isCancelled
    }
    running = operation
    return operation
  }
}
