import Foundation

@MainActor enum BackgroundPhotoRefreshTests {
  static func run() async {
    let suite = "palate-background-tests-" + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let (scheduled, requests) = AsyncStream<Bool>.makeStream()
    var events = scheduled.makeAsyncIterator()
    var authorized = false
    func makeRefresh() -> BackgroundPhotoRefresh {
      BackgroundPhotoRefresh(defaults: defaults, hasAccess: { authorized }) { requests.yield($0) }
    }
    let refresh = makeRefresh()
    precondition(refresh.enabled && refresh.lastCheck == nil)
    for (completed, access) in [(false, true), (true, false)] {
      defaults.set(completed, forKey: "hasCompletedInitialScan")
      authorized = access
      let success = await refresh.start { preconditionFailure("An ineligible wake opened the journal") }.value
      let scheduled = await events.next()
      precondition(success && scheduled == false && refresh.lastCheck == nil)
    }

    authorized = true
    let (started, signal) = AsyncStream<Void>.makeStream()
    var arrivals = started.makeAsyncIterator()
    func waitForCancellation() async throws {
      let (hold, _) = AsyncStream<Void>.makeStream()
      signal.yield()
      for await _ in hold {}
      try Task.checkCancellation()
    }
    let expired = refresh.start { try await waitForCancellation() }
    _ = await arrivals.next()
    let rescheduled = await events.next()
    precondition(rescheduled == true)
    let duplicate = await refresh.start { preconditionFailure("Overlapping scan") }.value
    precondition(!duplicate)
    expired.cancel()
    let completed = await expired.value
    precondition(!completed && refresh.lastCheck == nil)

    let success = await refresh.start { expired.cancel() }.value
    let scheduledAgain = await events.next()
    let last = refresh.lastCheck
    precondition(success && scheduledAgain == true && last != nil && makeRefresh().lastCheck == last)
    let failed = await refresh.start { throw PhotoScanError.libraryUnresponsive }.value
    let retry = await events.next()
    precondition(!failed && retry == true && refresh.lastCheck == last)

    let interrupted = refresh.start { try await waitForCancellation() }
    _ = await arrivals.next()
    _ = await events.next()
    refresh.resumeForeground()
    let yielded = await interrupted.value
    let next = await events.next()
    precondition(!yielded && next == true && refresh.lastCheck == last)

    let disabled = refresh.start { try await waitForCancellation() }
    _ = await arrivals.next()
    _ = await events.next()
    refresh.enabled = false
    let stopped = await disabled.value
    let cancelled = await events.next()
    precondition(!stopped && cancelled == false && !makeRefresh().enabled && refresh.lastCheck == last)
    let skipped = await refresh.start { preconditionFailure("Disabled scan ran") }.value
    let removed = await events.next()
    precondition(skipped && removed == false)
    defaults.set(false, forKey: "hasCompletedInitialScan")
    refresh.reset()
    let reset = await events.next()
    precondition(reset == false && makeRefresh().enabled && makeRefresh().lastCheck == nil)
    print("Passed background eligibility, rescheduling, expiration, overlap, opt-out and reset")
    await checkScheduling(defaults)
  }

  private static func checkScheduling(_ defaults: UserDefaults) async {
    defaults.set(true, forKey: "hasCompletedInitialScan")
    let unavailable = BackgroundPhotoRefresh(defaults: defaults, hasAccess: { true }) { _ in
      throw CocoaError(.featureUnsupported)
    }
    let completed = await unavailable.start {}.value
    precondition(completed && unavailable.schedulingFailed && unavailable.lastCheck != nil)

    // The OS may not return a pending submission until after this run expires.
    let (submissions, pending) = AsyncStream<CheckedContinuation<Void, Never>>.makeStream()
    let (changes, submitted) = AsyncStream<Bool>.makeStream()
    let refresh = BackgroundPhotoRefresh(defaults: defaults, hasAccess: { true }) { requested in
      if requested { await withCheckedContinuation { pending.yield($0) } }
      submitted.yield(requested)
    }
    let run = refresh.start { throw PhotoScanError.libraryUnresponsive }
    var started = submissions.makeAsyncIterator()
    let held = await started.next()!
    refresh.enabled = false
    let expired = try? await PhotoLibraryReader.read(timeout: .seconds(2)) { await run.value }
    held.resume()
    var requests = changes.makeAsyncIterator()
    let first = await requests.next()
    let second = await requests.next()
    precondition(expired == false && first == true && second == false)
    print("Passed unavailable scheduling, expiration during submission and ordered cancellation")
  }
}
