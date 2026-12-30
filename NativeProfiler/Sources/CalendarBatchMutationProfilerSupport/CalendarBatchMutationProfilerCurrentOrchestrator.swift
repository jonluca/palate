struct CalendarBatchMutationProfilerCurrentOrchestrator {
  func run(
    dataset: CalendarBatchMutationProfilerDataset,
    store: inout CalendarBatchMutationProfilerInMemoryStore
  ) -> CalendarBatchMutationProfilerOrchestrationResult {
    var outcomes: [CalendarBatchMutationProfilerOutcome] = []
    outcomes.reserveCapacity(dataset.createRequests.count + dataset.deleteRequests.count)
    var counts = CalendarBatchMutationProfilerExecutionCounts()

    // The historical Expo path crossed the bridge twice per item, including permission checks.
    let beforeCreate = store.committedMutationCount
    for request in dataset.createRequests {
      counts.create.mutationItems += 1
      counts.create.jsToNativeCalls += 2
      counts.create.authorizationChecks += 2
      outcomes.append(store.create(request, commit: true))
    }
    counts.create.eventKitCommits = store.committedMutationCount - beforeCreate

    let beforeDelete = store.committedMutationCount
    for request in dataset.deleteRequests {
      counts.delete.mutationItems += 1
      counts.delete.jsToNativeCalls += 2
      counts.delete.authorizationChecks += 2
      outcomes.append(store.delete(request, commit: true))
    }
    counts.delete.eventKitCommits = store.committedMutationCount - beforeDelete

    return CalendarBatchMutationProfilerOrchestrationResult(
      orderedOutcomes: outcomes,
      counts: counts
    )
  }
}
