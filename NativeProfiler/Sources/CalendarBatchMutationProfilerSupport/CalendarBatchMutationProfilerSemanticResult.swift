struct CalendarBatchMutationProfilerSemanticResult: Equatable, Sendable {
  let orderedOutcomes: [CalendarBatchMutationProfilerOutcome]
  let finalEvents: [String: CalendarBatchMutationProfilerDataset.Event]

  func digests() -> (outcomes: String, events: String) {
    (CalendarBatchMutationProfilerStableDigest.outcomes(orderedOutcomes),
      CalendarBatchMutationProfilerStableDigest.finalEvents(finalEvents.values))
  }
}
