@preconcurrency import EventKit
import Foundation
import ProfilerCore

@MainActor
public struct CalendarEventKitMutationProfilerRunner {
  private typealias Report = CalendarEventKitMutationProfilerReport
  private typealias Strategy = CalendarEventKitMutationProfilerStrategy
  private typealias Sample = CalendarEventKitMutationProfilerSample

  private struct Workload {
    let events: [CalendarEventKitMutationProfilerSemanticEvent]
    let digest: String
    var legacy: [Sample] = []
    var candidate: [Sample] = []

    init(count: Int) {
      events = CalendarEventKitMutationProfilerDataset.events(count: count)
      digest = CalendarEventKitMutationProfilerStableDigest.signature(for: events)
    }
  }

  public init() {}

  public func run(
    arguments: CalendarEventKitMutationProfilerArguments
  ) async throws -> CalendarEventKitMutationProfilerReport {
    let eventStore = EKEventStore()
    var authorizationStatus = CalendarEventKitMutationProfilerAuthorization.currentStatus()
    if arguments.requestAccess {
      authorizationStatus = try await CalendarEventKitMutationProfilerAuthorization.requestIfNeeded(
        eventStore: eventStore,
        currentStatus: authorizationStatus
      )
    }
    let authorizationName = CalendarEventKitMutationProfilerAuthorization.name(
      for: authorizationStatus
    )
    guard CalendarEventKitMutationProfilerAuthorization.permitsReadWrite(authorizationStatus) else {
      throw CalendarEventKitMutationProfilerError.calendarAccessUnavailable(
        status: authorizationName,
        requestAttempted: arguments.requestAccess
      )
    }

    let temporaryCalendar = try CalendarEventKitMutationProfilerTemporaryCalendar.create(
      eventStore: eventStore
    )
    let profilerStore = CalendarEventKitMutationProfilerEventStore(
      eventStore: eventStore,
      calendar: temporaryCalendar.calendar
    )

    let results = try CalendarEventKitMutationProfilerCleanupCoordinator.finish(
      benchmarkResult: Result { try runBenchmarks(arguments: arguments, store: profilerStore) },
      cleanupActiveEvents: { try profilerStore.cleanupActiveEvents() },
      cleanupTemporaryCalendar: { try temporaryCalendar.remove() }
    )

    return Report(
      schemaVersion: 1,
      status: "ok",
      mode: "real-eventkit-temporary-calendar",
      generatedAt: ISO8601DateFormatter().string(from: Date()),
      authorizationStatus: authorizationName,
      configuration: .init(
        eventCounts: arguments.eventCounts,
        iterations: arguments.iterations,
        warmupIterations: arguments.warmupIterations,
        requestAccess: arguments.requestAccess
      ),
      temporaryCalendar: .init(
        uniqueNameUsed: true,
        sourceType: temporaryCalendar.sourceType,
        identifierWasNonempty: true,
        removedAfterBenchmark: true,
        calendarLifecycleCommitsExcludedFromMutationCounts: true
      ),
      correctness: .init(
        exactSemanticEventFieldParity: true,
        stableEventCounts: true,
        nonemptyUniqueEventIdentifiers: true,
        candidateIdentifiersObservedBeforeFinalCommit: true,
        candidateIdentifiersStableAfterCommit: true,
        zeroRemainingEventsAfterEveryDelete: true,
        strategyOrderAlternated: true,
        semanticFieldsCompared:
          CalendarEventKitMutationProfilerSemanticEvent.comparedFieldNames,
        semanticDigestExcludesEventKitIdentifiers: true,
        semanticDigests: results.map {
          .init(
            eventCount: $0.eventCount,
            semanticSHA256: $0.semanticSHA256
          )
        }
      ),
      commitCountingScope:
        "Counts EventKit API commit boundaries: each legacy save/remove with commit:true, or production CalendarEventKitMutationBackend.commitBatch() calls observed by a forwarding decorator. Temporary-calendar lifecycle commits are excluded.",
      measurementScope:
        "Legacy timing covers main-actor EventKit event construction and commit:true save/remove calls. Candidate timing covers CalendarBatchMutationExecutor validation/result mapping and the production CalendarEventKitMutationBackend prepare, event construction or identifier lookup, commit:false save/remove, and explicit commit calls in one newly created temporary calendar.",
      measurementExclusions: [
        "app launch and Calendar authorization/TCC prompt",
        "EKEventStore and temporary-calendar creation/removal",
        "post-commit semantic readback, digest calculation, identifier validation, and zero-count validation",
        "React Native, JavaScript, persistence, and sync-server latency outside EventKit calls",
      ],
      results: results
    )
  }

  func runBenchmarks(
    arguments: CalendarEventKitMutationProfilerArguments,
    store: any CalendarEventKitMutationProfilerStore
  ) throws -> [CalendarEventKitMutationProfilerReport.SizeResult] {
    let orchestrator = CalendarEventKitMutationProfilerOrchestrator()
    var workloads = arguments.eventCounts.map(Workload.init)
    for iteration in 0..<(arguments.warmupIterations + arguments.iterations) {
      for index in workloads.indices {
        let events = workloads[index].events
        let legacyFirst = (iteration + index).isMultiple(of: 2)
        let order: [Strategy] = legacyFirst ? [.legacy, .candidate] : [.candidate, .legacy]
        for strategy in order {
          try Task.checkCancellation()
          let sample = try orchestrator.runSample(events: events, strategy: strategy, store: store)
          guard sample.semanticDigest == workloads[index].digest else {
            throw CalendarEventKitMutationProfilerError.unstableSample(
              eventCount: events.count, strategy: strategy.rawValue,
              expectedDigest: workloads[index].digest, actualDigest: sample.semanticDigest)
          }
          guard iteration >= arguments.warmupIterations else { continue }
          switch strategy {
          case .legacy: workloads[index].legacy.append(sample)
          case .candidate: workloads[index].candidate.append(sample)
          }
        }
      }
    }

    return try workloads.map { workload in
      let count = workload.events.count
      let legacy = try summarize(workload.legacy, .legacy, count: count, iterations: arguments.iterations)
      let candidate = try summarize(workload.candidate, .candidate, count: count, iterations: arguments.iterations)
      return Report.SizeResult(
        eventCount: count, semanticSHA256: workload.digest, legacy: legacy, candidate: candidate,
        candidateCreateMedianSpeedup: SampleStatistics.speedup(
          legacy.create.medianMilliseconds, candidate.create.medianMilliseconds) ?? 0,
        candidateDeleteMedianSpeedup: SampleStatistics.speedup(
          legacy.delete.medianMilliseconds, candidate.delete.medianMilliseconds) ?? 0)
    }
  }

  private func summarize(
    _ samples: [Sample], _ strategy: Strategy, count: Int, iterations: Int
  ) throws -> Report.StrategyResult {
    let commits = strategy == .legacy ? count : 1
    guard samples.count == iterations,
      samples.allSatisfy({ $0.createCommitCount == commits && $0.deleteCommitCount == commits })
    else {
      throw CalendarEventKitMutationProfilerError.unstableExecutionCounts(
        eventCount: count, strategy: strategy.rawValue)
    }
    return Report.StrategyResult(
      create: .calculate(milliseconds: samples.map(\.createMilliseconds), eventCount: count),
      delete: .calculate(milliseconds: samples.map(\.deleteMilliseconds), eventCount: count),
      createCommitsPerSample: commits,
      deleteCommitsPerSample: commits,
      totalMeasuredCreateCommits: commits * iterations,
      totalMeasuredDeleteCommits: commits * iterations)
  }
}
