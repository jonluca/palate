import BatchAssetInfoCore
import Foundation

@main
struct PhotoRefreshTests {
  static func main() async throws {
    let dir = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
    let db = try PalateDatabase(url: dir.appendingPathComponent("fixture.db"))
    let scanner = PhotoMetadataScanner()
    let known = KnownLibrary(count: 513)
    let result = try await scanner.ingest(database: db, automatic: true, reader: known) {
      await known.record($0, $1)
    }
    let events = await known.progress
    let ranges = await known.ranges
    precondition(events == [0, 256, 512, 513])
    precondition(ranges == [0..<256, 256..<512, 512..<513])
    precondition(!result.needsGrouping && result.inserted == 0)
    let checkpoint = try await db.checkpoint()
    precondition(checkpoint.contains("next"))
    print("Passed malformed checkpoint recovery and progress across known-only pages")

    let failure = KnownLibrary(count: 600, failAt: 256)
    do {
      _ = try await scanner.ingest(database: db, automatic: true, reader: failure) { _, _ in }
      preconditionFailure("A failed page must not advance the checkpoint")
    } catch PhotoScanError.libraryUnresponsive {}
    let interrupted = try await db.checkpoint()
    precondition(interrupted == checkpoint)

    for stopAt in [0, 256, 513] {
      let task = Task {
        try await scanner.ingest(database: db, automatic: true, reader: KnownLibrary(count: 513)) {
          done, _ in
          if done == stopAt { withUnsafeCurrentTask { $0?.cancel() } }
        }
      }
      do {
        _ = try await task.value
        preconditionFailure("A paused scan must not advance the checkpoint")
      } catch is CancellationError {}
      let stored = try await db.checkpoint()
      precondition(stored == checkpoint)
    }
    _ = try await scanner.ingest(database: db, automatic: true, reader: KnownLibrary(count: 0)) {
      _, _ in
    }
    let resumed = try await db.checkpoint()
    precondition(resumed != checkpoint)
    print("Passed failed and paused reads, final page cancellation and empty delta resume")

    let (entered, waiting) = AsyncStream<CheckedContinuation<Int, Never>>.makeStream()
    let paused = Task {
      try await PhotoLibraryReader.read {
        await withCheckedContinuation { waiting.yield($0) }
      }
    }
    var pending = entered.makeAsyncIterator()
    let held = await pending.next()!
    paused.cancel()
    do {
      _ = try await paused.value
      preconditionFailure("Pausing must release the caller before PhotoKit returns")
    } catch is CancellationError {}
    held.resume(returning: 1)
    print("Passed pause while waiting on a non-cancellable photo read")

    // Simulate a PhotoKit call that cannot be interrupted, then return a late value.
    let (started, ready) = AsyncStream<CheckedContinuation<Int, Never>>.makeStream()
    let delayed = Task {
      try await PhotoLibraryReader.read(timeout: .milliseconds(100)) {
        await withCheckedContinuation { ready.yield($0) }
      }
    }
    var iterator = started.makeAsyncIterator()
    let late = await iterator.next()!
    do {
      _ = try await delayed.value
      preconditionFailure("A stalled read should time out")
    } catch PhotoScanError.libraryUnresponsive {}
    late.resume(returning: 42)
    let next = try await PhotoLibraryReader.read { 43 }
    precondition(next == 43)
    print("Passed unresponsive read deadline, late result isolation and retry")

    let analyzer = PhotoFoodAnalyzer()
    typealias Callback = @Sendable ([PhotoAssetClassificationOutcome]) -> Void
    let (callbacks, pendingPage) = AsyncStream<Callback>.makeStream()
    let (cancellations, cancelled) = AsyncStream<Void>.makeStream()
    let analysis = Task {
      try await analyzer.classifyPage { @Sendable complete in
        pendingPage.yield(complete)
      } cancel: { @Sendable in
        cancelled.yield()
      }
    }
    var pages = callbacks.makeAsyncIterator()
    let finishLate = await pages.next()!
    analysis.cancel()
    do {
      _ = try await PhotoLibraryReader.read(timeout: .seconds(2)) { try await analysis.value }
      preconditionFailure("Cancelling analysis must release the caller without a completion")
    } catch is CancellationError {
    } catch PhotoScanError.libraryUnresponsive {
      finishLate([])
      preconditionFailure("Pause still waits for the classification callback")
    }
    cancelled.finish()
    var stops = cancellations.makeAsyncIterator()
    let stopped = await stops.next() != nil
    precondition(stopped)
    let retried = try await analyzer.classifyPage { @Sendable complete in
      finishLate([.failure(assetId: "late", message: "cancelled")])
      complete([.failure(assetId: "new", message: "unavailable")])
    } cancel: { @Sendable in
      preconditionFailure("Completed analysis was cancelled")
    }
    precondition(retried.map(\.assetId) == ["new"])
    print("Passed cancellation during food analysis, late result isolation and retry")
  }
}
