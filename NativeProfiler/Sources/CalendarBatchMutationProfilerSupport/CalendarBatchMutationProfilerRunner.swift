import Foundation
import ProfilerCore

public struct CalendarBatchMutationProfilerRunner {
  private enum Strategy: String {
    case currentJavaScriptOrchestration
    case nativeSingleCallOrchestration
  }

  private struct Execution {
    let semantics: CalendarBatchMutationProfilerSemanticResult
    let counts: CalendarBatchMutationProfilerExecutionCounts
    let elapsedMilliseconds: Double
  }

  public init() {}

  public func run(
    arguments: CalendarBatchMutationProfilerArguments
  ) throws -> CalendarBatchMutationProfilerReport {
    let dataset = CalendarBatchMutationProfilerDataset.generate(itemCount: arguments.itemCount)

    let current = execute(strategy: .currentJavaScriptOrchestration, dataset: dataset)
    let native = execute(strategy: .nativeSingleCallOrchestration, dataset: dataset)
    let expected = current.semantics
    let digest = expected.digests()
    guard expected == native.semantics else {
      let other = native.semantics.digests()
      throw CalendarBatchMutationProfilerError.semanticParityMismatch(
        currentOutcomeDigest: digest.outcomes, nativeOutcomeDigest: other.outcomes,
        currentFinalStateDigest: digest.events, nativeFinalStateDigest: other.events)
    }

    // Derive expected successes from the fixture, independent of both implementations.
    let operationModel = CalendarBatchMutationProfilerOperationModel.make(
      itemCount: arguments.itemCount,
      observedCreateCommits: arguments.itemCount - dataset.syntheticCreateFailureCount,
      observedDeleteCommits: arguments.itemCount - dataset.syntheticDeleteFailureCount
        - dataset.syntheticAlreadyAbsentDeleteCount)
    try validateCounts(current.counts, expected: operationModel.currentJavaScriptOrchestration,
      strategy: .currentJavaScriptOrchestration)
    try validateCounts(native.counts, expected: operationModel.nativeSingleCallOrchestration,
      strategy: .nativeSingleCallOrchestration)

    var currentSamples: [Double] = []
    var nativeSamples: [Double] = []
    let forward: [Strategy] = [.currentJavaScriptOrchestration, .nativeSingleCallOrchestration]
    let reverse = Array(forward.reversed())
    for iteration in (-arguments.warmupIterations)..<arguments.iterations {
      for strategy in iteration.isMultiple(of: 2) ? forward : reverse {
        try Task.checkCancellation()
        let result = execute(strategy: strategy, dataset: dataset)
        guard result.semantics == expected else {
          let actual = result.semantics.digests()
          throw CalendarBatchMutationProfilerError.timedResultChanged(
            strategy: strategy.rawValue,
            expectedOutcomeDigest: digest.outcomes, actualOutcomeDigest: actual.outcomes,
            expectedFinalStateDigest: digest.events, actualFinalStateDigest: actual.events)
        }
        let isCurrent = strategy == .currentJavaScriptOrchestration
        try validateCounts(
          result.counts,
          expected: isCurrent ? operationModel.currentJavaScriptOrchestration : operationModel.nativeSingleCallOrchestration,
          strategy: strategy)
        guard iteration >= 0 else { continue }
        if isCurrent { currentSamples.append(result.elapsedMilliseconds) }
        else { nativeSamples.append(result.elapsedMilliseconds) }
      }
    }

    let mutationItemsPerSample = dataset.createRequests.count + dataset.deleteRequests.count
    let currentSummary = CalendarBatchMutationProfilerBenchmarkSummary.calculate(
      samples: currentSamples,
      mutationItemCount: mutationItemsPerSample
    )
    let nativeSummary = CalendarBatchMutationProfilerBenchmarkSummary.calculate(
      samples: nativeSamples,
      mutationItemCount: mutationItemsPerSample
    )
    let medianRatio = SampleStatistics.speedup(
      currentSummary.medianMilliseconds, nativeSummary.medianMilliseconds) ?? 0

    return CalendarBatchMutationProfilerReport(
      generatedAt: ISO8601DateFormatter().string(from: Date()),
      measurementScope:
        "Process CPU time covers Swift orchestration and in-memory mutations. "
        + "The native candidate models one commit per phase containing a successful mutation. "
        + "The ratio is not an EventKit speedup. It excludes JavaScript, the bridge, permissions and Calendar I/O.",
      configuration: CalendarBatchMutationProfilerReport.Configuration(
        itemCountPerPhase: arguments.itemCount,
        measuredMutationItemsPerSample: mutationItemsPerSample,
        iterations: arguments.iterations,
        warmupIterations: arguments.warmupIterations
      ),
      dataset: CalendarBatchMutationProfilerReport.Dataset(
        seed: String(format: "0x%016llx", CalendarBatchMutationProfilerDataset.seed),
        createItems: dataset.createRequests.count,
        deleteItems: dataset.deleteRequests.count,
        initialEvents: dataset.initialEvents.count,
        syntheticCreateFailures: dataset.syntheticCreateFailureCount,
        syntheticDeleteFailures: dataset.syntheticDeleteFailureCount,
        syntheticAlreadyAbsentDeletes: dataset.syntheticAlreadyAbsentDeleteCount
      ),
      correctness: CalendarBatchMutationProfilerReport.Correctness(
        exactOrderedOutcomeParity: true,
        exactFinalStateParity: true,
        allWarmupAndMeasuredResultsStable: true,
        allWarmupAndMeasuredOperationCountsStable: true,
        orderedOutcomeSHA256: digest.outcomes,
        finalStateSHA256: digest.events,
        orderedOutcomeCount: expected.orderedOutcomes.count,
        finalEventCount: expected.finalEvents.count
      ),
      operationModel: operationModel,
      timings: CalendarBatchMutationProfilerReport.Timings(
        currentJavaScriptOrchestration: currentSummary,
        nativeSingleCallOrchestration: nativeSummary,
        currentToNativeMedianSwiftCPURatio: medianRatio
      )
    )
  }

  private func execute(
    strategy: Strategy, dataset: CalendarBatchMutationProfilerDataset
  ) -> Execution {
    var store = CalendarBatchMutationProfilerInMemoryStore(initialEvents: dataset.initialEvents)
    let start = clock()
    let result = switch strategy {
    case .currentJavaScriptOrchestration:
      CalendarBatchMutationProfilerCurrentOrchestrator().run(dataset: dataset, store: &store)
    case .nativeSingleCallOrchestration:
      CalendarBatchMutationProfilerNativeOrchestrator().run(dataset: dataset, store: &store)
    }
    let elapsed = Double(clock() - start) * 1_000 / Double(CLOCKS_PER_SEC)
    return Execution(
      semantics: .init(orderedOutcomes: result.orderedOutcomes, finalEvents: store.committedEvents()),
      counts: result.counts, elapsedMilliseconds: elapsed)
  }

  private func validateCounts(
    _ actual: CalendarBatchMutationProfilerExecutionCounts,
    expected: CalendarBatchMutationProfilerOperationModel.Strategy,
    strategy: Strategy
  ) throws {
    guard phaseMatches(actual.create, expected.create) else {
      throw CalendarBatchMutationProfilerError.operationModelMismatch(
        strategy: strategy.rawValue,
        phase: "create"
      )
    }
    guard phaseMatches(actual.delete, expected.delete) else {
      throw CalendarBatchMutationProfilerError.operationModelMismatch(
        strategy: strategy.rawValue,
        phase: "delete"
      )
    }
  }

  private func phaseMatches(
    _ actual: CalendarBatchMutationProfilerExecutionCounts.Phase,
    _ expected: CalendarBatchMutationProfilerOperationModel.Phase
  ) -> Bool {
    actual.mutationItems == expected.mutationItems
      && actual.jsToNativeCalls == expected.jsToNativeCalls
      && actual.authorizationChecks == expected.authorizationChecks
      && actual.eventKitCommits == expected.observedSyntheticEventKitCommits
  }
}
